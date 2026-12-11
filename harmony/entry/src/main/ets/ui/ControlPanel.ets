import { Theme } from './Theme';
import { TrustedPeer } from '../services/wireless/PairingStore';
import { CommercialAccountSettings } from '../commercial/CommercialAccountSettings';

// ControlPanel — the settings / cheat-sheet / quick-toggles overlay. Status + stream info
// are passed in; the toggles bind two-way (@Link) except "pause input" which has a side
// effect (cursor) so it calls back. Mirrors Mac Views/AdvancedPanel + the toggle rows.
@Component
export struct ControlPanel {
  @Prop statusText: string = '';
  @Prop phaseText: string = '';
  @Prop controlHint: string = '';
  @Prop inspectorPhase: string = '';
  @Prop inspectorAction: string = '';
  @Prop inspectorEvidence: string = '';
  @Prop inspectorBottleneck: string = '';
  @Prop receiverComplete: string = '—';
  @Prop decoderSubmitted: string = '—';
  @Prop decoderOutput: string = '—';
  @Prop renderCalled: string = '—';
  @Prop presented: string = '未提供 · 待系统证据';
  @Prop port: number = 0;
  @Prop vWidth: number = 0;
  @Prop vHeight: number = 0;
  @Prop vCodec: string = '';
  @Prop wirelessOn: boolean = false;
  @Prop wifiIp: string = '';
  onToggleWireless?: (v: boolean) => void;
  @Prop pairedPeers: TrustedPeer[] = [];
  onForgetPeer?: (peerId: string) => void;
  @Link isDrawingMode: boolean;
  @Link ballHidden: boolean;
  @Prop inputDisabled: boolean = false;
  @Prop showExitFullscreen: boolean = false;
  @Prop accountDeletionAvailable: boolean = false;
  @Prop accountDeletionInFlight: boolean = false;
  onToggleInput?: (v: boolean) => void;
  onExitFullscreen?: () => void;
  onDeleteAccount?: () => void;
  onClose?: () => void;
  @Prop panelWidth: number = 520;
  @Prop panelHeight: number = 600;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // dim backdrop, tap to close
      Column()
        .width('100%').height('100%').backgroundColor(Theme.scrim)
        .onClick(() => { this.onClose?.(); })
      // card
      Column() {
        Row() {
          Text('协同投屏控制').fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(Theme.primaryText)
          Blank()
          Text('✕').fontSize(18).fontColor(Theme.secondaryText)
            .width(32).height(32).textAlign(TextAlign.Center)
            .onClick(() => { this.onClose?.(); })
        }.width('100%').margin({ bottom: 6 })

        Scroll() {
          Column({ space: 18 }) {
            // Quick-Settings first: the controls the user reaches for most while streaming sit at the
            // top so they're a single tap away; reference info + cheat-sheets follow below.
            this.Section('快捷开关')
            this.ToggleRow('绘画模式（手写笔）', this.isDrawingMode, (v: boolean) => { this.isDrawingMode = v; })
            this.ToggleRow('暂停输入（操作平板）', this.inputDisabled, (v: boolean) => { this.onToggleInput?.(v); })
            this.ToggleRow('隐藏悬浮球', this.ballHidden, (v: boolean) => { this.ballHidden = v; })

            this.Section('显示模式')
            if (this.showExitFullscreen) {
              Row() {
                Text('退出全屏 · 回到小窗').fontSize(15).fontColor(Theme.accent)
                Blank()
                Text('›').fontSize(18).fontColor(Theme.secondaryText)
              }.width('100%').padding({ top: 8, bottom: 8 })
              .onClick(() => { this.onExitFullscreen?.(); this.onClose?.(); })
            } else {
              Text('小窗模式 · 双击画面进入全屏')
                .fontSize(13).fontColor(Theme.tertiaryText).width('100%')
            }

            this.Section('协同状态')
            this.CollaborationStatus()

            this.Section('连接状态')
            this.InfoRow('阶段', this.phaseText)
            this.InfoRow('状态', this.statusText)
            this.InfoRow('端口', this.port.toString())
            this.InfoRow('分辨率', this.vWidth > 0 ? (this.vWidth + ' × ' + this.vHeight) : '—')
            this.InfoRow('编码', this.vCodec !== '' ? this.vCodec.toUpperCase() : '—')
            Text(this.controlHint).fontSize(12).fontColor(Theme.tertiaryText).width('100%')

            this.Section('无线连接')
            this.ToggleRow('无线模式 (Wi‑Fi)', this.wirelessOn, (v: boolean) => { this.onToggleWireless?.(v); })
            this.InfoRow('Wi‑Fi 地址',
              this.wirelessOn ? (this.wifiIp !== '' ? (this.wifiIp + ' : ' + this.port) : '未连接 Wi‑Fi') : '仅 USB')
            Text(this.wirelessOn
              ? '同一 Wi‑Fi 下的 Mac 可自动发现，或手动输入上面的地址连接。'
              : '开启后可让同网段的 Mac 无线连接；关闭时仅支持数据线 (USB)。')
              .fontSize(12).fontColor(Theme.tertiaryText).width('100%')

            CommercialAccountSettings({
              available: this.accountDeletionAvailable,
              deleting: this.accountDeletionInFlight,
              onDeleteAccount: () => { this.onDeleteAccount?.(); },
            })

            this.Section('已配对设备')
            if (this.pairedPeers.length === 0) {
              Text('暂无。首次无线连接时在本机点「允许」即可记住该 Mac。')
                .fontSize(12).fontColor(Theme.tertiaryText).width('100%')
            } else {
              ForEach(this.pairedPeers, (p: TrustedPeer) => {
                Row() {
                  Column({ space: 2 }) {
                    Text(p.name !== '' ? p.name : 'Mac').fontSize(15)
                      .fontColor(p.cleanupRequired === true ? Theme.busy : Theme.primaryText).maxLines(1)
                    if (p.cleanupRequired === true) {
                      Text('配对未完成，请重试移除')
                        .fontSize(12).fontColor(Theme.busy).width('100%')
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Button('移除').fontSize(13).height(30).fontColor(Theme.accent)
                    .backgroundColor(Theme.canvas)
                    .onClick(() => { this.onForgetPeer?.(p.peerId); })
                }.width('100%').padding({ top: 4, bottom: 4 })
              }, (p: TrustedPeer) => p.peerId)
            }

            this.Section('触控板手势')
            this.CheatRow('移动', '单指滑动')
            this.CheatRow('单击 / 右键', '轻点 / 双指轻点')
            this.CheatRow('滚动 / 缩放', '双指滑动 / 双指捏合')
            this.CheatRow('拖动', '双击后滑动，再轻点放下')

            this.Section('键盘映射')
            this.CheatRow('Alt', '⌘ Command')
            this.CheatRow('⊙ 圆环', '⌥ Option')
            this.CheatRow('Ctrl', 'Control')
            this.CheatRow('Caps', '切换中 / 英文输入')
            this.CheatRow('Ctrl+Alt+空格', '表情与符号')

            this.Section('画质设置')
            Text('分辨率 / 刷新率 / 编码 / 码率由 Mac 端自动协商，可在 Mac 菜单栏 App 中调整。')
              .fontSize(12).fontColor(Theme.tertiaryText).width('100%')
          }.width('100%')
        }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
      }
      .width(this.panelWidth).height(this.panelHeight)
      .padding(22).borderRadius(Theme.radiusLg)
      .backgroundColor(Theme.surface)
      .border({ width: 1, color: Theme.outline })
      .shadow({ radius: 24, color: '#50000000', offsetX: 0, offsetY: 8 })
    }
    .width('100%').height('100%').zIndex(20)
  }

  @Builder
  CollaborationStatus() {
    Column({ space: 4 }) {
      Row() {
        Text('当前阶段 · ' + this.inspectorPhase).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(Theme.primaryText)
        Blank()
        Text(this.inspectorEvidence).fontSize(12).fontColor(Theme.accent)
      }.width('100%')
      Text('自动动作 · ' + this.inspectorAction).fontSize(12).fontColor(Theme.secondaryText).width('100%')
      Text(this.inspectorBottleneck).fontSize(12).fontColor(Theme.tertiaryText).width('100%')
        .margin({ bottom: 4 })
      this.InspectorRow('接收完整', this.receiverComplete)
      this.InspectorRow('解码提交', this.decoderSubmitted)
      this.InspectorRow('解码输出', this.decoderOutput)
      this.InspectorRow('渲染调用', this.renderCalled)
      this.InspectorRow('呈现', this.presented)
    }
    .width('100%').padding(12).borderRadius(Theme.radius)
    .backgroundColor(Theme.canvas).border({ width: 1, color: Theme.outline })
  }

  @Builder
  InspectorRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(13).fontColor(Theme.secondaryText)
      Blank()
      Text(value).fontSize(13).fontColor(Theme.primaryText).maxLines(1)
    }.width('100%').padding({ top: 2, bottom: 2 })
  }

  @Builder
  Section(title: string) {
    Text(title).fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor(Theme.accent).width('100%').margin({ top: 4 })
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(15).fontColor(Theme.secondaryText)
      Blank()
      Text(value).fontSize(15).fontColor(Theme.primaryText)
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  ToggleRow(label: string, on: boolean, onChange: (v: boolean) => void) {
    Row() {
      Text(label).fontSize(15).fontColor(Theme.primaryText)
      Blank()
      Toggle({ type: ToggleType.Switch, isOn: on })
        .selectedColor(Theme.accent)
        .onChange((v: boolean) => { onChange(v); })
    }.width('100%').padding({ top: 4, bottom: 4 })
  }

  @Builder
  CheatRow(action: string, how: string) {
    Row() {
      Text(action).fontSize(14).fontColor(Theme.primaryText)
      Blank()
      Text(how).fontSize(14).fontColor(Theme.secondaryText)
    }.width('100%').padding({ top: 5, bottom: 5 })
  }
}
