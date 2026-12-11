import UIKit

extension IPadRootViewController {
    @objc func enterFullscreen() {
        guard commercialAccess.castingAuthorized, hasDecodedFrame, !isFullscreen else { return }
        previewConstraints.forEach { $0.isActive = false }
        display.removeFromSuperview()
        isFullscreen = true
        guiState = .presenting
        let controller = IPadFullscreenViewController(display: display) { [weak self] in
            self?.exitFullscreen()
        }
        present(controller, animated: false)
        renderGUI()
    }

    func exitFullscreenForReceiverInterruption() {
        exitFullscreen()
    }

    private func exitFullscreen() {
        guard isFullscreen else { return }
        isFullscreen = false
        dismiss(animated: false) { [weak self] in
            guard let self else { return }
            self.view.addSubview(self.display)
            NSLayoutConstraint.activate(self.previewConstraints)
            self.renderGUI()
        }
    }
}

@MainActor
private final class IPadFullscreenViewController: UIViewController {
    private let display: IPadReceiverDisplayView
    private let onExit: () -> Void
    private let exitButton = UIButton(type: .system)

    init(display: IPadReceiverDisplayView, onExit: @escaping () -> Void) {
        self.display = display
        self.onExit = onExit
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        display.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(display)
        NSLayoutConstraint.activate([
            display.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            display.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            display.topAnchor.constraint(equalTo: view.topAnchor),
            display.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        var configuration = UIButton.Configuration.filled()
        configuration.title = "退出全屏"
        configuration.baseBackgroundColor = .secondarySystemBackground
        exitButton.configuration = configuration
        exitButton.accessibilityLabel = "退出全屏"
        exitButton.accessibilityHint = "从屏幕边缘靠近或按 Escape 显示此控件"
        exitButton.accessibilityIdentifier = "receiver-exit-fullscreen"
        exitButton.addTarget(self, action: #selector(exitFullscreen), for: .touchUpInside)
        exitButton.alpha = 0.01
        exitButton.isAccessibilityElement = true
        exitButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(exitButton)
        NSLayoutConstraint.activate([
            exitButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            exitButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            exitButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(revealExit))
        edge.edges = .right
        view.addGestureRecognizer(edge)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(exitByKeyboard))]
    }

    @objc private func revealExit() {
        UIView.animate(withDuration: 0.15) { self.exitButton.alpha = 1 }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideExit), object: nil)
        perform(#selector(hideExit), with: nil, afterDelay: 3)
    }

    @objc private func hideExit() {
        UIView.animate(withDuration: 0.25) { self.exitButton.alpha = 0.01 }
    }

    @objc private func exitFullscreen() { onExit() }
    @objc private func exitByKeyboard() { onExit() }
}
