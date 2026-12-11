// Generated from ui/receiver-display-mode-v1.json. Do not edit.
export class ReceiverDisplayModeContract {
  static readonly id: string = 'SC-RECEIVER-DISPLAY-v1';
  static readonly defaultPreviewAspect: number = 1.6;
  static readonly previewMaxWidthFraction: number = 0.78;
  static readonly previewMaxHeightFraction: number = 0.72;
  static readonly edgeExitReveal: number = 44;
  static readonly edgeExitFullLabelMs: number = 1800;
  static readonly edgeExitDockDurationMs: number = 220;
  static readonly edgeExitDockedAlpha: number = 0.42;
}

export class ReceiverExperienceCopyKeys {
  static readonly devices: string = 'devices';
  static readonly settings: string = 'settings';
  static readonly sendThisDevice: string = 'sendThisDevice';
  static readonly receiveScreen: string = 'receiveScreen';
  static readonly connect: string = 'connect';
  static readonly cancel: string = 'cancel';
  static readonly stop: string = 'stop';
  static readonly disconnect: string = 'disconnect';
  static readonly fullscreen: string = 'fullscreen';
  static readonly exitFullscreen: string = 'exitFullscreen';
  static readonly restoreControls: string = 'restoreControls';
  static readonly viewOnly: string = 'viewOnly';
  static readonly available: string = 'available';
  static readonly active: string = 'active';
  static readonly paused: string = 'paused';
  static readonly peerNotReady: string = 'peerNotReady';
  static readonly invalidAddress: string = 'invalidAddress';
  static readonly invalidPort: string = 'invalidPort';
  static readonly cancelled: string = 'cancelled';
  static readonly againStart: string = 'againStart';
  static readonly internalTesting: string = 'internalTesting';
}

export class ReceiverExperienceSemantics {
  static readonly mediaAndControlIndependent: boolean = true;
  static readonly streamingDoesNotImplyControl: boolean = true;
  static readonly viewOnlySendsNoInput: boolean = true;
  static readonly backPreservesSession: boolean = true;
  static readonly stopEndsSession: boolean = true;
  static readonly unknownPeerControlReasonIsNotExposed: boolean = true;
}
