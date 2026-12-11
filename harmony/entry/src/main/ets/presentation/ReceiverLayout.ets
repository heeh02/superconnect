import { ReceiverDisplayModeContract } from '../ui/ReceiverDisplayModeContract.generated';

export interface ReceiverLayoutSnapshot {
  compact: boolean;
  landscape: boolean;
  outerPadding: number;
  cardWidth: number;
  previewWidth: number;
  previewHeight: number;
  panelWidth: number;
  panelHeight: number;
}

/** Pure responsive geometry for portrait, landscape and split-screen page sizes. */
export function receiverLayout(width: number, height: number,
                               videoAspect: number): ReceiverLayoutSnapshot {
  const safeWidth: number = finitePositive(width) ? width : 360;
  const safeHeight: number = finitePositive(height) ? height : 640;
  const aspect: number = finitePositive(videoAspect)
    ? videoAspect : ReceiverDisplayModeContract.defaultPreviewAspect;
  const compact: boolean = safeWidth < 700 || safeHeight < 520;
  const outerPadding: number = compact ? 16 : 28;
  const maxPreviewWidth: number = Math.max(1, Math.min(
    safeWidth - outerPadding * 2,
    safeWidth * ReceiverDisplayModeContract.previewMaxWidthFraction,
  ));
  const maxPreviewHeight: number = Math.max(1, Math.min(
    safeHeight - outerPadding * 2 - (compact ? 56 : 88),
    safeHeight * ReceiverDisplayModeContract.previewMaxHeightFraction,
  ));
  let previewWidth: number = maxPreviewWidth;
  let previewHeight: number = previewWidth / aspect;
  if (previewHeight > maxPreviewHeight) {
    previewHeight = maxPreviewHeight;
    previewWidth = previewHeight * aspect;
  }
  const availableWidth: number = Math.max(1, safeWidth - outerPadding * 2);
  const availableHeight: number = Math.max(1, safeHeight - outerPadding * 2);
  const cardWidth: number = Math.max(1, Math.min(availableWidth, compact ? 520 : 680));
  const panelWidth: number = Math.max(1, Math.min(availableWidth, 560));
  const panelHeight: number = Math.max(1, Math.min(availableHeight, compact ? 480 : 680));
  return {
    compact: compact,
    landscape: safeWidth >= safeHeight,
    outerPadding: outerPadding,
    cardWidth: cardWidth,
    previewWidth: Math.max(1, previewWidth),
    previewHeight: Math.max(1, previewHeight),
    panelWidth: panelWidth,
    panelHeight: panelHeight,
  };
}

function finitePositive(value: number): boolean {
  return Number.isFinite(value) && value > 0;
}
