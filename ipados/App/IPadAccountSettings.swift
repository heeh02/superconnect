import UIKit

@MainActor
final class IPadAccountSettingsViewController: UIViewController {
    private weak var access: IPadCommercialAccessGate?
    private let status = UILabel()
    private let deleteButton = UIButton(type: .system)

    init(access: IPadCommercialAccessGate) {
        self.access = access
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "账户设置"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closeSettings)
        )

        let heading = UILabel()
        heading.text = "删除账号与授权数据"
        heading.font = .preferredFont(forTextStyle: .title2)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0

        let explanation = UILabel()
        explanation.text = "删除会移除 Superconnect 账号与设备绑定，并在服务器确认后清除本机邮箱会话、签名授权和待处理的购买/恢复引用。此操作不会申请 App Store 退款，也不会删除 App Store 或支付服务商依法需保留的交易记录。未来恢复购买仍需重新完成服务端验证和设备绑定。"
        explanation.font = .preferredFont(forTextStyle: .body)
        explanation.adjustsFontForContentSizeCategory = true
        explanation.textColor = .secondaryLabel
        explanation.numberOfLines = 0

        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = "删除账号与授权数据"
        configuration.baseBackgroundColor = .systemRed
        deleteButton.configuration = configuration
        deleteButton.accessibilityIdentifier = "account-delete"
        deleteButton.addTarget(self, action: #selector(confirmDeletion), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [heading, explanation, status, deleteButton])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 32),
        ])

        access?.onAccountDeletionStateChanged = { [weak self] state in
            self?.render(state)
        }
        render(access?.accountDeletionState ?? .idle)
    }

    @objc private func closeSettings() {
        dismiss(animated: true)
    }

    @objc private func confirmDeletion() {
        guard access?.hasAuthenticatedAccount == true,
              access?.accountDeletionState != .deleting,
              presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "确认删除账号与授权数据？",
            message: "服务器确认删除后，本机会话、签名授权和待处理购买/恢复状态将立即清除，Receiver 也会停止并返回锁定。此操作不会申请 App Store 退款。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认删除", style: .destructive) { [weak self] _ in
            self?.access?.deleteAccount()
        })
        present(alert, animated: true)
    }

    private func render(_ state: IPadAccountDeletionState) {
        let authenticated = access?.hasAuthenticatedAccount == true
        switch state {
        case .idle:
            status.text = authenticated ? "需要一次明确确认；请求开始不会清除任何本地状态。" : "需要重新登录邮箱账户。"
        case .deleting:
            status.text = "正在等待服务器确认删除；本地会话和授权保持不变。"
        case .failed:
            status.text = "服务器未确认删除；本地会话、签名授权和购买/恢复状态均未更改。"
        case .succeeded:
            status.text = "服务器已确认删除；本机已锁定。"
        case .serverDeletedLocalCleanupPartial:
            status.text = "服务器已删除账号，但部分本地清理未完成；应用保持锁定，旧授权不会恢复。"
        }
        deleteButton.isEnabled = access?.isAccountDeletionAvailable == true
        status.accessibilityValue = status.text
    }
}
