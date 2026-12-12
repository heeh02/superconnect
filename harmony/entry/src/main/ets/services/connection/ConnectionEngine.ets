import { ConnectionStatus } from '../../models/ConnectionStatus';
import { StreamInfo } from '../../models/StreamInfo';
import type { ReceiverPresentationFact } from '../../presentation/ReceiverPresentationTypes';
import type { ReceiverProgressSnapshot } from './ReceiverProgress';
import type { InputSender } from '../../input/Sender';

// Platform engine seam consumed by ConnectionManager. The shipping Harmony composition has one
// real implementation: ReceiverConnection. A future source implementation must supply actual
// capture, encode, and client-transport drivers before it can enter the product graph.
export interface ConnectionEngine {
  start(): void;
  stop(): Promise<void>;
  /** Receiver-owned semantic input sender; no raw video byte sink crosses this interface. */
  inputSender(): InputSender;
  canReturnInput(): boolean;
  /** UI produces only local intent; the role's Rust owner decides the resulting ownership state. */
  setInputCaptureEnabled(enabled: boolean, reason: string): boolean;
  onStatus?: (s: ConnectionStatus) => void;
  onStreamInfo?: (info: StreamInfo) => void;
  onLog?: (msg: string) => void;
  /** low-latency mode (video_config.lowLatency) → drives the UI local-ink overlay (更跟手). */
  onLowLatency?: (on: boolean) => void;
  /** Presentation-only observation of typed driver facts; never consumed by a driver. */
  onPresentation?: (fact: ReceiverPresentationFact) => void;
  /** Pull snapshot from the portable progress reducer; the UI never drives media from it. */
  onReceiverProgress?: (snapshot: ReceiverProgressSnapshot) => void;
}
