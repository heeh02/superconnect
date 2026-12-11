import { Theme } from './Theme';
import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';
import { KeyCode } from '@kit.InputKit';
/**
 * RestoreHandle — the tiny "⋯" affordance shown when the floating ball is hidden; tapping it brings
 * the ball back. Pure presentation: reads only the surface dims and fires one callback. Extracted
 * from Index.ets so the page's build() stays a thin composition.
 */
@Component
export struct RestoreHandle {
  @Prop surfaceW: number = 0;
  @Prop surfaceH: number = 0;
  onRestore?: () => void;

  build() {
    Text('⋯')
      .fontSize(20).fontColor(Theme.primaryTextDark).textAlign(TextAlign.Center)
      .width(Theme.controlMinHeight).height(Theme.controlMinHeight).borderRadius(16).backgroundColor('#CC756C65')
      .constraintSize({ minWidth: Theme.touchTargetMin, minHeight: Theme.touchTargetMin })
      .position({ x: Math.max(0, this.surfaceW - 50), y: Math.max(0, this.surfaceH / 2 - 24) }).zIndex(11)
      .focusable(true).accessibilityText(experienceText(Copy.restoreControls))
      .accessibilityDescription('恢复投屏控制面板，可暂停输入或退出全屏')
      .onKeyEvent((event: KeyEvent): boolean => {
        if (event.type === KeyType.Down &&
          (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
          this.onRestore?.(); return true;
        }
        return false;
      })
      .onClick(() => { if (this.onRestore !== undefined) { this.onRestore(); } })
  }
}
