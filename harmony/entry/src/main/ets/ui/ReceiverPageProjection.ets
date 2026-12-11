import { DisplayMode } from '../models/DisplayMode';
import type {
  ReceiverPresentationCopy,
  ReceiverPresentationSnapshot,
} from '../presentation/ReceiverPresentationTypes';
import { PresentationReason, ReceiverPhase } from '../presentation/ReceiverPresentationTypes';
import { receiverPresentationCopy } from '../presentation/ReceiverPresentationCopy';
import type { ReceiverLayoutSnapshot } from '../presentation/ReceiverLayout';
import { receiverLayout } from '../presentation/ReceiverLayout';
import type { ReceiverProgressSnapshot } from '../services/connection/ReceiverProgress';
import type { ReceiverSessionInspectorCopy } from '../presentation/ReceiverSessionInspector';
import { receiverSessionInspector } from '../presentation/ReceiverSessionInspector';

export function receiverStreaming(snapshot: ReceiverPresentationSnapshot): boolean {
  return snapshot.showsVideo;
}

export function receiverWindowed(snapshot: ReceiverPresentationSnapshot, mode: DisplayMode): boolean {
  return snapshot.showsVideo && mode === DisplayMode.Windowed;
}

export function receiverFullscreen(snapshot: ReceiverPresentationSnapshot, mode: DisplayMode): boolean {
  return snapshot.showsVideo && mode === DisplayMode.Fullscreen;
}

export function receiverCopy(snapshot: ReceiverPresentationSnapshot): ReceiverPresentationCopy {
  return receiverPresentationCopy(snapshot);
}

export function receiverInspector(snapshot: ReceiverPresentationSnapshot,
                                  progress: ReceiverProgressSnapshot | null): ReceiverSessionInspectorCopy {
  return receiverSessionInspector(snapshot, progress);
}

export function receiverPageLayout(width: number, height: number,
                                   videoAspect: number): ReceiverLayoutSnapshot {
  return receiverLayout(width, height, videoAspect);
}

export function receiverShowVideoBanner(snapshot: ReceiverPresentationSnapshot): boolean {
  return snapshot.showsVideo &&
    (snapshot.phase === ReceiverPhase.Recovering || snapshot.phase === ReceiverPhase.Degraded ||
     snapshot.noticeReason !== PresentationReason.None);
}

export function receiverBannerLabel(snapshot: ReceiverPresentationSnapshot,
                                    copy: ReceiverPresentationCopy): string {
  return snapshot.noticeReason !== PresentationReason.None ? copy.notice : copy.headline;
}

export function receiverBannerDetail(snapshot: ReceiverPresentationSnapshot,
                                     copy: ReceiverPresentationCopy): string {
  return snapshot.noticeReason !== PresentationReason.None ? '' : copy.detail;
}

export function receiverBannerAction(snapshot: ReceiverPresentationSnapshot,
                                     copy: ReceiverPresentationCopy): string {
  return snapshot.noticeReason !== PresentationReason.None ? copy.noticeAction : copy.autoAction;
}

export function receiverAspect(width: number, height: number): number {
  return width > 0 && height > 0 ? width / height : 1.6;
}

export function receiverWindowedWidth(width: number, height: number, videoAspect: number): number {
  return receiverPageLayout(width, height, videoAspect).previewWidth;
}

export function receiverWindowedHeight(width: number, height: number, videoAspect: number): number {
  return receiverPageLayout(width, height, videoAspect).previewHeight;
}
