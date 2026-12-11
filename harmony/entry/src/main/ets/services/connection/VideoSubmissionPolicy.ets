/**
 * Result codes returned by the native decoder's pushVideo call.
 *
 * Accepted means that the access unit entered the decoder's ordered pending queue (or was handed
 * to the codec synchronously). It is an ordering barrier for later P-frames, not a promise that the
 * codec has produced a frame. A later codec failure still travels through the decoder need-IDR event.
 */
export enum NativeVideoPushResult {
  Accepted = 0,
  DroppedAwaitingKeyframe = 1,
  DecoderNotReady = 2,
  InputFailure = 3,
  Backlog = 4,
}

export enum VideoSubmissionPath {
  Tcp,
  Udp,
}

export enum VideoMetadataKind {
  Legacy,
  ValidV1,
  ValidV2,
  Malformed,
}

export interface VideoSubmissionInput {
  path: VideoSubmissionPath;
  isKeyframe: boolean;
  metadataKind: VideoMetadataKind;
  epochHi: number;
  epochLo: number;
}

export interface VideoSubmissionOutcome {
  nativeResult: number;
  accepted: boolean;
  requestAnchor: boolean;
  anchorReason: string;
  notifyKeyframe: boolean;
  streaming: boolean;
  countUdp: boolean;
  epochCommitted: boolean;
}

/**
 * Pure receiver-side anchor admission policy.
 *
 * A v2 stream epoch is only committed after the reliable TCP keyframe has been accepted by the
 * native ordered queue. Malformed metadata and an unanchored/stale UDP epoch never enter native.
 */
export class VideoSubmissionPolicy {
  private streamEpochHi: number = -1;
  private streamEpochLo: number = -1;

  reset(): void {
    this.streamEpochHi = -1;
    this.streamEpochLo = -1;
  }

  activeEpochHi(): number {
    return this.streamEpochHi;
  }

  activeEpochLo(): number {
    return this.streamEpochLo;
  }

  submit(input: VideoSubmissionInput, push: () => number): VideoSubmissionOutcome {
    if (input.metadataKind === VideoMetadataKind.Malformed) {
      return this.rejectedWithoutPush('malformed_meta');
    }

    let commitEpoch: boolean = false;
    if (input.metadataKind === VideoMetadataKind.ValidV2) {
      const unknown: boolean = this.streamEpochHi < 0;
      const changed: boolean = !unknown &&
        (this.streamEpochHi !== input.epochHi || this.streamEpochLo !== input.epochLo);
      if (unknown || changed) {
        // Datagram P-frames can neither establish nor replace the reliable stream generation.
        if (input.path !== VideoSubmissionPath.Tcp || !input.isKeyframe) {
          return this.rejectedWithoutPush('stale_epoch');
        }
        commitEpoch = true;
      }
    }

    const nativeResult: number = push();
    if (nativeResult !== NativeVideoPushResult.Accepted) {
      return this.rejectedAfterPush(nativeResult);
    }

    if (commitEpoch) {
      this.streamEpochHi = input.epochHi;
      this.streamEpochLo = input.epochLo;
    }
    return {
      nativeResult: nativeResult,
      accepted: true,
      requestAnchor: false,
      anchorReason: '',
      notifyKeyframe: input.path === VideoSubmissionPath.Tcp && input.isKeyframe,
      streaming: true,
      countUdp: input.path === VideoSubmissionPath.Udp,
      epochCommitted: commitEpoch,
    };
  }

  private rejectedWithoutPush(reason: string): VideoSubmissionOutcome {
    return {
      nativeResult: -1,
      accepted: false,
      requestAnchor: true,
      anchorReason: reason,
      notifyKeyframe: false,
      streaming: false,
      countUdp: false,
      epochCommitted: false,
    };
  }

  private rejectedAfterPush(nativeResult: number): VideoSubmissionOutcome {
    let reason: string = 'decoder_unknown_result';
    if (nativeResult === NativeVideoPushResult.DroppedAwaitingKeyframe) {
      reason = 'decoder_awaiting_keyframe';
    } else if (nativeResult === NativeVideoPushResult.DecoderNotReady) {
      reason = 'decoder_not_ready';
    } else if (nativeResult === NativeVideoPushResult.InputFailure) {
      reason = 'decoder_input_failure';
    } else if (nativeResult === NativeVideoPushResult.Backlog) {
      reason = 'decoder_backlog';
    }
    return {
      nativeResult: nativeResult,
      accepted: false,
      requestAnchor: true,
      anchorReason: reason,
      notifyKeyframe: false,
      streaming: false,
      countUdp: false,
      epochCommitted: false,
    };
  }
}
