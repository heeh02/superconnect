package com.superconnect.receiver

import android.app.AlertDialog
import android.content.Context
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Composition-root gate: only a Rust-verified, device-bound grant can create casting runtime. */
internal class CommercialAccessGate(
    context: Context,
    configuration: CommercialActivationConfiguration = CommercialActivationConfiguration.unconfigured(),
    private val storeAdapter: CommercialPurchaseAdapter? = null,
    private val directCheckoutAdapter: CommercialPurchaseAdapter? = null,
    private val purchaseChannel: CommercialPurchaseChannel = CommercialPurchaseChannel.AppGalleryStore,
) : AutoCloseable {
    private val dialogContext = context
    private val appContext = context.applicationContext
    private val purchaseAdapter = commercialPurchaseAdapterFor(
        purchaseChannel, storeAdapter, directCheckoutAdapter,
    )
    private val runtime = CommercialAuthorizationRuntime(appContext, configuration)
    private val owner = runtime.stateOwner
    private var lockedOverlay: View? = null
    private var stateView: TextView? = null
    private var emailInput: EditText? = null
    private var codeInput: EditText? = null
    private var requestButton: Button? = null
    private var verifyButton: Button? = null
    private var restoreButton: Button? = null
    private var purchaseButtons: List<Button> = emptyList()
    private var wirelessButton: Button? = null
    private var deleteAccountButton: Button? = null
    private var localCleanupFailed = false

    /** Carries the verified runtime grant; null is the locked/no-runtime fact. */
    @Volatile var onAuthorizationChanged: ((runtimeGrant: CommercialRuntimeGrant?) -> Unit)? = null

    init {
        owner.onStateChanged = { state ->
            if (state is CommercialActivationState.Authorized) {
                localCleanupFailed = false
                runtime.persistGrant(state.grant)
            }
            else if (state is CommercialActivationState.Locked &&
                state.reason == CommercialActivationLockReason.GrantRejected) runtime.clearGrant()
            if (state is CommercialActivationState.Locked &&
                state.reason == CommercialActivationLockReason.AccountDeleted) {
                localCleanupFailed = !runtime.markAccountDeleted()
                purchaseAdapter?.fenceAccountDeletion()
                takeStoredDirectCheckout()
            }
            onAuthorizationChanged?.invoke(
                when (state) {
                    is CommercialActivationState.Authorized -> state.runtimeGrant
                    is CommercialActivationState.DeletingAccount -> state.runtimeGrant
                    else -> null
                },
            )
            stateView?.post { renderState(state) }
            if (state is CommercialActivationState.AccountAuthenticated &&
                purchaseChannel == CommercialPurchaseChannel.ApprovedDirectApk) {
                takeStoredDirectCheckout()?.let(owner::submitProviderReference)
            }
        }
    }

    val castingAuthorized: Boolean get() = owner.castingAuthorized
    val runtimeGrant: CommercialRuntimeGrant? get() = owner.runtimeGrant
    val sourceAuthorized: Boolean get() = owner.sourceAuthorized
    val state: CommercialActivationState get() = owner.state
    val productionReady: Boolean get() = runtime.productionReady

    fun restoreCachedGrant(): CommercialRuntimeGrant? = runtime.restoreCachedGrant()

    fun requestEmailCode(email: String) = owner.requestEmailCode(email)
    fun verifyEmailCode(code: String) = owner.verifyEmailCode(code)

    fun requestAccountDeletion() {
        if (owner.state !is CommercialActivationState.AccountAuthenticated &&
            owner.state !is CommercialActivationState.Authorized ||
            purchaseAdapter?.effectBusy == true) return
        AlertDialog.Builder(dialogContext)
            .setTitle("删除账号与授权数据")
            .setMessage(
                "这会删除账号的设备绑定和本地授权。不会代替商店或直付退款，也不会删除依法必须保留的支付记录。确定继续吗？",
            )
            .setNegativeButton("取消", null)
            .setPositiveButton("删除账号") { _, _ -> beginAccountDeletion() }
            .show()
    }

    /** Submit only the provider reference; the service must verify payment before device enrollment. */
    fun submitProviderReference(reference: CommercialProviderReference) =
        owner.submitProviderReference(reference)

    /** Deliver a direct browser callback to the pending adapter; a callback alone never authorizes. */
    fun consumeDirectCheckoutCallback(callback: String?): Boolean {
        val current = owner.state
        if (current is CommercialActivationState.Authorized ||
            current is CommercialActivationState.DeletingAccount ||
            current is CommercialActivationState.Locked &&
            current.reason == CommercialActivationLockReason.AccountDeleted) {
            purchaseAdapter?.fenceAccountDeletion()
            return false
        }
        val consumed = (purchaseAdapter as? DirectCheckoutCallbackConsumer)
            ?.consumeCheckoutCallback(callback) == true
        if (consumed && owner.state is CommercialActivationState.AccountAuthenticated) {
            takeStoredDirectCheckout()?.let(owner::submitProviderReference)
        }
        return consumed
    }

    fun renderLocked(root: FrameLayout, onOpenWirelessSettings: () -> Unit = {}) {
        removeLocked(root)
        val density = appContext.resources.displayMetrics.density
        fun px(value: Int) = (value * density).toInt()
        val scroll = ScrollView(appContext).apply {
            setBackgroundColor(SuperconnectTheme.canvas)
            isFillViewport = true
        }
        val stack = LinearLayout(appContext).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(px(24), px(28), px(24), px(28))
        }
        fun label(text: String, size: Float, bold: Boolean = false) = TextView(appContext).apply {
            this.text = text
            textSize = size
            gravity = Gravity.CENTER
            setTextColor(SuperconnectTheme.primaryText)
            if (bold) setTypeface(typeface, Typeface.BOLD)
            setPadding(px(10), px(8), px(10), px(8))
        }
        stack.addView(label("激活 Superconnect 正式版", 26f, true))
        stack.addView(label(
            "邮箱验证码只证明账号控制权；购买由商店或已批准直付与服务端验证，设备绑定后才可投屏。",
            15f,
        ))
        stateView = label("", 16f, true)
        stack.addView(stateView)
        emailInput = EditText(appContext).apply {
            hint = "统一账号邮箱"
            isSingleLine = true
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
        }
        stack.addView(emailInput, fieldParams(px(52), px(10)))
        requestButton = Button(appContext).apply {
            text = "请求邮件验证码"
            isAllCaps = false
            setOnClickListener { requestEmailCode(emailInput?.text?.toString().orEmpty()) }
        }
        stack.addView(requestButton, buttonParams(px(8)))
        codeInput = EditText(appContext).apply {
            hint = "六位验证码"
            isSingleLine = true
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
        }
        stack.addView(codeInput, fieldParams(px(52), px(8)))
        verifyButton = Button(appContext).apply {
            text = "验证账号"
            isAllCaps = false
            setOnClickListener { verifyEmailCode(codeInput?.text?.toString().orEmpty()) }
        }
        stack.addView(verifyButton, buttonParams(px(8)))

        val purchase = LinearLayout(appContext).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }
        purchase.addView(label("账号验证后，选择一次性购买或恢复：¥28 电脑投屏档 / ¥68 四平台互联档。", 14f))
        val supporter = purchaseButton("购买/恢复 ¥28 电脑投屏档", "com.superconnect.commercial.supporter6.v1")
        val allDevice = purchaseButton("购买/恢复 ¥68 四平台互联档", "com.superconnect.commercial.all-device66.v1")
        purchase.addView(supporter, buttonParams(px(6)))
        purchase.addView(allDevice, buttonParams(px(6)))
        purchaseButtons = listOf(supporter, allDevice)
        restoreButton = Button(appContext).apply {
            text = "恢复已验证购买"
            isAllCaps = false
            setOnClickListener { restorePurchase() }
        }
        purchase.addView(restoreButton, buttonParams(px(6)))
        stack.addView(purchase, linearParams(px(10)))

        wirelessButton = Button(appContext).apply {
            text = "无线连接 / 设置"
            isAllCaps = false
            contentDescription = "打开无线连接和接收设置；未授权时无线监听保持关闭"
            setOnClickListener { onOpenWirelessSettings() }
        }
        stack.addView(wirelessButton, buttonParams(px(10)))
        stack.addView(label(
            "没有免费档或订阅；¥666 是独立需求评估服务，不是 App 功能开关。",
            13f,
        ))
        deleteAccountButton = Button(appContext).apply {
            text = "删除账号与授权数据"
            isAllCaps = false
            contentDescription = "删除 Superconnect 账号、设备绑定和本地授权数据"
            setOnClickListener { requestAccountDeletion() }
        }
        stack.addView(deleteAccountButton, buttonParams(px(8)))
        scroll.addView(stack, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
        ))
        lockedOverlay = scroll
        root.addView(scroll, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        root.contentDescription = "商业授权未完成，投屏已锁定"
        renderState(owner.state)
    }

    fun removeLocked(root: FrameLayout) {
        lockedOverlay?.let(root::removeView)
        lockedOverlay = null
        stateView = null
        emailInput = null
        codeInput = null
        requestButton = null
        verifyButton = null
        restoreButton = null
        purchaseButtons = emptyList()
        wirelessButton = null
        deleteAccountButton = null
        root.contentDescription = null
    }

    override fun close() = runtime.close()

    private fun purchaseButton(label: String, productId: String) = Button(appContext).apply {
        text = label
        isAllCaps = false
        setOnClickListener { purchase(productId) }
    }

    private fun purchase(productId: String) {
        val adapter = purchaseAdapter ?: return
        val session = (owner.state as? CommercialActivationState.AccountAuthenticated)?.session ?: return
        if (adapter.effectBusy) return
        val callback: (Result<CommercialProviderReference>) -> Unit = { result ->
            result.getOrNull()?.let(owner::submitProviderReference)
            stateView?.post { renderState(owner.state) }
        }
        adapter.purchase(productId, session, callback)
        renderState(owner.state)
    }

    private fun restorePurchase() {
        if (purchaseChannel == CommercialPurchaseChannel.ApprovedDirectApk) {
            owner.restoreAccountGrant()
            return
        }
        val adapter = purchaseAdapter ?: return
        val session = (owner.state as? CommercialActivationState.AccountAuthenticated)?.session ?: return
        if (adapter.effectBusy) return
        adapter.restore(session) { result ->
            result.getOrNull()?.let(owner::submitProviderReference)
            stateView?.post { renderState(owner.state) }
        }
        renderState(owner.state)
    }

    private fun beginAccountDeletion() {
        val adapter = purchaseAdapter
        if (adapter?.effectBusy == true || adapter?.fenceAccountDeletion() == false) {
            AlertDialog.Builder(dialogContext)
                .setTitle("暂时无法删除账号")
                .setMessage("购买或恢复仍在处理，或本地回调隔离未完成。请稍后重试。")
                .setPositiveButton("知道了", null)
                .show()
            return
        }
        owner.deleteAccount()
    }

    private fun takeStoredDirectCheckout(): CommercialProviderReference.ApprovedDirectCheckout? =
        (purchaseAdapter as? DirectCheckoutReferenceHolder)?.takeStoredCheckoutReference()

    private fun renderState(value: CommercialActivationState) {
        val text = if (value is CommercialActivationState.Locked &&
            value.reason == CommercialActivationLockReason.AccountDeleted && localCleanupFailed) {
            "账号已从服务端删除，但本地授权隔离失败；请重新安装后再激活"
        } else when (value) {
            is CommercialActivationState.Locked -> when (value.reason) {
                CommercialActivationLockReason.ConfigurationUnavailable -> "锁定：生产授权服务配置缺失"
                CommercialActivationLockReason.AwaitingAccount -> "等待账号验证：请输入邮箱获取验证码"
                CommercialActivationLockReason.InvalidInput -> "锁定：输入无效"
                CommercialActivationLockReason.RequestFailed -> "锁定：验证码请求失败"
                CommercialActivationLockReason.EmailSessionRejected -> "锁定：验证码无效或已过期"
                CommercialActivationLockReason.PaymentUnverified -> "账号已验证，但支付未被服务端确认"
                CommercialActivationLockReason.DeviceRejected -> "锁定：设备绑定失败"
                CommercialActivationLockReason.GrantRejected -> "锁定：签名授权无效或已撤销"
                CommercialActivationLockReason.AccountDeleted -> "账号及授权数据已删除，请重新购买并绑定设备"
                CommercialActivationLockReason.Cancelled -> "锁定：激活已取消"
            }
            is CommercialActivationState.RequestingEmailCode -> "正在请求邮件验证码…"
            is CommercialActivationState.AwaitingEmailCode -> "等待邮件验证码（六位、一次性）"
            is CommercialActivationState.AccountAuthenticated -> "账号已验证，等待商店/直付验单"
            is CommercialActivationState.VerifyingPaymentOrRestore -> "正在由服务端验证购买或恢复…"
            is CommercialActivationState.EnrollingDevice -> "正在绑定本机安全设备密钥…"
            is CommercialActivationState.RefreshingGrant -> "正在刷新并验证签名授权…"
            is CommercialActivationState.DeletingAccount -> "正在删除账号与授权数据…"
            is CommercialActivationState.Authorized -> "已授权：可以进入投屏工作区"
        }
        stateView?.text = text
        val enabled = runtime.productionReady
        val purchaseAvailable = purchaseAdapter != null
        val effectBusy = purchaseAdapter?.effectBusy == true
        requestButton?.isEnabled = enabled && value is CommercialActivationState.Locked
        verifyButton?.isEnabled = value is CommercialActivationState.AwaitingEmailCode
        purchaseButtons.forEach {
            it.isEnabled = purchaseAvailable && !effectBusy &&
                value is CommercialActivationState.AccountAuthenticated
        }
        restoreButton?.isEnabled = purchaseAvailable && !effectBusy &&
            value is CommercialActivationState.AccountAuthenticated
        deleteAccountButton?.isEnabled = !effectBusy && value is CommercialActivationState.AccountAuthenticated
    }

    private fun fieldParams(height: Int, top: Int) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, height,
    ).apply { topMargin = top }

    private fun buttonParams(top: Int) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { topMargin = top }

    private fun linearParams(top: Int) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { topMargin = top }
}
