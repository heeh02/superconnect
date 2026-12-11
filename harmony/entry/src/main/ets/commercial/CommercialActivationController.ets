import {
  AppGalleryPurchaseCoordinator,
} from './AppGalleryPurchaseCoordinator';
import { CommercialAccessGate } from './CommercialAccessGate';
import type {
  CommercialAccessSnapshot,
} from './CommercialAccessState';
import {
  cloneCommercialAccessSnapshot,
  lockedCommercialAccessSnapshot,
} from './CommercialAccessState';
import type { common } from '@kit.AbilityKit';
import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';
import type { HarmonyCommercialGrantConfiguration } from './CommercialGrantVerifier';
import type {
  CommercialAccountSessionFactory,
  CommercialEmailActivationTransport,
} from './CommercialEmailActivation';

/**
 * Harmony composition facade for the commercial activation flow. Index projects this state only;
 * email, Store, device-proof and grant transitions stay behind the composition-root gate.
 */
export class CommercialActivationController {
  private readonly gate: CommercialAccessGate = new CommercialAccessGate();
  private current: CommercialAccessSnapshot = lockedCommercialAccessSnapshot();
  onStateChanged: ((snapshot: CommercialAccessSnapshot) => void) | null = null;
  onAccountSession: ((account: HarmonyCommercialAccountSession) => void) | null = null;

  constructor() {
    this.gate.onStateChanged = (snapshot: CommercialAccessSnapshot): void => {
      this.current = snapshot;
      this.onStateChanged?.(cloneCommercialAccessSnapshot(snapshot));
    };
    this.gate.onAccountSession = (account: HarmonyCommercialAccountSession): void => {
      this.onAccountSession?.(account);
    };
  }

  state(): CommercialAccessSnapshot { return cloneCommercialAccessSnapshot(this.current); }

  activationAvailable(): boolean { return this.gate.activationAvailable(); }

  configureEmailActivation(transport: CommercialEmailActivationTransport,
                            accountFactory: CommercialAccountSessionFactory): void {
    this.gate.configureEmailActivation(transport, accountFactory);
  }

  configureCommercial(
    context: common.UIAbilityContext,
    storeVerificationEndpoint: string,
    licenseRefreshEndpoint: string,
    account: HarmonyCommercialAccountSession,
    configuration: HarmonyCommercialGrantConfiguration,
    accountDeletionEndpoint: string = '',
  ): AppGalleryPurchaseCoordinator {
    return this.gate.configureCommercial(context, storeVerificationEndpoint,
      licenseRefreshEndpoint, account, configuration, accountDeletionEndpoint);
  }

  purchaseCoordinator(): AppGalleryPurchaseCoordinator | null {
    return this.gate.purchaseCoordinator();
  }

  restoreCachedGrant(): Promise<boolean> { return this.gate.restoreCachedGrant(); }

  requestEmailCode(email: string): Promise<void> { return this.gate.requestEmailCode(email); }

  verifyEmailCode(code: string): Promise<boolean> { return this.gate.verifyEmailCode(code); }

  cancelActivation(): void { this.gate.cancelActivation(); }

  purchase(productId: string): Promise<void> { return this.gate.purchase(productId); }

  restorePurchase(): Promise<void> { return this.gate.restorePurchase(); }

  /** Restore an existing paid account from the service ledger without opening another Store flow. */
  restoreAccountGrant(): void { this.gate.restoreAccountGrant(); }

  accountDeletionAvailable(): boolean { return this.gate.accountDeletionAvailable(); }

  accountDeletionInFlight(): boolean { return this.gate.accountDeletionInFlight(); }

  deleteAccount(): Promise<boolean> { return this.gate.deleteAccount(); }
}
