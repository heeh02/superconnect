import { Theme } from '../ui/Theme';
import {
  AppGalleryPurchaseCoordinator,
  AppGalleryPurchaseStateKind,
} from './AppGalleryPurchaseCoordinator';
import type {
  AppGalleryProductDescriptor,
  AppGalleryPurchaseState,
} from './AppGalleryPurchaseCoordinator';
import {
  CommercialAccessStage,
  commercialStageLabel,
} from './CommercialAccessState';
import { CommercialAccountSettings } from './CommercialAccountSettings';

@Component
export struct CommercialLockedView {
  @Prop @Watch('onCoordinatorChanged') coordinator: AppGalleryPurchaseCoordinator | null = null;
  @Prop accessStage: CommercialAccessStage = CommercialAccessStage.Locked;
  @Prop accessDetail: string = '需要先验证邮箱账户；验证码本身不会解锁投屏。';
  @Prop activationAvailable: boolean = false;
  @Prop accountDeletionAvailable: boolean = false;
  @Prop accountDeletionInFlight: boolean = false;
  @State private status: string = '需要先登录许可账户；本机交易不会直接解锁。';
  @State private supporterTitle: string = '支持档 · 正式购买暂未开放';
  @State private allDeviceTitle: string = '全设备互联档 · 正式购买暂未开放';
  @State private purchaseEnabled: boolean = false;
  @State private restoreEnabled: boolean = false;
  @State private email: string = '';
  @State private code: string = '';
  onRequestEmailCode?: (email: string) => void;
  onVerifyEmailCode?: (code: string) => void;
  onCancelActivation?: () => void;
  onPurchase?: (productId: string) => void;
  onRestore?: () => void;
  onRestoreAccount?: () => void;
  onDeleteAccount?: () => void;

  aboutToDisappear(): void {
    this.email = '';
    this.code = '';
    if (this.accessStage !== CommercialAccessStage.Authorized) {
      this.onCancelActivation?.();
    }
  }

  aboutToAppear(): void {
    this.loadProducts();
  }

  private onCoordinatorChanged(): void {
    this.loadProducts();
  }

  private loadProducts(): void {
    this.purchaseEnabled = false;
    this.restoreEnabled = false;
    this.supporterTitle = '支持档 · 正式购买暂未开放';
    this.allDeviceTitle = '全设备互联档 · 正式购买暂未开放';
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    if (coordinator === null) {
      this.status = '正式购买暂未开放；价格与币种仍待 AppGallery 商店确认。';
      return;
    }
    coordinator.onState = (state: AppGalleryPurchaseState): void => { this.render(state); };
    this.status = '正在加载 AppGallery 商品…';
    coordinator.loadProducts();
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Text('选择 Superconnect Standard 正式权益').fontSize(30).fontWeight(FontWeight.Bold)
        Text('Standard 没有免费投屏档或订阅；已公开 FOSS 预览是独立发行，不授予 Standard 权益。')
          .fontSize(16).fontColor(Theme.secondaryText).textAlign(TextAlign.Center)
        Column({ space: 5 }) {
          Text(commercialStageLabel(this.accessStage)).fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(Theme.primaryText)
          Text(this.accessDetail).fontSize(14).fontColor(Theme.secondaryText)
            .textAlign(TextAlign.Center).width('100%')
        }
        .width('100%').padding(16).borderRadius(14).backgroundColor(Theme.surface)
        if (this.accessStage === CommercialAccessStage.Locked ||
            this.accessStage === CommercialAccessStage.RequestingEmailCode ||
            this.accessStage === CommercialAccessStage.AwaitingEmailCode) {
          TextInput({ placeholder: '邮箱地址', text: this.email })
            .maxLength(254).width('100%').height(48)
            .onChange((value: string): void => { this.email = value; })
          Button(this.accessStage === CommercialAccessStage.RequestingEmailCode
            ? '正在发送…' : '发送邮件验证码')
            .enabled(this.activationAvailable && this.accessStage === CommercialAccessStage.Locked)
            .width('100%').height(44)
            .onClick((): void => { this.onRequestEmailCode?.(this.email); })
        }
        if (this.accessStage === CommercialAccessStage.AwaitingEmailCode) {
          TextInput({ placeholder: '6 位邮件验证码', text: this.code })
            .maxLength(6).width('100%').height(48)
            .onChange((value: string): void => { this.code = value; })
          Row({ space: 10 }) {
            Button('验证邮箱验证码').enabled(this.activationAvailable).layoutWeight(1).height(44)
              .onClick((): void => { this.onVerifyEmailCode?.(this.code); this.code = ''; })
            Button('取消').layoutWeight(1).height(44)
              .onClick((): void => { this.cancelActivation(); })
          }.width('100%')
        }
        this.card('支持档', '基础投屏、低延迟、本地墨迹与 Mac 主显示器；价格待商店确认。')
        this.card('全设备互联档', '继承支持档，只开放有签名真机证据的设备方向；价格待商店确认。')
        this.card('自提需求服务 · ¥666', '独立可行性评估服务；不在 App 内购买，不产生运行授权。')
        Button('恢复账号中的已购权益（无需再次付款）')
          .enabled(this.activationAvailable && this.accessStage === CommercialAccessStage.AccountAuthenticated)
          .onClick((): void => { this.onRestoreAccount?.(); })
        Button(this.supporterTitle)
          .enabled(this.purchaseEnabled && this.accessStage === CommercialAccessStage.AccountAuthenticated)
          .onClick((): void => { this.purchase(this.coordinator?.supporterProductId ?? ''); })
        Button(this.allDeviceTitle)
          .enabled(this.purchaseEnabled && this.accessStage === CommercialAccessStage.AccountAuthenticated)
          .onClick((): void => { this.purchase(this.coordinator?.allDeviceProductId ?? ''); })
        Button('恢复 AppGallery 购买（备用）')
          .enabled(this.restoreEnabled && this.accessStage === CommercialAccessStage.AccountAuthenticated)
          .onClick((): void => { this.restore(); })
        if (this.accessStage === CommercialAccessStage.AccountAuthenticated) {
          CommercialAccountSettings({
            available: this.accountDeletionAvailable,
            deleting: this.accountDeletionInFlight,
            onDeleteAccount: () => { this.onDeleteAccount?.(); },
          })
        }
        Text(this.status).fontSize(13).fontColor(Theme.secondaryText).textAlign(TextAlign.Center)
      }
      .width('100%').padding(28)
    }
    .width('100%').height('100%').backgroundColor(Theme.canvas)
  }

  private purchase(productId: string): void {
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    if (!this.purchaseEnabled || productId.length === 0 ||
        (coordinator === null && this.onPurchase === undefined)) { return; }
    if (this.onPurchase !== undefined) { this.onPurchase(productId); }
    else { coordinator?.purchase(productId); }
  }

  private restore(): void {
    if (!this.restoreEnabled) { return; }
    if (this.onRestore !== undefined) { this.onRestore(); }
    else { this.coordinator?.restore(); }
  }

  private cancelActivation(): void {
    this.email = '';
    this.code = '';
    this.onCancelActivation?.();
  }

  private render(state: AppGalleryPurchaseState): void {
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    this.purchaseEnabled = coordinator?.newPurchaseAvailable() ?? false;
    this.restoreEnabled = coordinator?.restoreAvailable() ?? false;
    if (state.kind === AppGalleryPurchaseStateKind.Ready) {
      const values: Map<string, AppGalleryProductDescriptor> = new Map();
      state.products.forEach((value: AppGalleryProductDescriptor): void => { values.set(value.id, value); });
      const supporter: AppGalleryProductDescriptor | undefined = values.get(
        this.coordinator?.supporterProductId ?? '');
      const allDevice: AppGalleryProductDescriptor | undefined = values.get(
        this.coordinator?.allDeviceProductId ?? '');
      this.supporterTitle = supporter === undefined ? '购买支持档' : `购买支持档 · ${supporter.displayPrice}`;
      this.allDeviceTitle = allDevice === undefined ? '购买全设备互联档' :
        `购买全设备互联档 · ${allDevice.displayPrice}`;
      this.status = 'AppGallery 商品、币种与价格契约已核验；购买后仍需设备绑定的服务端签名授权。';
      return;
    }
    if (state.kind === AppGalleryPurchaseStateKind.Loading) {
      this.status = '正在读取 AppGallery 权益…';
    } else if (state.kind === AppGalleryPurchaseStateKind.Purchasing) {
      this.status = '正在等待 AppGallery 完成购买…';
    } else if (state.kind === AppGalleryPurchaseStateKind.Cancelled) {
      this.status = '购买已取消；应用仍保持锁定。';
    } else if (state.kind === AppGalleryPurchaseStateKind.AwaitingSignedGrant) {
      this.status = '商店交易已由服务端接受；正在等待设备绑定的签名授权。';
      this.purchaseEnabled = false;
      this.restoreEnabled = false;
    } else {
      this.status = '正式购买暂未开放；价格待 AppGallery 商店确认。已有购买仍可恢复。';
    }
  }

  @Builder
  private card(title: string, detail: string) {
    Column({ space: 5 }) {
      Text(title).fontSize(20).fontWeight(FontWeight.Bold)
      Text(detail).fontSize(15).fontColor(Theme.secondaryText).textAlign(TextAlign.Center)
    }
    .width('100%').padding(16).borderRadius(14).backgroundColor(Theme.surface)
  }
}
