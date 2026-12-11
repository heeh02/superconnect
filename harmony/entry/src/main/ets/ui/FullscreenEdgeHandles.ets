import { RestoreHandle } from './RestoreHandle';
import { FullscreenExitHandle } from './FullscreenExitHandle';

/** Fullscreen-only edge affordances; no connection, decoder or input decision enters this view. */
@Component
export struct FullscreenEdgeHandles {
  @Prop surfaceW: number = 0;
  @Prop surfaceH: number = 0;
  @Link ballHidden: boolean;
  onRestoreBall?: () => void;
  onExitFullscreen?: () => void;

  build() {
    Stack() {
      if (this.surfaceW > 0 && this.ballHidden) {
        RestoreHandle({
          surfaceW: this.surfaceW,
          surfaceH: this.surfaceH,
          onRestore: () => { this.onRestoreBall?.(); },
        })
      }
      if (this.surfaceH > 0) {
        FullscreenExitHandle({
          surfaceH: this.surfaceH,
          onExit: () => { this.onExitFullscreen?.(); },
        })
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.Transparent)
  }
}
