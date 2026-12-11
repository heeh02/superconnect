#if SC_MAC_PRIVATE_RECEIVER
import AppKit
import SwiftUI
import SuperconnectCore
import SuperconnectDesignSystem
import SuperconnectPrivateReverseSink

struct MacPrivateReceiverVideoSurface: NSViewRepresentable {
    let videoView: ReceiverVideoView

    func makeNSView(context: Context) -> ReceiverVideoView { videoView }
    func updateNSView(_ nsView: ReceiverVideoView, context: Context) {
        nsView.disableInteractiveInput()
    }
}

/// Fullscreen is a presentation of the existing receiver session. Leaving it only changes the
/// window presentation; it never stops or reconnects the underlying owner.
struct MacPrivateReceiverFullscreenView: View {
    @ObservedObject var model: MacPrivateReceiverViewModel
    @Binding var isFullscreen: Bool
    @Binding var hostingWindow: NSWindow?
    @State private var exitControlVisible = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                MacPrivateReceiverVideoSurface(videoView: model.videoView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                Button(MacReceiverExperienceCopy.text(.exitFullscreen), action: exitFullscreen)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("receiver-fullscreen-exit")
                    .accessibilityLabel(MacReceiverExperienceCopy.text(.exitFullscreen))
                    .accessibilityHint("退出全屏但保持接收连接。")
                    .accessibilityHidden(false)
                    .padding(.top, 18)
                    .padding(.trailing, 18)
                    .opacity(exitControlVisible ? 1 : 0)
                    .allowsHitTesting(exitControlVisible)
                    .zIndex(2)
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    exitControlVisible = MacStandardGUIContract
                        .shouldRevealReceiverFullscreenExitControl(
                            pointerX: location.x,
                            width: geometry.size.width
                        )
                case .ended:
                    exitControlVisible = false
                }
            }
        }
        .background(Color.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            exitControlVisible = false
            model.endInteractiveInput(reason: "fullscreen_view")
            model.videoView.disableInteractiveInput()
        }
        .onDisappear {
            model.videoView.disableInteractiveInput()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSWindow.didExitFullScreenNotification
        )) { notification in
            guard let window = notification.object as? NSWindow,
                  let hostingWindow,
                  window === hostingWindow else { return }
            isFullscreen = false
        }
        .onExitCommand(perform: exitFullscreen)
    }

    private func exitFullscreen() {
        guard isFullscreen else { return }
        isFullscreen = false
        guard let hostingWindow,
              hostingWindow.styleMask.contains(.fullScreen) else { return }
        DispatchQueue.main.async {
            guard hostingWindow.styleMask.contains(.fullScreen) else { return }
            hostingWindow.toggleFullScreen(nil)
        }
    }
}
#endif
