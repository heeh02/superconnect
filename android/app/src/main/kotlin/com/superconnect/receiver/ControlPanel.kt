package com.superconnect.receiver

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView

/**
 * Settings / quick-toggles / cheat-sheet overlay — Kotlin/View port of harmony `ui/ControlPanel.ets`
 * Built entirely in code (no XML) to match the rest of the receiver. Opened from the preview or by
 * long-pressing the [FloatingBall]; a snapshot
 * of state is passed at construction, toggles report changes through [Callbacks], a tap on the dim
 * backdrop or ✕ closes it.
 */
internal class ControlPanel(
    context: Context,
    private val s: State,
    private val cb: Callbacks,
) : FrameLayout(context) {

    data class State(
        val presentation: ReceiverPresentationSnapshot, val wiredPort: Int, val lanPort: Int,
        val vWidth: Int, val vHeight: Int, val vCodec: String,
        val wirelessOn: Boolean, val wifiIp: String,
        val pairedPeers: List<String>,
        val fingerAsPen: Boolean, val drawingMode: Boolean,
        val controlAvailable: Boolean, val inputEnabled: Boolean, val ballHidden: Boolean,
        val receiverFullscreen: Boolean,
        val inspectorSource: () -> ReceiverSessionInspectorSource,
    )

    class Callbacks(
        val onFingerAsPen: (Boolean) -> Unit,
        val onDrawingMode: (Boolean) -> Unit,
        val onEnableInput: (Boolean) -> Unit,
        val onHideBall: (Boolean) -> Unit,
        val onKeyboard: () -> Unit,
        val onToggleWireless: (Boolean) -> Unit,
        val onForgetPeer: (String) -> Unit,
        val onExitFullscreen: () -> Unit,
        val onClose: () -> Unit,
    )

    private val dp = resources.displayMetrics.density
    private fun px(v: Int) = (v * dp).toInt()
    private val card: LinearLayout
    private var coveredSiblings: List<Pair<View, Int>> = emptyList()
    private val accent = SuperconnectTheme.accent
    private val primaryText = SuperconnectTheme.primaryText
    private val secondaryText = SuperconnectTheme.secondaryText
    private val tertiaryText = SuperconnectTheme.tertiaryText

    init {
        layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
        setBackgroundColor(SuperconnectTheme.scrim)         // dim backdrop
        setOnClickListener { cb.onClose() }                 // tap outside the card closes

        card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(SuperconnectTheme.surface)
                setStroke(px(1), SuperconnectTheme.outline)
                cornerRadius = px(SuperconnectTheme.radiusLarge).toFloat()
            }
            setPadding(
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
            )
            isClickable = true                              // swallow taps so they don't close the panel
        }
        val cardLp = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER)
        cardLp.setMargins(
            px(SuperconnectTheme.padding),
            px(SuperconnectTheme.padding),
            px(SuperconnectTheme.padding),
            px(SuperconnectTheme.padding),
        )
        addView(card, cardLp)

        // header
        card.addView(LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply {
                text = "控制面板"; setTextColor(primaryText)
                textSize = SuperconnectTheme.headingSize
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = "✕"; setTextColor(secondaryText)
                contentDescription = "关闭控制面板"
                textSize = SuperconnectTheme.headingSize
                gravity = Gravity.CENTER
                isFocusable = true
                setOnClickListener { cb.onClose() }
            }, LinearLayout.LayoutParams(px(48), px(48)))
        })

        val scroll = ScrollView(context).apply { isVerticalScrollBarEnabled = false }
        val col = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        scroll.addView(col)
        // The card is bounded by the current viewport in onMeasure. Its body can shrink
        // independently of the header, including when an already-open panel rotates.
        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0, 1f,
        ).apply { topMargin = px(SuperconnectTheme.gap) })

        if (s.receiverFullscreen && s.controlAvailable) {
            section(col, "本次会话")
            toggleRow(col, "允许触控和键盘回传", s.inputEnabled, cb.onEnableInput)
            caption(col, "默认仅查看。开启后，手势和输入内容会发送给已连接的设备。退出全屏时自动关闭。")
        }
        if (s.receiverFullscreen && s.inputEnabled && s.presentation.control == ReceiverPresentationControl.Remote) {
            section(col, "快捷开关")
            toggleRow(col, "手指当笔（无触控笔也能手写）", s.fingerAsPen, cb.onFingerAsPen)
            toggleRow(col, "绘画模式（触控笔 · 手掌防误触）", s.drawingMode, cb.onDrawingMode)
            toggleRow(col, "隐藏悬浮球", s.ballHidden, cb.onHideBall)
            col.addView(Button(context).apply {
                text = "显示软键盘 ⌨"; isAllCaps = false
                textSize = SuperconnectTheme.bodySize
                setTextColor(accent)
                setOnClickListener { cb.onKeyboard(); cb.onClose() }
            }, rowLp())
        }

        section(col, "显示模式")
        if (s.receiverFullscreen) {
            col.addView(Button(context).apply {
                text = "退出全屏 · 回到预览"
                contentDescription = "退出全屏，返回投屏预览和模式选择"
                isAllCaps = false
                textSize = SuperconnectTheme.bodySize
                setTextColor(accent)
                setOnClickListener { cb.onExitFullscreen(); cb.onClose() }
            }, rowLp())
        } else {
            caption(col, "预览模式 · 确认画面后可进入全屏协作")
        }

        section(col, "协同状态")
        val diagnostics = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        col.addView(Button(context).apply {
            text = "查看连接诊断"
            contentDescription = "展开连接诊断"
            isAllCaps = false
            textSize = SuperconnectTheme.bodySize
            setTextColor(accent)
            setOnClickListener {
                val expand = diagnostics.childCount == 0
                if (expand) {
                    diagnostics.addView(ReceiverSessionInspectorView(context, s.inspectorSource), rowLp())
                    diagnostics.visibility = View.VISIBLE
                } else {
                    // Detaching the inspector also cancels its periodic refresh.
                    diagnostics.removeAllViews()
                    diagnostics.visibility = View.GONE
                }
                text = if (expand) "收起连接诊断" else "查看连接诊断"
                contentDescription = if (expand) "收起连接诊断" else "展开连接诊断"
            }
        }, rowLp())
        col.addView(diagnostics, rowLp())

        section(col, "连接状态")
        infoRow(col, "状态", receiverPresentationCopy(s.presentation).headline)
        infoRow(col, "USB 端口", s.wiredPort.toString())
        infoRow(col, "分辨率", if (s.vWidth > 0) "${s.vWidth} × ${s.vHeight}" else "—")
        infoRow(col, "编码", if (s.vCodec.isNotEmpty()) s.vCodec.uppercase() else "—")

        section(col, "无线连接")
        toggleRow(col, "无线模式 (Wi‑Fi)", s.wirelessOn, cb.onToggleWireless)
        infoRow(col, "Wi‑Fi 地址",
            if (!s.wirelessOn) "关闭（USB 可用）"
            else if (s.wifiIp.isEmpty()) "未连接 Wi-Fi"
            else if (s.lanPort > 0) "${s.wifiIp} : ${s.lanPort}"
            else "正在监听 ${s.wifiIp}")
        caption(col, if (s.wirelessOn) "同一 Wi‑Fi 下，支持自动发现的设备可以找到本机。也可在发送端手动输入上面的地址和端口。"
        else "开启后，同一 Wi‑Fi 下的设备可无线连接。切换无线模式不会重启 USB 连接。")

        section(col, "已配对设备")
        if (s.pairedPeers.isEmpty()) {
            caption(col, "暂无。首次连接时，核对设备名称并点「允许」即可记住该设备。")
        } else {
            for (peer in s.pairedPeers) {
                col.addView(LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                    addView(TextView(context).apply {
                        text = peer; setTextColor(primaryText)
                        textSize = SuperconnectTheme.smallSize; maxLines = 1
                    }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                    addView(Button(context).apply {
                        text = "移除"; isAllCaps = false
                        textSize = SuperconnectTheme.captionSize
                        setTextColor(accent)
                        setOnClickListener { cb.onForgetPeer(peer) }
                    })
                }, rowLp())
            }
        }

        section(col, "触控板手势")
        cheatRow(col, "移动", "单指滑动")
        cheatRow(col, "单击 / 右键", "轻点 / 双指轻点")
        cheatRow(col, "滚动 / 缩放", "双指滑动 / 双指捏合")
        cheatRow(col, "拖动", "按住滑动，松手放下")

        section(col, "键盘映射")
        cheatRow(col, "⊙ Meta", "⌥ Option")
        cheatRow(col, "Caps", "切换中 / 英文输入")
        cheatRow(col, "方向键 / 功能键", "已映射，直接用外接键盘")

        section(col, "画质设置")
        caption(col, "如果发送端提供画质设置，可在发送端调整分辨率、刷新率、编码或码率。")
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(1)
        val height = MeasureSpec.getSize(heightMeasureSpec).coerceAtLeast(1)
        val chrome = receiverChromeLayout(width, height, dp)
        val params = card.layoutParams as LayoutParams
        params.width = chrome.controlPanelWidthPx
        params.height = minOf(
            chrome.controlPanelMaxHeightPx + px(48 + SuperconnectTheme.padding * 2 + SuperconnectTheme.gap),
            (height - params.topMargin - params.bottomMargin).coerceAtLeast(1),
        )
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        val container = parent as? ViewGroup ?: return
        val siblings = ArrayList<Pair<View, Int>>(container.childCount)
        var highestZ = 0f
        for (index in 0 until container.childCount) {
            val sibling = container.getChildAt(index)
            if (sibling === this) continue
            highestZ = maxOf(highestZ, sibling.z)
            siblings.add(sibling to sibling.importantForAccessibility)
            sibling.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        coveredSiblings = siblings
        // Child order alone cannot cover the elevated mode bar or settings button.
        // Keep their press-animation headroom below the whole modal, including its scrim.
        elevation = maxOf(px(16).toFloat(), highestZ + px(8))
    }

    override fun onDetachedFromWindow() {
        for ((sibling, previous) in coveredSiblings) {
            if (sibling.importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS) {
                sibling.importantForAccessibility = previous
            }
        }
        coveredSiblings = emptyList()
        super.onDetachedFromWindow()
    }

    private fun rowLp() = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
    ).apply {
        topMargin = px(SuperconnectTheme.gap / 3)
        bottomMargin = px(SuperconnectTheme.gap / 3)
    }

    private fun section(parent: LinearLayout, title: String) {
        parent.addView(TextView(parent.context).apply {
            text = title; setTextColor(accent); textSize = SuperconnectTheme.smallSize
            setTypeface(typeface, android.graphics.Typeface.NORMAL)
        }, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply {
            topMargin = px(SuperconnectTheme.padding)
            bottomMargin = px(SuperconnectTheme.gap / 6)
        })
    }

    private fun infoRow(parent: LinearLayout, label: String, value: String) {
        parent.addView(LinearLayout(parent.context).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(TextView(context).apply {
                text = label; setTextColor(secondaryText); textSize = SuperconnectTheme.bodySize
            },
                LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = value; setTextColor(primaryText)
                textSize = SuperconnectTheme.bodySize; gravity = Gravity.END
            })
        }, rowLp())
    }

    private fun toggleRow(parent: LinearLayout, label: String, on: Boolean, onChange: (Boolean) -> Unit) {
        parent.addView(LinearLayout(parent.context).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply {
                text = label; setTextColor(primaryText); textSize = SuperconnectTheme.bodySize
            },
                LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(Switch(context).apply {
                contentDescription = label
                isChecked = on
                setOnCheckedChangeListener { _, v -> onChange(v) }
            })
        }, rowLp())
    }

    private fun cheatRow(parent: LinearLayout, action: String, how: String) {
        parent.addView(LinearLayout(parent.context).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(TextView(context).apply {
                text = action; setTextColor(primaryText); textSize = SuperconnectTheme.smallSize
            },
                LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = how; setTextColor(secondaryText); textSize = SuperconnectTheme.smallSize
            })
        }, rowLp())
    }

    private fun caption(parent: LinearLayout, text: String) {
        parent.addView(TextView(parent.context).apply {
            this.text = text; setTextColor(tertiaryText)
            textSize = SuperconnectTheme.captionSize
        }, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = px(SuperconnectTheme.gap / 6) })
    }

}
