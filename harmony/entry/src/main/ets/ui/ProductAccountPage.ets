import { CommercialActivationController } from '../commercial/CommercialActivationController';
import { CommercialLockedView } from '../commercial/CommercialLockedView';
import { CommercialAccessStage } from '../commercial/CommercialAccessState';
import { Theme } from './Theme';

@Component
export struct ProductAccountPage {
  controller: CommercialActivationController = new CommercialActivationController();
  @Prop stage: CommercialAccessStage = CommercialAccessStage.Locked;
  @Prop detail: string = '';
  @Prop available: boolean = false;
  @Prop deletionAvailable: boolean = false;
  @Prop deleting: boolean = false;
  onBack: () => void = () => {};
  onDelete: () => void = () => {};
  build() {
    Column() {
      Button('返回设备').height(48).onClick(() => { this.onBack(); })
      CommercialLockedView({
        coordinator: this.controller.purchaseCoordinator(), accessStage: this.stage,
        accessDetail: this.detail, activationAvailable: this.available,
        accountDeletionAvailable: this.deletionAvailable, accountDeletionInFlight: this.deleting,
        onRequestEmailCode: (email: string): void => { this.controller.requestEmailCode(email); },
        onVerifyEmailCode: (code: string): void => { this.controller.verifyEmailCode(code); },
        onCancelActivation: (): void => { this.controller.cancelActivation(); },
        onPurchase: (productId: string): void => { this.controller.purchase(productId); },
        onRestoreAccount: (): void => { this.controller.restoreAccountGrant(); },
        onRestore: (): void => { this.controller.restorePurchase(); }, onDeleteAccount: this.onDelete,
      })
    }.height('100%').width('100%').backgroundColor(Theme.canvas)
  }
}
