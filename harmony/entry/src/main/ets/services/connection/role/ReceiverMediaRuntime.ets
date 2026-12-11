import { effectiveLowLatency } from '../OptionalMediaAuxiliary';
import type { DecoderFatalAction, DecoderFatalEvent } from '../DecoderFatalLifecycle';
import {
  DecoderFatalActionKind,
  DecoderFatalEventKind,
  DecoderFatalLifecycle,
} from '../DecoderFatalLifecycle';
import {
  VideoMetadataKind,
  VideoSubmissionOutcome,
  VideoSubmissionPath,
  VideoSubmissionPolicy,
} from '../VideoSubmissionPolicy';
import {
  CoreReceiverProgressRuntime,
  ReceiverFatalReason,
  ReceiverProgressPhase,
} from '../ReceiverProgress';
import type { ReceiverProgressSnapshot } from '../ReceiverProgress';
import { hasVideoMeta, parseVideoMeta, VideoMetaParse } from '../../../protocol/VideoFrameMeta';
import sc, { DecoderEvent as NativeDecoderEvent, DecoderStats } from 'libsuperconnect.so';
import type { ReceiverProgressStageEvent } from 'libsuperconnect.so';
import {
  PresentationFactKind,
  PresentationReason,
} from '../../../presentation/ReceiverPresentationTypes';
import type { RecoveryAnchorEffect, RecoveryAnchorIdentity } from '../RecoveryAnchorTransaction';
import {
  RecoveryAnchorEffectKind,
  RecoveryAnchorStage,
  RecoveryAnchorTracker,
} from '../RecoveryAnchorTransaction';

interface DecoderConfigSnapshot {
  width: number;
  height: number;
  codec: string;
  hdr: string;
  lowLatency: boolean;
  refreshRate: number;
}

// Decoder need-IDR reasons (video_decoder.h DecoderNeedKeyframeReason) mapped to the stable control
// reasons consumed by the Mac. Only NETWORK-loss reasons count as congestion on the sender side.
const DECODER_EVENT_REASONS: string[] = ['', 'decoder_backlog', 'decoder_input_failure', 'decoder_error'];

/** Typed effects emitted at the boundary between native media and connection/auxiliary routing. */
export class ReceiverMediaRuntimeHooks {
  readonly requestReliableAnchor: (reason: string) => void;
  readonly requestConfigRearm: () => void;
  readonly acknowledgeAnchor: (epochHi: number, epochLo: number, sourceFrameId: number) => void;
  readonly acknowledgeRecovery: (identity: RecoveryAnchorIdentity) => void;
  readonly outputRecovery: (identity: RecoveryAnchorIdentity) => void;
  readonly notifyAuxiliaryAnchor: () => void;
  readonly recordAuxiliaryFrame: () => void;
  readonly publishProgress: (report: Uint8Array) => void;
  readonly publishProgressState: (snapshot: ReceiverProgressSnapshot) => void;
  readonly publishStreaming: () => void;
  readonly publishStreamInfo: (width: number, height: number, codec: string, hdr: string) => void;
  readonly publishLowLatency: (enabled: boolean) => void;
  readonly publishPresentation: (kind: PresentationFactKind, reason: PresentationReason,
    first: number, second: number) => void;
  readonly log: (message: string) => void;

  constructor(requestReliableAnchor: (reason: string) => void,
              requestConfigRearm: () => void,
              acknowledgeAnchor: (epochHi: number, epochLo: number, sourceFrameId: number) => void,
              acknowledgeRecovery: (identity: RecoveryAnchorIdentity) => void,
              outputRecovery: (identity: RecoveryAnchorIdentity) => void,
              notifyAuxiliaryAnchor: () => void,
              recordAuxiliaryFrame: () => void,
              publishProgress: (report: Uint8Array) => void,
              publishProgressState: (snapshot: ReceiverProgressSnapshot) => void,
              publishStreaming: () => void,
              publishStreamInfo: (width: number, height: number, codec: string, hdr: string) => void,
              publishLowLatency: (enabled: boolean) => void,
              publishPresentation: (kind: PresentationFactKind, reason: PresentationReason,
                first: number, second: number) => void,
              log: (message: string) => void) {
    this.requestReliableAnchor = requestReliableAnchor;
    this.requestConfigRearm = requestConfigRearm;
    this.acknowledgeAnchor = acknowledgeAnchor;
    this.acknowledgeRecovery = acknowledgeRecovery;
    this.outputRecovery = outputRecovery;
    this.notifyAuxiliaryAnchor = notifyAuxiliaryAnchor;
    this.recordAuxiliaryFrame = recordAuxiliaryFrame;
    this.publishProgress = publishProgress;
    this.publishProgressState = publishProgressState;
    this.publishStreaming = publishStreaming;
    this.publishStreamInfo = publishStreamInfo;
    this.publishLowLatency = publishLowLatency;
    this.publishPresentation = publishPresentation;
    this.log = log;
  }
}

/**
 * Receiver-owned media runtime. It owns decoder callback/config/submission/fatal/progress state,
 * while ReceiverConnection retains sockets, listener lifecycle and optional-route orchestration.
 */
export class ReceiverMediaRuntime {
  private hooks: ReceiverMediaRuntimeHooks;
  private videoSubmissionPolicy: VideoSubmissionPolicy = new VideoSubmissionPolicy();
  private decoderFatalLifecycle: DecoderFatalLifecycle = new DecoderFatalLifecycle();
  private decoderConfig: DecoderConfigSnapshot | null = null;
  private receiverProgress: CoreReceiverProgressRuntime = new CoreReceiverProgressRuntime(sc);
  private recoveryAnchor: RecoveryAnchorTracker = new RecoveryAnchorTracker();
  private receiverProgressTimer: number = -1;
  private receiverProgressTicks: number = 0;
  private receiverSessionActive: boolean = false;
  private streamingPublished: boolean = false;
  private lastDecoderKeyframeReqMs: number = 0;
  private lastFr120LogMs: number = 0;

  constructor(hooks: ReceiverMediaRuntimeHooks) {
    this.hooks = hooks;
  }

  isProgressAvailable(): boolean {
    try {
      return this.receiverProgress.isAvailable() && sc.coreMediaRecoveryAbiVersion() === 1 &&
        typeof sc.coreReceiverProgressWatchFrame === 'function' &&
        typeof sc.setReceiverProgressStageCallback === 'function';
    } catch (e) { return false; }
  }

  start(): void {
    sc.setReceiverProgressStageCallback((event: ReceiverProgressStageEvent): void => {
      this.handleRecoveryStage(event);
    });
    sc.setDecoderEventCallback((rawEvent: NativeDecoderEvent | number): void => {
      // Older native modules emitted only a numeric reason. Preserve that recoverable path, but never
      // destroy a codec without the current generation carried by the typed fatal event.
      if (typeof rawEvent === 'number') {
        const legacyTag: string = DECODER_EVENT_REASONS[rawEvent] ?? 'decoder_unknown';
        this.enterRecovery(this.reasonForDecoderEvent(rawEvent), false);
        this.requestReliableAnchor(legacyTag);
        return;
      }
      const tag: string = DECODER_EVENT_REASONS[rawEvent.reason] ?? 'decoder_unknown';
      if (!rawEvent.fatal) {
        this.enterRecovery(this.reasonForDecoderEvent(rawEvent.reason), false);
        this.requestReliableAnchor(tag);
        return;
      }
      const actions: DecoderFatalAction[] = this.decoderFatalLifecycle.apply({
        kind: DecoderFatalEventKind.Fatal,
        generation: rawEvent.decoderGeneration,
        replacementGeneration: 0,
        errorCode: rawEvent.errorCode,
      });
      if (actions.length > 0) {
        this.publishProgressSnapshot();
      }
      this.runDecoderFatalActions(actions);
    });
  }

  startProgressReporting(): void {
    this.startProgressTimer();
  }

  /** Keep the last frame visible while the sender switches back to reliable video. */
  beginReliableTransportFallback(): void {
    this.recoveryAnchor.reset();
    this.streamingPublished = false;
    this.hooks.publishPresentation(PresentationFactKind.MediaDegraded,
      PresentationReason.UdpFallback, 0, 0);
  }

  configure(width: number, height: number, codec: string, hdr: string, lowLatency: boolean,
            refreshRate: number, auxiliaryAvailable: boolean, auxiliaryLive: boolean): boolean {
    const authorizedLowLatency: boolean = effectiveLowLatency(lowLatency, auxiliaryAvailable);
    this.streamingPublished = false;
    const config: DecoderConfigSnapshot = {
      width: width,
      height: height,
      codec: codec,
      hdr: hdr,
      lowLatency: authorizedLowLatency,
      refreshRate: refreshRate,
    };
    this.decoderConfig = config;
    this.recoveryAnchor.reset();
    const generation: number = this.applyDecoderConfig(config);
    this.receiverProgress.awaitingAnchor();
    this.publishProgressSnapshot();
    this.runDecoderFatalActions(this.decoderFatalLifecycle.apply({
      kind: DecoderFatalEventKind.Configured,
      generation: generation,
      replacementGeneration: 0,
      errorCode: 0,
    }));
    this.hooks.publishLowLatency(authorizedLowLatency);
    this.hooks.publishStreamInfo(width, height, codec, hdr);
    this.hooks.publishPresentation(PresentationFactKind.MediaConfigured,
      PresentationReason.None, width, height);
    this.hooks.log('decoder armed ' + width + '×' + height + ' ' + codec + ' hdr=' + hdr
      + ' ll=' + authorizedLowLatency);
    // An auxiliary frame can race ahead of reliable video_config. Once native is armed, request a
    // fresh reliable anchor so a static screen cannot remain black until the next periodic anchor.
    if (auxiliaryLive) {
      this.hooks.requestConfigRearm();
    }
    return authorizedLowLatency;
  }

  /** FrameIdentityV1 chokepoint shared by complete reliable and auxiliary access units. */
  pushVideo(payload: Uint8Array, isKeyframe: boolean, path: VideoSubmissionPath): void {
    const via: string = path === VideoSubmissionPath.Tcp ? 'tcp' : 'udp';
    let sourceFrameId: number = 0;
    let au: Uint8Array = payload;
    let metadataKind: VideoMetadataKind = VideoMetadataKind.Legacy;
    let epochHi: number = 0;
    let epochLo: number = 0;
    const parsed: VideoMetaParse | null = parseVideoMeta(payload);
    if (parsed !== null) {
      sourceFrameId = parsed.fields.sourceFrameID;
      au = parsed.rest;
      if (parsed.version >= 2) {
        metadataKind = VideoMetadataKind.ValidV2;
        epochHi = parsed.fields.streamEpochHi;
        epochLo = parsed.fields.streamEpochLo;
      } else {
        metadataKind = VideoMetadataKind.ValidV1;
      }
    } else if (hasVideoMeta(payload)) {
      metadataKind = VideoMetadataKind.Malformed;
    }
    let progressFrameId: number = 0;
    let recoveryTransaction: boolean = false;
    let recoveryBound: boolean = false;
    const outcome: VideoSubmissionOutcome = this.videoSubmissionPolicy.submit({
      path: path,
      isKeyframe: isKeyframe,
      metadataKind: metadataKind,
      epochHi: epochHi,
      epochLo: epochLo,
    }, (): number => {
      // This callback runs only after v2 epoch/keyframe validation. ReceiverComplete is therefore a
      // complete, metadata-valid AU fact even when the native decoder subsequently rejects it.
      progressFrameId = this.receiverProgress.recordReceiverComplete(sourceFrameId, isKeyframe);
      if (progressFrameId <= 0) { return 3; }
      if (path === VideoSubmissionPath.Tcp && isKeyframe && metadataKind === VideoMetadataKind.ValidV2) {
        recoveryTransaction = this.recoveryAnchor.bind(
          epochHi, epochLo, sourceFrameId, progressFrameId,
          this.receiverProgress.generationValue());
        recoveryBound = recoveryTransaction;
        if (recoveryTransaction) {
          try { sc.coreReceiverProgressWatchFrame(progressFrameId); }
          catch (e) {
            this.recoveryAnchor.unbind(progressFrameId);
            recoveryBound = false;
          }
        }
      }
      const nativeResult: number = sc.pushVideo(au, isKeyframe, progressFrameId);
      if (nativeResult !== 0 && recoveryBound) {
        this.recoveryAnchor.unbind(progressFrameId);
        recoveryBound = false;
      }
      return nativeResult;
    });

    if (!outcome.accepted) {
      this.hooks.log('drop video via=' + via + ' reason=' + outcome.anchorReason
        + ' native=' + outcome.nativeResult + ' bytes=' + payload.length);
      if (outcome.requestAnchor) {
        this.enterRecovery(this.reasonForAnchor(outcome.anchorReason), false);
        this.requestReliableAnchor(outcome.anchorReason);
      }
      return;
    }
    if (outcome.epochCommitted) {
      this.hooks.log('stream epoch anchored hi=' + epochHi + ' lo=' + epochLo);
    }
    if (outcome.notifyKeyframe) {
      const stats: DecoderStats = sc.decoderStats();
      this.runDecoderFatalActions(this.decoderFatalLifecycle.apply({
        kind: DecoderFatalEventKind.AnchorAccepted,
        generation: stats.decoderGeneration,
        replacementGeneration: 0,
        errorCode: 0,
      }));
      if (!recoveryTransaction) {
        this.hooks.notifyAuxiliaryAnchor();
      }
      if (!recoveryTransaction && metadataKind === VideoMetadataKind.ValidV2) {
        this.hooks.acknowledgeAnchor(epochHi, epochLo, sourceFrameId);
      }
    }
    if (outcome.countUdp) {
      this.hooks.recordAuxiliaryFrame();
    }
    this.logFr120Identity(via, sourceFrameId);
  }

  beginSession(): boolean {
    if (this.receiverSessionActive) { return true; }
    if (!this.receiverProgress.beginSession()) { return false; }
    this.receiverSessionActive = true;
    this.publishProgressSnapshot();
    return true;
  }

  releaseActiveSession(): void {
    this.recoveryAnchor.reset();
    this.resetStreamEpoch();
    sc.resetVideoSession();
    this.decoderConfig = null;
    this.receiverSessionActive = false;
    this.streamingPublished = false;
    this.receiverProgress.endSession();
    this.resetFatalLifecycle();
  }

  stop(): void {
    this.stopProgressTimer();
    this.resetStreamEpoch();
    this.decoderConfig = null;
    this.streamingPublished = false;
    this.resetFatalLifecycle();
    sc.setDecoderEventCallback(null);
    sc.setReceiverProgressStageCallback(null);
    this.receiverProgress.close();
  }

  private resetStreamEpoch(): void {
    this.videoSubmissionPolicy.reset();
    this.recoveryAnchor.reset();
    this.streamingPublished = false;
    // A new generation must not inherit the old coalescing window: its first rejected anchor may be
    // the only frame on an idle desktop and must request recovery.
    this.lastDecoderKeyframeReqMs = 0;
  }

  private resetFatalLifecycle(): void {
    this.decoderFatalLifecycle.apply({
      kind: DecoderFatalEventKind.Reset,
      generation: 0,
      replacementGeneration: 0,
      errorCode: 0,
    });
  }

  private requestReliableAnchor(reason: string): void {
    const now: number = Date.now();
    if (now - this.lastDecoderKeyframeReqMs < 100) { return; }
    this.lastDecoderKeyframeReqMs = now;
    this.hooks.log('decoder needs IDR (' + reason + ') → request_keyframe');
    this.hooks.requestReliableAnchor(reason);
  }

  prepareRecoveryAnchor(identity: RecoveryAnchorIdentity): void {
    if (this.recoveryAnchor.prepare(identity)) {
      this.enterRecovery(PresentationReason.DecoderInputFailure, true);
      this.hooks.log('recovery anchor armed recovery=' + identity.recoveryIdHi + ':'
        + identity.recoveryIdLo + ' source=' + identity.sourceFrameId);
    } else {
      this.hooks.log('ignore stale recovery anchor source=' + identity.sourceFrameId);
    }
  }

  private handleRecoveryStage(event: ReceiverProgressStageEvent): void {
    const stage: RecoveryAnchorStage | null = event.stage === 2
      ? RecoveryAnchorStage.DecoderSubmitted
      : event.stage === 3 ? RecoveryAnchorStage.DecoderOutput : null;
    if (stage === null) { return; }
    const effects: RecoveryAnchorEffect[] = this.recoveryAnchor.stage(
      stage, event.sourceFrameId, event.sessionGeneration);
    for (const effect of effects) {
      if (effect.kind === RecoveryAnchorEffectKind.Accepted) {
        this.hooks.acknowledgeRecovery(effect.identity);
      } else if (effect.kind === RecoveryAnchorEffectKind.Output) {
        this.hooks.outputRecovery(effect.identity);
        this.hooks.notifyAuxiliaryAnchor();
        this.publishProgressSnapshot();
      }
    }
  }

  private applyDecoderConfig(config: DecoderConfigSnapshot): number {
    sc.setCodec(config.codec);
    sc.setHdr(config.hdr);
    sc.setLowLatency(config.lowLatency);
    return sc.setVideoSize(config.width, config.height, config.refreshRate);
  }

  /** Execute reducer effects synchronously on the ArkTS/NAPI control thread, never a codec callback. */
  private runDecoderFatalActions(actions: DecoderFatalAction[]): void {
    for (const action of actions) {
      if (action.kind === DecoderFatalActionKind.RebuildCodec) {
        this.hooks.log('decoder fatal generation=' + action.generation
          + ' error=' + action.errorCode + ' → rebuild');
        this.resetStreamEpoch();
        const reset: boolean = sc.resetVideoSession(action.generation);
        let replacementGeneration: number = 0;
        const progressReset: boolean = reset && this.receiverProgress.resetAfterFatal();
        if (progressReset && this.decoderConfig !== null) {
          replacementGeneration = this.applyDecoderConfig(this.decoderConfig);
          this.receiverProgress.awaitingAnchor();
        }
        if (!reset) {
          this.hooks.log('ignore stale decoder fatal generation=' + action.generation);
        } else if (!progressReset || replacementGeneration <= 0) {
          this.hooks.log('decoder rebuild failed generation=' + action.generation);
          this.receiverProgress.fatal(ReceiverFatalReason.Decoder);
          this.publishProgressSnapshot();
        }
        const completed: DecoderFatalEvent = {
          kind: DecoderFatalEventKind.RebuildFinished,
          generation: action.generation,
          replacementGeneration: replacementGeneration,
          errorCode: action.errorCode,
        };
        this.runDecoderFatalActions(this.decoderFatalLifecycle.apply(completed));
      } else if (action.kind === DecoderFatalActionKind.RequestReliableAnchor) {
        this.requestReliableAnchor('decoder_fatal');
      }
    }
  }

  private logFr120Identity(via: string, sourceFrameId: number): void {
    const now: number = Date.now();
    if (now - this.lastFr120LogMs < 5000) { return; }
    this.lastFr120LogMs = now;
    const stats: DecoderStats = sc.decoderStats();
    this.hooks.log('fr120 via=' + via + ' meta=' + sourceFrameId
      + ' sub=' + stats.lastSubmittedFrameId + ' out=' + stats.lastOutputFrameId
      + ' awaitingKf=' + stats.awaitingKeyframe);
  }

  private reasonForDecoderEvent(reason: number): PresentationReason {
    if (reason === 1) { return PresentationReason.DecoderBacklog; }
    if (reason === 2) { return PresentationReason.DecoderInputFailure; }
    return PresentationReason.DecoderFatal;
  }

  private reasonForAnchor(reason: string): PresentationReason {
    if (reason === 'decoder_backlog') { return PresentationReason.DecoderBacklog; }
    if (reason === 'decoder_input_failure' || reason === 'decoder_not_ready') {
      return PresentationReason.DecoderInputFailure;
    }
    return PresentationReason.DecoderInputFailure;
  }

  private enterRecovery(_reason: PresentationReason, _force: boolean): void {
    if (!this.receiverSessionActive) { return; }
    this.streamingPublished = false;
    this.receiverProgress.recoveryStarted();
    this.publishProgressSnapshot();
  }

  private publishProgressSnapshot(): void {
    const snapshot: ReceiverProgressSnapshot | null = this.receiverProgress.snapshot();
    if (snapshot === null) { return; }
    this.hooks.publishProgressState(snapshot);
    if (snapshot.phase === ReceiverProgressPhase.Active && !this.streamingPublished) {
      this.streamingPublished = true;
      this.hooks.publishStreaming();
    }
  }

  private startProgressTimer(): void {
    if (this.receiverProgressTimer >= 0) { return; }
    this.receiverProgressTicks = 0;
    this.receiverProgressTimer = setInterval((): void => {
      const snapshot: ReceiverProgressSnapshot | null = this.receiverProgress.snapshot();
      if (snapshot === null) { return; }
      this.hooks.publishProgressState(snapshot);
      if (snapshot.phase === ReceiverProgressPhase.Active && !this.streamingPublished) {
        this.streamingPublished = true;
        this.hooks.publishStreaming();
      }
      this.receiverProgressTicks += 1;
      if (this.receiverProgressTicks >= 10) {
        this.receiverProgressTicks = 0;
        const stats: DecoderStats = sc.decoderStats();
        const report: Uint8Array | null = this.receiverProgress.wire(
          snapshot, stats.decoderGeneration, stats.awaitingKeyframe);
        if (report !== null) { this.hooks.publishProgress(report); }
      }
    }, 100);
  }

  private stopProgressTimer(): void {
    if (this.receiverProgressTimer >= 0) {
      clearInterval(this.receiverProgressTimer);
      this.receiverProgressTimer = -1;
    }
    this.receiverSessionActive = false;
    this.receiverProgress.endSession();
  }
}
