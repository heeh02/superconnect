import { updateManager } from '@kit.AppGalleryKit';
import { bundleManager } from '@kit.AbilityKit';
import { uiAbilityHostContext } from './UIAbilityHostContext';
import { Theme } from './Theme';

/** AppGallery owns download, verification and installation; this view never stops casting. */
@Component
export struct AppGalleryUpdatePanel {
  @Prop sessionActive: boolean = false;
  @StorageProp('pxDark') private dark: boolean = false;
  @StorageProp('pxUpdateForeground') @Watch('readVersion') private foreground: number = 0;
  @State private version: string = '正在读取版本';
  @State private status: string = '尚未检查更新';
  @State private available: boolean = false;
  @State private busy: boolean = false;
  @State private checkedAt: string = '';
  private versionCode: number = 0;
  private dialogVersionCode: number = 0;
  private alive: boolean = false;

  aboutToAppear(): void { this.alive = true; this.readVersion(); }
  aboutToDisappear(): void { this.alive = false; }

  private async readVersion(): Promise<void> {
    try {
      const info = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (!this.alive) { return; }
      this.versionCode = info.versionCode;
      this.version = info.versionName + ' · 构建 ' + info.versionCode;
      if (this.dialogVersionCode > 0) {
        this.status = info.versionCode > this.dialogVersionCode ? '已更新：当前运行版本已确认' : '当前版本未变化；未确认安装更新';
        this.available = info.versionCode <= this.dialogVersionCode;
        this.dialogVersionCode = 0;
      }
    } catch (error) {
      if (this.alive) { this.version = '暂时无法读取当前版本'; }
    }
  }

  private async check(): Promise<void> {
    if (this.busy) { return; }
    const context = uiAbilityHostContext(this.getUIContext().getHostContext());
    if (context === undefined) { this.status = '暂时无法检查更新，请返回应用重试'; return; }
    this.busy = true; this.available = false; this.status = '正在检查 AppGallery 更新';
    try {
      const result = await updateManager.checkAppUpdate(context);
      if (!this.alive) { return; }
      this.checkedAt = new Date().toLocaleString();
      if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        this.available = true;
        this.status = 'AppGallery 有可用更新' + (result.versionName ? ' · ' + result.versionName : '');
      } else if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_NOT_EXIST) {
        this.status = 'AppGallery 未返回新版本';
      } else { this.status = '暂时无法确认更新结果，请重试'; }
    } catch (error) {
      if (this.alive) { this.status = '暂时无法检查更新，请检查网络或稍后重试'; }
    } finally { this.busy = false; }
  }

  private async showDialog(): Promise<void> {
    if (this.busy || !this.available) { return; }
    if (this.sessionActive) { this.status = '投屏结束后更新；请先在会话页明确停止投屏'; return; }
    const context = uiAbilityHostContext(this.getUIContext().getHostContext());
    if (context === undefined || this.versionCode <= 0) { this.status = '请先确认当前版本后重试'; return; }
    this.busy = true;
    this.dialogVersionCode = this.versionCode;
    try {
      const result = await updateManager.showUpdateDialog(context);
      if (!this.alive) { return; }
      this.status = result === updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS
        ? '已显示系统更新提示；等待用户与系统确认，尚未确认安装'
        : '无法显示更新提示，请稍后重试';
      if (result !== updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS) { this.dialogVersionCode = 0; }
    } catch (error) {
      this.dialogVersionCode = 0;
      if (this.alive) { this.status = '无法显示更新提示，请稍后重试'; }
    } finally { this.busy = false; }
  }

  build() {
    Column({ space: Theme.gap }) {
      Text('关于与更新').fontSize(20).fontColor(this.dark ? Theme.primaryTextDark : Theme.primaryText).width('100%')
      Text(this.version).fontSize(Theme.bodyMobile).fontColor(this.dark ? Theme.primaryTextDark : Theme.primaryText).width('100%')
      Text('Standard · AppGallery 更新渠道').fontSize(Theme.small).fontColor(this.dark ? Theme.supportTextDark : Theme.supportText).width('100%')
      Text(this.status).fontSize(Theme.bodyMobile).fontColor(this.dark ? Theme.secondaryTextDark : Theme.secondaryText).width('100%')
      if (this.checkedAt !== '') {
        Text('最近检查：' + this.checkedAt).fontSize(Theme.small).fontColor(this.dark ? Theme.supportTextDark : Theme.supportText)
      }
      Button('检查更新').height(Theme.controlMinHeight).width('100%').enabled(!this.busy)
        .onClick(() => { this.check(); })
      if (this.available) {
        Text(this.sessionActive ? '投屏结束后更新；当前会话继续。' : '下载、验证和安装由 AppGallery 系统界面处理。')
          .fontSize(Theme.bodyMobile).fontColor(this.dark ? Theme.secondaryTextDark : Theme.secondaryText)
        Button('打开系统更新提示').height(Theme.controlMinHeight).width('100%')
          .enabled(!this.busy && !this.sessionActive && this.versionCode > 0)
          .onClick(() => { this.showDialog(); })
      }
      Text('仅主动检查，不自动下载安装。此服务要求应用已上架并在真机运行；内部包检查结果不代表已具备正式更新资格。')
        .fontSize(Theme.small).fontColor(this.dark ? Theme.supportTextDark : Theme.supportText).width('100%')
    }.width('100%')
  }
}
