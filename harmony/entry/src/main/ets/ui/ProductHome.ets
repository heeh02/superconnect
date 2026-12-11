import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';
import { Theme } from './Theme';
import { SourceSharePanel, sourceStateIsInactive } from './SourceSharePanel';
import { AppEnvironment } from '../app/AppEnvironment';
import { AppGalleryUpdatePanel } from './AppGalleryUpdatePanel';

/** Native task pages. Runtime/session owners stay in AppEnvironment. */
@Component
export struct ProductHome {
  @StorageProp('pxDark') private dark: boolean = false;
  @Prop page: string = 'devices';
  @Prop authorized: boolean = false;
  @Prop allDeviceAuthorized: boolean = false;
  @Prop sourceState: string = 'idle';
  @Prop sourceDetail: string = '';
  @Prop receiving: boolean = false;
  @Prop listening: boolean = false;
  @Prop headline: string = '';
  @Prop wirelessOn: boolean = false;
  @Prop address: string = '';
  @Prop port: number = 0;
  @Prop deviceName: string = '本机';
  @Prop version: string = '';
  environment: AppEnvironment | null = null;
  onNavigate: (page: string) => void = () => {};
  onTask: (page: string) => void = () => {};
  onStop: () => void = () => {};
  onReceive: () => void = () => {};
  onWireless: (enabled: boolean) => void = () => {};
  onControls: () => void = () => {};

  build() {
    Column() {
      Row() {
        if (this.page !== 'devices' && this.page !== 'settings') {
          Button('返回').height(Theme.controlMinHeight).onClick(() => { this.onNavigate('devices'); })
        }
        Text(this.page === 'source' ? experienceText(Copy.sendThisDevice) : this.page === 'receiver' ? experienceText(Copy.receiveScreen) :
          this.page === 'settings' ? experienceText(Copy.settings) : 'Superconnect')
          .fontSize(26).fontWeight(FontWeight.Bold).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).layoutWeight(1)
      }.width('100%').padding(16)
      Scroll() {
        Column({ space: Theme.sectionGap }) {
          if (this.page === 'devices') {
            if (!sourceStateIsInactive(this.sourceState) || this.receiving) { this.activeSession(); }
            Text('选择你要做的事').fontSize(20).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            Button(experienceText(Copy.sendThisDevice)).width('100%').height(Theme.controlMinHeight).backgroundColor(Theme.accent)
              .onClick(() => { this.onTask('source'); })
            Button(experienceText(Copy.receiveScreen)).width('100%').height(Theme.controlMinHeight)
              .fontColor(this.dark ? Theme.accentDark : Theme.accent).backgroundColor($r('app.color.px_surface'))
              .onClick(() => { this.onTask('receiver'); })
            Text('附近设备').fontSize(20).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            Text(this.authorized ? '尚未执行附近设备搜索。可准备接收，或通过手动地址投出本机。' :
              '激活后可搜索设备').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
            Button('连接帮助').height(Theme.controlMinHeight).onClick(() => { this.onNavigate('help'); })
          } else if (this.page === 'source') {
            if (this.allDeviceAuthorized && this.environment !== null) {
              SourceSharePanel({ environment: this.environment, sourceState: this.sourceState,
                sourceDetail: this.sourceDetail, allDeviceAuthorized: this.allDeviceAuthorized })
            } else { this.activation(); }
          } else if (this.page === 'receiver') {
            Text('其他设备 → ' + this.deviceName).fontSize(20).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            if (!this.authorized) { this.activation(); }
            else {
              Text(this.listening ? this.headline : '准备接收其他设备画面')
                .fontSize(18).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
              if (this.receiving) {
                Button('查看画面').height(Theme.controlMinHeight).width('100%').onClick(() => { this.onNavigate('preview'); })
                Button(experienceText(Copy.stop)).height(Theme.controlMinHeight).onClick(() => { this.onStop(); })
              } else {
                Button(this.listening ? '停止接收' : '开始接收').height(Theme.controlMinHeight).width('100%')
                  .onClick(() => { if (this.listening) { this.onStop(); } else { this.onReceive(); } })
              }
              Row() {
                Text('允许同网设备连接').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.wirelessOn }).enabled(this.listening)
                  .accessibilityText('允许同网设备连接').onChange((v: boolean) => { this.onWireless(v); })
              }.width('100%').height(Theme.controlMinHeight)
              Text(this.wirelessOn && this.port > 0 ? '接收地址：' + this.address + ' : ' + this.port :
                '无线接收尚未就绪').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
              Text('USB 接收仅供已配置 HDC 转发的内部测试；普通插线不代表路由就绪。')
                .fontSize(Theme.small).fontColor(this.dark ? Theme.supportTextDark : Theme.supportText).width('100%')
              Button('连接与输入设置').height(Theme.controlMinHeight).onClick(() => { this.onControls(); })
            }
          } else if (this.page === 'settings') {
            Text('账户与授权').fontSize(20).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            Text(this.authorized ? '本机授权已验证' : '激活 Superconnect 后连接设备')
              .fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
            Button('账户 / 激活与恢复').height(Theme.controlMinHeight).width('100%').onClick(() => { this.onNavigate('account'); })
            Button('权限与连接帮助').height(Theme.controlMinHeight).width('100%').onClick(() => { this.onNavigate('help'); })
            if (this.authorized) {
              Button('已配对设备与输入设置').height(Theme.controlMinHeight).width('100%').onClick(() => { this.onControls(); })
            }
            AppGalleryUpdatePanel({ sessionActive: this.listening || this.receiving || !sourceStateIsInactive(this.sourceState) })
          } else {
            Text('连接帮助').fontSize(22).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            Text('1. 两端连接同一网络，并在对端准备接收。\n2. 选择投出本机或接收画面，确认方向。\n3. 仅允许你认识的配对设备。\n4. 投出本机时，由系统确认本次屏幕共享；不会录制麦克风。\n5. 默认仅查看；控制须由实际能力与明确同意共同允许。')
              .fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
            Text('返回只切换页面。停止投屏结束会话；退出全屏返回预览。')
              .fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
            Text(this.version).fontSize(Theme.small).fontColor(this.dark ? Theme.supportTextDark : Theme.supportText)
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).padding(16)
      }.layoutWeight(1).width('100%')
      Row({ space: 16 }) {
        Button(experienceText(Copy.devices)).height(Theme.controlMinHeight).layoutWeight(1).onClick(() => { this.onNavigate('devices'); })
        Button(experienceText(Copy.settings)).height(Theme.controlMinHeight).layoutWeight(1).onClick(() => { this.onNavigate('settings'); })
      }.width('100%').padding(16).backgroundColor($r('app.color.px_surface'))
    }.width('100%').height('100%').backgroundColor($r('app.color.px_canvas'))
  }

  @Builder
  private activeSession() {
    Column({ space: 12 }) {
      Text(this.receiving ? '当前会话 · 其他设备 → 本机' : '当前会话 · 本机 → 接收设备')
        .fontSize(20).fontColor((this.dark ? Theme.primaryTextDark : Theme.primaryText)).width('100%')
      Text(this.receiving ? this.headline : '屏幕共享会话 · ' + experienceText(Copy.viewOnly))
        .fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText)).width('100%')
      Row({ space: 12 }) {
        Button('返回投屏').height(Theme.controlMinHeight).layoutWeight(1)
          .onClick(() => { this.onNavigate(this.receiving ? 'preview' : 'source'); })
        Button(experienceText(Copy.stop)).height(Theme.controlMinHeight).onClick(() => { this.onStop(); })
      }.width('100%')
    }.padding(16).width('100%').backgroundColor($r('app.color.px_surface')).borderRadius(16)
  }

  @Builder
  private activation() {
    Text('此操作需要有效授权；帮助和版本信息始终可查看。').fontSize(Theme.bodyMobile).fontColor((this.dark ? Theme.secondaryTextDark : Theme.secondaryText))
    Button('激活或恢复授权').height(Theme.controlMinHeight).width('100%').onClick(() => { this.onNavigate('account'); })
  }
}
