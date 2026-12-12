import { Theme } from './Theme';

// PausedBanner — shown while input capture is paused; tapping it resumes. Extracted from
// the Index page (mirrors a Mac Views/Components piece).
@Component
export struct PausedBanner {
  @Prop surfaceW: number = 0;
  onResume?: () => void;

  build() {
    Row({ space: 8 }) {
      Text('⏸').fontSize(15)
      Text('仅查看 · 点此开启控制').fontSize(14).fontColor(Color.White)
    }
    .padding({ left: 16, right: 16, top: 9, bottom: 9 })
    .backgroundColor(Theme.accent).borderRadius(20)
    .shadow({ radius: 10, color: '#40000000', offsetX: 0, offsetY: 2 })
    .position({ x: this.surfaceW / 2 - 92, y: 16 })
    .zIndex(15)
    .accessibilityText('开启本次投屏的输入控制')
    .onClick(() => { this.onResume?.(); })
  }
}
