import { Theme } from './Theme';

// IdleView — the waiting/connection screen shown before the Mac connects. Status text +
// dot are computed by the page (from connection state) and passed in. Mirrors Mac
// Views/EmptyStateView.
@Component
export struct IdleView {
  @Prop phaseText: string = '';
  @Prop headline: string = '';
  @Prop detail: string = '';
  @Prop autoAction: string = '';
  @Prop controlHint: string = '';
  @Prop statusDot: string = '';   // status color
  @Prop port: number = 0;
  @Prop wirelessOn: boolean = false;
  @Prop wifiIp: string = '';
  @Prop cardWidth: number = 520;
  @Prop compact: boolean = false;
  onToggleWireless?: (v: boolean) => void;
  onOpenPanel?: () => void;

  build() {
    Scroll() {
      Column({ space: this.compact ? 12 : 16 }) {
        Row({ space: 10 }) {
          Text('✦').fontSize(this.compact ? 28 : 36).fontColor(Theme.accent)
          Column({ space: 2 }) {
            Text('Superconnect').fontSize(this.compact ? 24 : Theme.title)
              .fontWeight(FontWeight.Bold).fontColor(Theme.primaryText)
            Text('接收画面 · 返回触控与键盘输入').fontSize(Theme.caption)
              .fontColor(Theme.secondaryText)
          }.alignItems(HorizontalAlign.Start)
        }

        Column({ space: 10 }) {
          Text(this.headline).fontSize(this.compact ? 19 : Theme.heading)
            .fontWeight(FontWeight.Bold).fontColor(Theme.primaryText).width('100%')
          Text(this.detail).fontSize(Theme.small).fontColor(Theme.secondaryText)
            .width('100%').maxLines(3)
        Row({ space: 8 }) {
          Circle().width(9).height(9).fill(this.statusDot)
            Text(this.phaseText).fontSize(Theme.body).fontColor(Theme.primaryText)
        }
          .width('100%')
          if (this.autoAction !== '') {
            Text(this.autoAction).fontSize(Theme.caption).fontColor(Theme.accent).width('100%')
          }
          Text(this.controlHint).fontSize(Theme.caption).fontColor(Theme.tertiaryText).width('100%')
        }
        .width(this.cardWidth).padding(this.compact ? 16 : 22)
        .backgroundColor(Theme.surface).borderRadius(Theme.radiusLg)
        .border({ width: 1, color: Theme.outline })

        // Wireless (Wi‑Fi) mode — OFF by default (USB only). ON exposes the tablet on the LAN so
        // the Mac can connect over Wi‑Fi; the IP below is for manual connect when mDNS is blocked.
        Row({ space: 10 }) {
          Text('无线模式 (Wi‑Fi)').fontSize(15).fontColor(Theme.primaryText)
          Toggle({ type: ToggleType.Switch, isOn: this.wirelessOn })
            .selectedColor(Theme.accent)
            .onChange((v: boolean) => { this.onToggleWireless?.(v); })
        }
        .width(this.cardWidth).padding({ left: 16, right: 12, top: 8, bottom: 8 })
        .backgroundColor(Theme.surface).borderRadius(Theme.radius)
        .border({ width: 1, color: Theme.outline })

        if (this.wirelessOn) {
          if (this.wifiIp !== '') {
            Text('Wi‑Fi 地址  ' + this.wifiIp + ' : ' + this.port).fontSize(13).fontColor(Theme.accent)
          } else {
            Text('未连接 Wi‑Fi — 请先连接无线网络').fontSize(13).fontColor(Theme.tertiaryText)
          }
          Text('在 Mac 端自动发现，或手动输入上面的地址').fontSize(12)
            .fontColor(Theme.tertiaryText)
        } else {
          Text('监听端口 ' + this.port + ' · 仅 USB').fontSize(12).fontColor(Theme.tertiaryText)
          Text('用数据线连接，在 Mac 端打开 Superconnect 即可自动连接').fontSize(12)
            .fontColor(Theme.tertiaryText)
        }
        Button('连接与输入设置')
        .fontSize(15).fontColor(Theme.accent)
        .backgroundColor(Theme.surface)
          .border({ width: 1, color: Theme.outline })
        .borderRadius(Theme.radiusLg).height(44).width(220)
        .onClick(() => { this.onOpenPanel?.(); })
      }
      .width('100%').alignItems(HorizontalAlign.Center)
      .padding({ top: this.compact ? 18 : 44, bottom: 32 })
    }
    .width('100%').height('100%')
    .scrollBar(BarState.Off)
    .backgroundColor(Theme.canvas)
  }
}
