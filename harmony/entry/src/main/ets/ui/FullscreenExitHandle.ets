import { ReceiverDisplayModeContract } from './ReceiverDisplayModeContract.generated';
import { Theme } from './Theme';
import { KeyCode } from '@kit.InputKit';
import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';

/** Edge-only fullscreen escape. Display mode changes never tear down the receiver session. */
@Component
export struct FullscreenExitHandle {
  @Prop surfaceH: number = 0;
  onExit?: () => void;
  @State private revealed: boolean = false;
  private hideTimer: number = -1;
  private revealedAtMs: number = 0;
  private touchGesture: boolean = false;
  private touchWasRevealed: boolean = false;

  private reveal(): void {
    if (this.hideTimer >= 0) { clearTimeout(this.hideTimer); this.hideTimer = -1; }
    this.revealed = true;
    this.revealedAtMs = Date.now();
  }

  private hideLater(): void {
    if (this.hideTimer >= 0) { clearTimeout(this.hideTimer); }
    this.hideTimer = setTimeout((): void => {
      this.hideTimer = -1;
      this.revealed = false;
    }, 1400);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Text('‹')
        .fontSize(24).fontWeight(FontWeight.Bold).fontColor(Color.White)
        .textAlign(TextAlign.Center)
        .width(ReceiverDisplayModeContract.edgeExitReveal).height(56)
        .opacity(this.revealed ? 0.92 : 0)
    }
    // The transparent edge strip remains targetable while the affordance is hidden, so an intentional
    // pointer/touch approach can reveal it without placing a persistent toolbar over the video.
    .width(ReceiverDisplayModeContract.edgeExitReveal).height(56)
    .borderRadius({ topRight: Theme.radius, bottomRight: Theme.radius })
    .backgroundColor(this.revealed ? '#6B202028' : '#00000000')
    .position({ x: 0, y: Math.max(12, this.surfaceH / 2 - 28) })
    .zIndex(12)
    .hitTestBehavior(HitTestMode.Block)
    .focusable(true)
    .accessibilityText(experienceText(Copy.exitFullscreen))
    .accessibilityDescription('靠近左侧边缘显示退出控件，再次点击退出全屏')
    .onHover((inside: boolean): void => { if (inside) { this.reveal(); } else { this.hideLater(); } })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.touchGesture = true;
        this.touchWasRevealed = this.revealed;
        this.reveal();
      } else if (event.type === TouchType.Move) {
        this.reveal();
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.hideLater();
      }
    })
    .onKeyEvent((event: KeyEvent): boolean => {
      if (event.type !== KeyType.Down ||
          (event.keyCode !== KeyCode.KEYCODE_ENTER && event.keyCode !== KeyCode.KEYCODE_SPACE)) {
        return false;
      }
      if (this.revealed && Date.now() - this.revealedAtMs >= 150) {
        this.revealed = false;
        this.onExit?.();
      } else {
        this.reveal();
      }
      return true;
    })
    .onClick((): void => {
      // A first edge touch only reveals the hidden affordance; a later deliberate touch exits.
      if (this.touchGesture) {
        this.touchGesture = false;
        if (this.touchWasRevealed) {
          this.revealed = false;
          this.onExit?.();
        }
        return;
      }
      // A pointer click after an intentional hover/approach exits.
      if (this.revealed && Date.now() - this.revealedAtMs >= 150) {
        this.revealed = false;
        this.onExit?.();
      } else {
        this.reveal();
      }
    })
  }
}
