import { Theme } from './Theme';

// StatusBanner — a thin, top-anchored transitional banner shown during non-steady link states
// (connecting / reconnecting) so the jump between idle and streaming isn't silent. Purely presentational:
// the page passes the current ConnectionStatus + the peer name it already holds (pairingName). Mirrors the
// Mac transitional caption + the Android Material banner. View-layer only — reads no service.
@Component
export struct StatusBanner {
  @Prop visible: boolean = false;
  @Prop dotColor: string = Theme.neutral;
  @Prop label: string = '';
  @Prop detail: string = '';
  @Prop action: string = '';

  build() {
    if (this.visible) {
      Row({ space: 10 }) {
        Circle().width(8).height(8).fill(this.dotColor)
        Column({ space: 2 }) {
          Text(this.label).fontSize(Theme.small).fontColor(Theme.primaryText).maxLines(1)
          if (this.detail !== '') {
            Text(this.detail).fontSize(Theme.caption).fontColor(Theme.secondaryText).maxLines(1)
          }
          if (this.action !== '') {
            Text(this.action).fontSize(Theme.caption).fontColor(Theme.accent).maxLines(1)
          }
        }.alignItems(HorizontalAlign.Start)
      }
      .padding({ left: 14, right: 16, top: 8, bottom: 8 })
      .backgroundColor(Theme.surface).border({ width: 1, color: Theme.outline })
      .borderRadius(Theme.radiusLg)
      .shadow({ radius: 12, color: '#24000000', offsetX: 0, offsetY: 3 })
      .accessibilityText(this.label + '。' + this.detail + '。' + this.action)
    }
  }
}
