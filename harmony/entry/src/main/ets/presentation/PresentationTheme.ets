import { Theme } from '../ui/Theme';
import { PresentationTone } from './ReceiverPresentationTypes';

/** Maps semantic presentation tone to generated cross-platform tokens only. */
export function presentationToneColor(tone: PresentationTone): string {
  switch (tone) {
    case PresentationTone.Success: return Theme.ok;
    case PresentationTone.Waiting: return Theme.waiting;
    case PresentationTone.Busy: return Theme.busy;
    case PresentationTone.Failure: return Theme.accent;
    default: return Theme.neutral;
  }
}
