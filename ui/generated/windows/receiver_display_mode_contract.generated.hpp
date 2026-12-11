// Generated from ui/receiver-display-mode-v1.json. Do not edit.
#pragma once

namespace superconnect::receiver_display {
inline constexpr char contractId[] = "SC-RECEIVER-DISPLAY-v1";
inline constexpr double defaultPreviewAspect = 1.6;
inline constexpr double previewMaxWidthFraction = 0.78;
inline constexpr double previewMaxHeightFraction = 0.72;
inline constexpr int edgeExitReveal = 44;
inline constexpr int edgeExitFullLabelMs = 1800;
inline constexpr int edgeExitDockDurationMs = 220;
inline constexpr double edgeExitDockedAlpha = 0.42;
inline constexpr char copyKeyDevices[] = "devices";
inline constexpr char copyKeySettings[] = "settings";
inline constexpr char copyKeySendThisDevice[] = "sendThisDevice";
inline constexpr char copyKeyReceiveScreen[] = "receiveScreen";
inline constexpr char copyKeyConnect[] = "connect";
inline constexpr char copyKeyCancel[] = "cancel";
inline constexpr char copyKeyStop[] = "stop";
inline constexpr char copyKeyDisconnect[] = "disconnect";
inline constexpr char copyKeyFullscreen[] = "fullscreen";
inline constexpr char copyKeyExitFullscreen[] = "exitFullscreen";
inline constexpr char copyKeyRestoreControls[] = "restoreControls";
inline constexpr char copyKeyViewOnly[] = "viewOnly";
inline constexpr char copyKeyAvailable[] = "available";
inline constexpr char copyKeyActive[] = "active";
inline constexpr char copyKeyPaused[] = "paused";
inline constexpr char copyKeyPeerNotReady[] = "peerNotReady";
inline constexpr char copyKeyInvalidAddress[] = "invalidAddress";
inline constexpr char copyKeyInvalidPort[] = "invalidPort";
inline constexpr char copyKeyCancelled[] = "cancelled";
inline constexpr char copyKeyAgainStart[] = "againStart";
inline constexpr char copyKeyInternalTesting[] = "internalTesting";
inline constexpr bool mediaAndControlIndependent = true;
inline constexpr bool streamingDoesNotImplyControl = true;
inline constexpr bool viewOnlySendsNoInput = true;
inline constexpr bool backPreservesSession = true;
inline constexpr bool stopEndsSession = true;
inline constexpr bool unknownPeerControlReasonIsNotExposed = true;
inline constexpr bool desktopInteractiveMirrorEnabled = true;
inline constexpr bool desktopInteractiveMirrorDefaultOptIn = false;
inline constexpr bool canCaptureDesktopInteractiveMirror(
    bool explicitOptIn, bool sessionReady, bool recordActive, bool negotiatedControl,
    bool sourceConsented, bool injectionAvailable, bool presentedGeometryValid,
    bool focused, bool contentHit) {
  return desktopInteractiveMirrorEnabled && explicitOptIn && sessionReady && recordActive &&
      negotiatedControl && sourceConsented && injectionAvailable && presentedGeometryValid &&
      focused && contentHit;
}
inline constexpr bool requiresInteractiveMirrorRelease(
    bool explicitOptIn, bool sessionReady, bool recordActive, bool negotiatedControl,
    bool sourceConsented, bool injectionAvailable, bool presentedGeometryValid,
    bool focused, bool disconnected, bool revoked) {
  return disconnected || revoked || !explicitOptIn || !sessionReady || !recordActive ||
      !negotiatedControl || !sourceConsented || !injectionAvailable ||
      !presentedGeometryValid || !focused;
}
}  // namespace superconnect::receiver_display
