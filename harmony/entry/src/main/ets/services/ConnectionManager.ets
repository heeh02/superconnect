import { ConnectionEngine } from './connection/ConnectionEngine';
import { InputSender } from '../input/Sender';
import { ConnectionStatus } from '../models/ConnectionStatus';
import { StreamInfo } from '../models/StreamInfo';
import pointer from '@ohos.multimodalInput.pointer';
import type { ReceiverPresentationFact, ReceiverPresentationSnapshot } from '../presentation/ReceiverPresentationTypes';
import {
  PresentationFactKind,
  PresentationReason,
  presentationFact,
} from '../presentation/ReceiverPresentationTypes';
import { CoreReceiverPresentationRuntime } from '../presentation/CoreReceiverPresentationRuntime';
import type { ReceiverProgressSnapshot } from './connection/ReceiverProgress';
import { ReceiverBottleneckStage, ReceiverProgressPhase } from './connection/ReceiverProgress';

// ConnectionManager drives the composed receiver engine, owns the local-cursor lifecycle, and
// forwards typed status/stream facts to the page. It contains no source capture or transport
// policy; a future source product must compose its own real platform driver.
export class ConnectionManager {
  private engine: ConnectionEngine;
  private senderImpl: InputSender;
  private presentation: CoreReceiverPresentationRuntime = new CoreReceiverPresentationRuntime();

  // View-state hooks the page binds (kept minimal — only what the UI shows).
  onLog?: (msg: string) => void;
  onStatus?: (s: ConnectionStatus) => void;
  onStreamInfo?: (info: StreamInfo) => void;
  onLowLatency?: (on: boolean) => void;   // low-latency mode → UI local-ink overlay
  onPresentation?: (snapshot: ReceiverPresentationSnapshot) => void;
  onReceiverProgress?: (snapshot: ReceiverProgressSnapshot) => void;

  constructor(engine: ConnectionEngine) {
    this.engine = engine;
    this.senderImpl = engine.inputSender();
    engine.onLog = (msg: string): void => { this.onLog?.(msg); };
    engine.onStatus = (s: ConnectionStatus): void => {
      if (s === ConnectionStatus.Failed || s === ConnectionStatus.Idle || s === ConnectionStatus.Listening) {
        this.senderImpl.flushAndReset();
      }
      this.onStatus?.(s);
    };
    engine.onStreamInfo = (info: StreamInfo): void => { this.onStreamInfo?.(info); };
    engine.onLowLatency = (on: boolean): void => { this.onLowLatency?.(on); };
    engine.onPresentation = (fact: ReceiverPresentationFact): void => {
      const changed: boolean = this.presentation.apply(fact).changed;
      if (changed) { this.onPresentation?.(this.presentation.snapshot()); }
    };
    engine.onReceiverProgress = (snapshot: ReceiverProgressSnapshot): void => {
      // Observability is projected independently to the UI; it never feeds back into the engine.
      this.onReceiverProgress?.(snapshot);
      const generation: number = this.presentation.snapshot().generation;
      if (generation <= 0) { return; }
      let fact: ReceiverPresentationFact;
      if (snapshot.phase === ReceiverProgressPhase.Active) {
        fact = presentationFact(PresentationFactKind.MediaAnchorDecoded, generation);
      } else if (snapshot.phase === ReceiverProgressPhase.AwaitingAnchor) {
        fact = presentationFact(PresentationFactKind.MediaAwaitingAnchor, generation,
          PresentationReason.DecoderInputFailure);
      } else if (snapshot.phase === ReceiverProgressPhase.Recovering) {
        fact = presentationFact(PresentationFactKind.MediaRecoveryStarted, generation,
          this.progressReason(snapshot.bottleneckStage));
      } else if (snapshot.phase === ReceiverProgressPhase.Fatal) {
        fact = presentationFact(PresentationFactKind.MediaFailed, generation,
          PresentationReason.DecoderFatal);
      } else {
        return;
      }
      this.applyPresentation(fact);
    };
  }

  sender(): InputSender { return this.senderImpl; }
  currentPresentation(): ReceiverPresentationSnapshot { return this.presentation.snapshot(); }
  canReturnInput(): boolean { return this.engine.canReturnInput(); }

  start(): void {
    // Windowed/idle starts local; the Rust input owner arms only on explicit fullscreen capture.
    try { pointer.setPointerVisibleSync(true); } catch (e) { this.onLog?.('showCursor ' + JSON.stringify(e)); }
    this.engine.start();
    this.onPresentation?.(this.presentation.snapshot());
  }

  async stop(): Promise<void> {
    this.setCaptureEnabled(false, 'application_exit');
    // setPointerVisibleSync is SYSTEM-WIDE — restore on exit or the cursor stays hidden.
    try { pointer.setPointerVisibleSync(true); } catch (e) { /* best-effort restore */ }
    try { await this.engine.stop(); }
    finally { this.presentation.dispose(); }
  }

  // Paused (captureEnabled=false) → reveal the tablet's own cursor so the user can operate
  // HarmonyOS; capturing → hide it again.
  setCaptureEnabled(enabled: boolean, reason: string = 'local_toggle'): void {
    const capture: boolean = this.engine.setInputCaptureEnabled(enabled, reason);
    if (!capture) { this.senderImpl.flushAndReset(); }
    try { pointer.setPointerVisibleSync(!capture); } catch (e) { /* best-effort */ }
  }

  private applyPresentation(fact: ReceiverPresentationFact): void {
    if (this.presentation.apply(fact).changed) {
      this.onPresentation?.(this.presentation.snapshot());
    }
  }

  private progressReason(stage: ReceiverBottleneckStage): PresentationReason {
    if (stage === ReceiverBottleneckStage.AwaitingAnchor) {
      return PresentationReason.DecoderInputFailure;
    }
    return PresentationReason.DecoderBacklog;
  }
}
