import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';
import { Theme } from './Theme';
import { SourceConnectionOwner } from '../services/connection/role/SourceConnectionOwner';
import { AppEnvironment } from '../app/AppEnvironment';
import { display } from '@kit.ArkUI';

export interface SourceCaptureSize {
  width: number;
  height: number;
}

/** Preserve the current device orientation while bounding encoder and network cost. */
export function sourceCaptureSize(screenWidth: number, screenHeight: number): SourceCaptureSize {
  const fallback: SourceCaptureSize = { width: 1920, height: 1080 };
  if (!Number.isInteger(screenWidth) || !Number.isInteger(screenHeight) ||
      screenWidth < 176 || screenHeight < 144) {
    return fallback;
  }
  const scale: number = Math.min(1, 1920 / Math.max(screenWidth, screenHeight));
  const width: number = Math.floor(screenWidth * scale / 2) * 2;
  const height: number = Math.floor(screenHeight * scale / 2) * 2;
  return width >= 176 && height >= 144 ? { width, height } : fallback;
}

function sourceStateLabel(state: string): string {
  switch (state) {
    case 'idle': return '待机';
    case 'connecting': return '连接中';
    case 'tcp_connected': return 'TCP 已连接，等待就绪';
    case 'authenticating': return '认证中';
    case 'ready': return '准备投屏';
    case 'awaiting_picker': return '等待屏幕授权';
    case 'started': return '正在共享本机屏幕 · ' + experienceText(Copy.viewOnly);
    case 'presenting': return '正在投屏 · ' + experienceText(Copy.viewOnly);
    case 'recovering': return '正在恢复';
    case 'closing': return '正在关闭';
    case 'canceled': return experienceText(Copy.cancelled);
    case 'closed':
    case 'stopped':
    case 'interrupted':
    case 'stopped_by_call':
    case 'stopped_by_user_switches':
    case 'background': return '已停止';
    case 'error': return '发生错误';
    default: return '处理中';
  }
}

/** Terminal capture callbacks must leave the product entry point ready for another start. */
export function sourceStateIsInactive(state: string): boolean {
  switch (state) {
    case 'idle':
    case 'closed':
    case 'error':
    case 'canceled':
    case 'stopped':
    case 'interrupted':
    case 'stopped_by_call':
    case 'stopped_by_user_switches':
    case 'background':
      return true;
    default:
      return false;
  }
}

/** Small, explicit source entry point; connection/session/capture remain off the UI thread. */
@Component
export struct SourceSharePanel {
  @StorageProp('pxDark') private dark: boolean = false;
  environment: AppEnvironment | null = null;
  @Prop sourceState: string = 'idle';
  @Prop sourceDetail: string = '';
  @Prop allDeviceAuthorized: boolean = false;
  onLog?: (message: string) => void;
  @State private active: boolean = false;
  @State private addressError: string = '';
  @State private portError: string = '';
  @State private address: string = '';
  @State private portText: string = '8888';
  private owner: SourceConnectionOwner | null = null;

  aboutToAppear(): void {
    this.owner = this.environment?.source ?? null;
    this.address = this.environment?.sourceAddress ?? '';
    this.portText = this.environment?.sourcePort ?? '8888';
  }

  aboutToDisappear(): void {
    if (this.environment !== null) {
      this.environment.sourceAddress = this.address;
      this.environment.sourcePort = this.portText;
    }
    this.owner = null;
  }

  build(): void {
    if (this.allDeviceAuthorized) { this.panelContent(); }
  }

  @Builder
  private panelContent() {
    Column({ space: 10 }) {
      Text('本机 → 接收设备').fontSize(20).fontWeight(FontWeight.Bold)
        .fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
      Text('完成安全连接后，系统会请求屏幕选择；不会录制麦克风。')
        .fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
      Text('镜像本机屏幕 · ' + experienceText(Copy.viewOnly)).fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText))
      Text('找不到设备？手动连接').fontSize(18).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText))
      Text('接收端 IPv4 地址').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
      Row({ space: 8 }) {
        TextInput({ placeholder: '接收端 IPv4 地址', text: this.address })
          .id('source-address').type(InputType.URL).layoutWeight(1).height(Theme.controlMinHeight)
          .onChange((value: string): void => { this.address = value.trim(); this.validateEndpoint(); })
      }.width('100%')
      if (this.addressError !== '') { Text(this.addressError).fontSize(14).fontColor(this.dark ? Theme.accentDark : Theme.busy).width('100%') }
      Text('端口').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
      Row() {
        TextInput({ placeholder: '端口', text: this.portText })
          .id('source-port').type(InputType.Number).width('100%').height(Theme.controlMinHeight).maxLength(5)
          .onChange((value: string): void => { this.portText = value.trim(); this.validateEndpoint(); })
      }.width('100%')
      if (this.portError !== '') { Text(this.portError).fontSize(14).fontColor(this.dark ? Theme.accentDark : Theme.busy).width('100%') }
      Row({ space: 8 }) {
      if (!sourceStateIsInactive(this.sourceState)) {
          Button(experienceText(Copy.stop)).layoutWeight(1).height(Theme.controlMinHeight)
            .onClick((): void => { this.stop(); })
        } else {
          Button(experienceText(this.sourceState === 'canceled' || this.sourceState === 'error'
            ? Copy.againStart : Copy.connect)).layoutWeight(1).height(Theme.controlMinHeight)
            .enabled(this.owner !== null).onClick((): void => { this.start(); })
        }
        Text(sourceStateLabel(this.sourceState)).fontSize(14).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText))
      }.width('100%')
      if (this.sourceDetail !== '') {
        Text(this.sourceDetail).fontSize(Theme.small)
          .fontColor((this.dark ? Theme.supportTextDark : Theme.supportText)).width('100%').maxLines(2)
      }
    }
    .width('100%').padding(16).backgroundColor($r('app.color.px_surface')).borderRadius(Theme.radius)
    .border({ width: 1, color: Theme.outline })
  }

  private start(): void {
    if (!this.allDeviceAuthorized) { return; }
    if (!this.validateEndpoint()) {
      focusControl.requestFocus(this.addressError !== '' ? 'source-address' : 'source-port');
      return;
    }
    const port: number = Number(this.portText);
    if (this.address.length === 0 || !Number.isInteger(port) || port <= 0 || port > 65535) { return; }
    const owner: SourceConnectionOwner | null = this.owner;
    if (owner === null) { return; }
    let size: SourceCaptureSize = { width: 1920, height: 1080 };
    try {
      const current: display.Display = display.getDefaultDisplaySync();
      size = sourceCaptureSize(current.width, current.height);
    } catch (error) {
      this.onLog?.('source display geometry unavailable; using bounded fallback');
    }
    this.active = true;
    owner.start(this.address, port, size.width, size.height).then((started: boolean): void => {
      if (!started) { this.active = false; }
    }).catch((error: Object): void => {
      this.active = false; this.onLog?.('source start failed');
    });
  }

  private stop(): void {
    this.owner?.stop().catch((error: Object): void => { this.onLog?.('source stop failed'); });
  }

  private validateEndpoint(): boolean {
    if (this.environment !== null) {
      this.environment.sourceAddress = this.address;
      this.environment.sourcePort = this.portText;
    }
    const validAddress: boolean = /^\d{1,3}(?:\.\d{1,3}){3}$/.test(this.address) &&
      this.address.split('.').every((part: string): boolean => Number(part) <= 255);
    const port: number = Number(this.portText);
    this.addressError = validAddress ? '' : experienceText(Copy.invalidAddress);
    this.portError = /^\d+$/.test(this.portText) && Number.isInteger(port) && port > 0 && port <= 65535
      ? '' : experienceText(Copy.invalidPort);
    return this.addressError === '' && this.portError === '';
  }

}
