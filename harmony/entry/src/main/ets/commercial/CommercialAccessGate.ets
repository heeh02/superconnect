import sc from 'libsuperconnect.so';
import type { common } from '@kit.AbilityKit';
import {
  AppGalleryPurchaseCoordinator,
  AppGalleryPurchaseStateKind,
  unverifiedAppGalleryPurchaseCatalog,
} from './AppGalleryPurchaseCoordinator';
import { AppGalleryIapEffect } from './AppGalleryIapEffect';
import {
  CommercialStoreReferenceTransport,
} from './CommercialStoreReferenceTransport';
import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';
import { HarmonyCommercialAccessRuntime } from './CommercialAccessRuntime';
import { AssetCommercialGrantCache } from './CommercialGrantCache';
import { HuksCommercialDeviceKey } from './CommercialDeviceKey';
import type {
  HarmonyCommercialGrantConfiguration, HarmonyVerifiedCommercialGrant,
} from './CommercialGrantVerifier';
import { allDeviceAuthorized } from './CommercialSourceAccessProjection';
import { CommercialLicenseExchange } from './CommercialLicenseExchange';
import { CommercialLicenseTransport } from './CommercialLicenseTransport';
import { HarmonyCommercialAccountDeletionTransport } from './CommercialAccountDeletionTransport';
import {
  CommercialAccessStage,
  cloneCommercialAccessSnapshot,
  lockedCommercialAccessSnapshot,
} from './CommercialAccessState';
import type { CommercialAccessSnapshot } from './CommercialAccessState';
import {
  CommercialEmailActivationOwner,
} from './CommercialEmailActivation';
import type {
  CommercialAccountSessionFactory,
  CommercialEmailActivationTransport,
} from './CommercialEmailActivation';

/** Formal product gate. Store purchase never unlocks; only a verified signed grant may do so. */
export class CommercialAccessGate {
  private coordinator: AppGalleryPurchaseCoordinator | null = null;
  private runtime: HarmonyCommercialAccessRuntime = new HarmonyCommercialAccessRuntime(null);
  private exchange: CommercialLicenseExchange | null = null;
  private deletion: HarmonyCommercialAccountDeletionTransport | null = null;
  private emailOwner: CommercialEmailActivationOwner | null = null;
  private activationConfigured: boolean = false;
  private deletionInFlight: boolean = false;
  private refreshInFlight: boolean = false;
  private current: CommercialAccessSnapshot = lockedCommercialAccessSnapshot();
  private refreshId: number = 0;
  onGrantChanged: ((authorized: boolean) => void) | null = null;
  onStateChanged: ((snapshot: CommercialAccessSnapshot) => void) | null = null;
  onAccountSession: ((account: HarmonyCommercialAccountSession) => void) | null = null;

  snapshot(): CommercialAccessSnapshot { return cloneCommercialAccessSnapshot(this.current); }

  /** True only when an external production email transport and account resolver were injected. */
  activationAvailable(): boolean { return this.activationConfigured; }

  configureEmailActivation(
    transport: CommercialEmailActivationTransport,
    accountFactory: CommercialAccountSessionFactory,
  ): void {
    this.emailOwner?.dispose();
    const owner: CommercialEmailActivationOwner = new CommercialEmailActivationOwner(
      transport, accountFactory);
    owner.onStateChanged = (snapshot: CommercialAccessSnapshot): void => {
      this.current = snapshot;
      this.onStateChanged?.(cloneCommercialAccessSnapshot(snapshot));
      if (snapshot.stage === CommercialAccessStage.AccountAuthenticated) {
        const account: HarmonyCommercialAccountSession | null = owner.accountSession();
        if (account !== null) { this.onAccountSession?.(account); }
      }
    };
    this.emailOwner = owner;
    this.activationConfigured = true;
    const initial: CommercialAccessSnapshot = lockedCommercialAccessSnapshot();
    initial.detail = '请输入邮箱以获取一次性验证码。';
    this.publish(initial);
  }

  requestEmailCode(email: string): Promise<void> {
    const owner: CommercialEmailActivationOwner | null = this.emailOwner;
    if (owner === null) { return Promise.resolve(); }
    return owner.requestCode(email);
  }

  verifyEmailCode(code: string): Promise<boolean> {
    const owner: CommercialEmailActivationOwner | null = this.emailOwner;
    if (owner === null) { return Promise.resolve(false); }
    return owner.verifyCode(code);
  }

  cancelActivation(): void { this.emailOwner?.cancel(); }

  configureCommercial(
    context: common.UIAbilityContext,
    storeVerificationEndpoint: string,
    licenseRefreshEndpoint: string,
    account: HarmonyCommercialAccountSession,
    configuration: HarmonyCommercialGrantConfiguration,
    accountDeletionEndpoint: string = '',
  ): AppGalleryPurchaseCoordinator {
    // The Store and device-proof transports must use the exact account session produced by the
    // verified email owner.  An application-user binding alone is not sufficient: accepting a
    // caller-supplied session here could attach a purchase to a different authenticated account.
    const authenticatedAccount: HarmonyCommercialAccountSession | null =
      this.emailOwner?.accountSession() ?? null;
    if (authenticatedAccount === null || authenticatedAccount !== account) {
      throw new Error('commercial_account_session_not_authenticated');
    }
    this.nextRefreshId();
    this.refreshInFlight = false;
    const key: HuksCommercialDeviceKey = new HuksCommercialDeviceKey();
    const cache: AssetCommercialGrantCache = new AssetCommercialGrantCache();
    this.runtime = new HarmonyCommercialAccessRuntime(configuration, key, cache);
    this.exchange = new CommercialLicenseExchange(
      this.runtime,
      key,
      new CommercialLicenseTransport(licenseRefreshEndpoint, account),
      configuration.audience,
    );
    this.deletion = accountDeletionEndpoint === '' ? null :
      new HarmonyCommercialAccountDeletionTransport(accountDeletionEndpoint, account);
    const coordinator: AppGalleryPurchaseCoordinator = new AppGalleryPurchaseCoordinator(
      new AppGalleryIapEffect(context),
      new CommercialStoreReferenceTransport(storeVerificationEndpoint, account),
      account.applicationUserName,
      unverifiedAppGalleryPurchaseCatalog(),
    );
    coordinator.onSignedGrantRefreshRequired = (): void => { this.refreshSignedGrant(); };
    coordinator.onDeletionAvailabilityChanged = (): void => { this.publish(this.copyCurrent()); };
    this.coordinator = coordinator;
    const authenticated: CommercialAccessSnapshot = this.copyCurrent();
    authenticated.stage = CommercialAccessStage.AccountAuthenticated;
    authenticated.accountAuthenticated = true;
    authenticated.grantVerified = false;
    authenticated.canCast = false;
    authenticated.allDeviceAuthorized = false;
    authenticated.detail = '账户已验证；还需完成购买/恢复与设备绑定授权。';
    this.publish(authenticated);
    return coordinator;
  }

  purchaseCoordinator(): AppGalleryPurchaseCoordinator | null { return this.coordinator; }

  accountDeletionAvailable(): boolean {
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    return this.deletion !== null && !this.deletionInFlight && !this.refreshInFlight &&
      this.current.accountAuthenticated && coordinator !== null &&
      coordinator.accountDeletionAvailable() &&
      (this.current.stage === CommercialAccessStage.AccountAuthenticated ||
        this.current.stage === CommercialAccessStage.Authorized);
  }

  accountDeletionInFlight(): boolean { return this.deletionInFlight; }

  async deleteAccount(): Promise<boolean> {
    const deletion: HarmonyCommercialAccountDeletionTransport | null = this.deletion;
    if (deletion === null || !this.accountDeletionAvailable() ||
        this.emailOwner === null || this.emailOwner.accountSession() === null) {
      return false;
    }
    this.deletionInFlight = true;
    try { this.nextRefreshId(); } catch (error) {
      this.deletionInFlight = false;
      return false;
    }
    const previous: CommercialAccessSnapshot = this.copyCurrent();
    const deleting: CommercialAccessSnapshot = this.copyCurrent();
    deleting.detail = '正在删除账户及本机授权数据。';
    this.publish(deleting);
    try {
      await deletion.deleteAccount();
    } catch (error) {
      this.deletionInFlight = false;
      const failed: CommercialAccessSnapshot = previous;
      failed.detail = '账户删除失败；本机授权仍保持原状态。';
      this.publish(failed);
      return false;
    }
    let fenceReady: boolean = false;
    try {
      await this.runtime.markAccountDeleted();
      fenceReady = true;
    } catch (error) {}
    let cacheRemoved: boolean = true;
    try { await this.runtime.revoke(); } catch (error) { cacheRemoved = false; }
    if (!fenceReady) {
      try {
        await this.runtime.markAccountDeleted();
        fenceReady = true;
      } catch (error) {}
    }
    const localCleanupFailed: boolean = !fenceReady || !cacheRemoved;
    this.emailOwner?.cancel();
    this.coordinator?.reset();
    this.coordinator = null;
    this.exchange = null;
    this.deletion = null;
    this.deletionInFlight = false;
    this.refreshInFlight = false;
    const locked: CommercialAccessSnapshot = lockedCommercialAccessSnapshot();
    locked.detail = localCleanupFailed
      ? (fenceReady
        ? '账户已删除；本机授权缓存清理失败，已启用删除隔离。'
        : '账户已删除；本机授权清理未完成，请重新安装后再激活。')
      : '账户及本机授权数据已删除。';
    this.publish(locked);
    this.onGrantChanged?.(false);
    return !localCleanupFailed;
  }

  async restoreCachedGrant(): Promise<boolean> {
    let verifierAvailable: boolean = false;
    try { verifierAvailable = sc.commercialVerifierAvailable(); }
    catch (error) { verifierAvailable = false; }
    if (!verifierAvailable) {
      const locked: CommercialAccessSnapshot = this.copyCurrent();
      locked.stage = CommercialAccessStage.Locked;
      locked.grantVerified = false;
      locked.canCast = false;
      locked.allDeviceAuthorized = false;
      locked.detail = '尚未获得设备绑定的签名投屏授权。';
      this.publish(locked);
      return false;
    }
    const now: number = Math.floor(Date.now() / 1000);
    const verified: HarmonyVerifiedCommercialGrant | null = await this.runtime.restoreCachedGrant(now);
    const restored: boolean = verified !== null;
    if (restored && verified !== null) {
      const authorized: CommercialAccessSnapshot = this.copyCurrent();
      authorized.stage = CommercialAccessStage.Authorized;
      authorized.accountAuthenticated = true;
      authorized.grantVerified = true;
      authorized.canCast = true;
      authorized.allDeviceAuthorized = allDeviceAuthorized(verified.grant);
      authorized.detail = '设备绑定的签名授权已恢复。';
      this.publish(authorized);
    } else {
      const locked: CommercialAccessSnapshot = this.copyCurrent();
      locked.stage = CommercialAccessStage.Locked;
      locked.grantVerified = false;
      locked.canCast = false;
      locked.allDeviceAuthorized = false;
      locked.detail = '尚未获得设备绑定的签名投屏授权。';
      this.publish(locked);
    }
    return restored;
  }

  async purchase(productId: string): Promise<void> {
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    if (coordinator === null || !this.current.accountAuthenticated) { return; }
    const verifying: CommercialAccessSnapshot = this.copyCurrent();
    verifying.stage = CommercialAccessStage.VerifyingPaymentOrRestore;
    verifying.detail = '正在向 AppGallery 服务端验证购买。';
    verifying.canCast = false;
    verifying.grantVerified = false;
    verifying.allDeviceAuthorized = false;
    this.publish(verifying);
    await coordinator.purchase(productId);
    const result: AppGalleryPurchaseStateKind = coordinator.state().kind;
    if (result === AppGalleryPurchaseStateKind.Failed) {
      this.restoreAccountAuthenticated('购买验证失败；尚未创建投屏权限。');
    } else if (result === AppGalleryPurchaseStateKind.Cancelled) {
      this.restoreAccountAuthenticated('购买已取消；应用仍保持锁定。');
    }
  }

  async restorePurchase(): Promise<void> {
    const coordinator: AppGalleryPurchaseCoordinator | null = this.coordinator;
    if (coordinator === null || !this.current.accountAuthenticated) { return; }
    const verifying: CommercialAccessSnapshot = this.copyCurrent();
    verifying.stage = CommercialAccessStage.VerifyingPaymentOrRestore;
    verifying.detail = '正在向 AppGallery 服务端验证恢复结果。';
    verifying.canCast = false;
    verifying.grantVerified = false;
    verifying.allDeviceAuthorized = false;
    this.publish(verifying);
    await coordinator.restore();
    const result: AppGalleryPurchaseStateKind = coordinator.state().kind;
    if (result === AppGalleryPurchaseStateKind.Failed) {
      this.restoreAccountAuthenticated('恢复验证失败；尚未创建投屏权限。');
    } else if (result === AppGalleryPurchaseStateKind.Cancelled) {
      this.restoreAccountAuthenticated('恢复已取消；应用仍保持锁定。');
    }
  }

  /**
   * Restore a previously verified Paddle/Store entitlement from the authenticated service account.
   * No local Store reference is accepted on this path; enrollment and the signed grant refresh are
   * still required before casting can become authorized. AppGallery restore remains available as a
   * separate fallback through restorePurchase().
   */
  restoreAccountGrant(): void {
    this.beginSignedGrantRefresh('正在恢复服务端已验证权益；正在绑定本机设备。');
  }

  private refreshSignedGrant(): void {
    this.beginSignedGrantRefresh('购买已由服务端接受；正在绑定本机设备。');
  }

  private beginSignedGrantRefresh(detail: string): void {
    const exchange: CommercialLicenseExchange | null = this.exchange;
    if (exchange === null) { this.onGrantChanged?.(false); return; }
    if (!this.current.accountAuthenticated || this.refreshInFlight) { return; }
    let requestId: number;
    try { requestId = this.nextRefreshId(); } catch (error) {
      this.refreshInFlight = false;
      this.restoreAccountAuthenticated('设备授权请求已耗尽；应用保持锁定。');
      this.onGrantChanged?.(false); return;
    }
    this.refreshInFlight = true;
    const enrolling: CommercialAccessSnapshot = this.copyCurrent();
    enrolling.stage = CommercialAccessStage.EnrollingDevice;
    enrolling.detail = detail;
    enrolling.canCast = false;
    enrolling.grantVerified = false;
    enrolling.allDeviceAuthorized = false;
    this.publish(enrolling);
    this.performRefresh(exchange, requestId);
  }

  private async performRefresh(exchange: CommercialLicenseExchange, requestId: number): Promise<void> {
    try {
      await exchange.enroll();
      if (requestId !== this.refreshId) { return; }
      const refreshing: CommercialAccessSnapshot = this.copyCurrent();
      refreshing.stage = CommercialAccessStage.RefreshingGrant;
      refreshing.detail = '设备已绑定；正在获取签名投屏授权。';
      refreshing.canCast = false;
      refreshing.grantVerified = false;
      refreshing.allDeviceAuthorized = false;
      this.publish(refreshing);
      const now: number = Math.floor(Date.now() / 1000);
      const verified: HarmonyVerifiedCommercialGrant = await exchange.refresh(now);
      if (requestId !== this.refreshId) { return; }
      const authorized: CommercialAccessSnapshot = this.copyCurrent();
      this.refreshInFlight = false;
      authorized.stage = CommercialAccessStage.Authorized;
      authorized.accountAuthenticated = true;
      authorized.grantVerified = true;
      authorized.canCast = true;
      authorized.allDeviceAuthorized = allDeviceAuthorized(verified.grant);
      authorized.detail = '设备绑定的签名投屏授权已生效。';
      this.publish(authorized);
      this.onGrantChanged?.(true);
    } catch (error) {
      if (requestId !== this.refreshId) { return; }
      this.refreshInFlight = false;
      try { await this.runtime.revoke(); } catch (revokeError) {}
      this.restoreAccountAuthenticated('设备绑定或签名授权失败；应用保持锁定。');
      this.onGrantChanged?.(false);
    }
  }

  private restoreAccountAuthenticated(detail: string): void {
    const restored: CommercialAccessSnapshot = this.copyCurrent();
    restored.stage = this.current.accountAuthenticated
      ? CommercialAccessStage.AccountAuthenticated : CommercialAccessStage.Locked;
    restored.detail = detail;
    restored.grantVerified = false;
    restored.canCast = false;
    restored.allDeviceAuthorized = false;
    this.publish(restored);
  }

  private publish(snapshot: CommercialAccessSnapshot): void {
    this.current = snapshot;
    this.onStateChanged?.(cloneCommercialAccessSnapshot(snapshot));
  }

  private copyCurrent(): CommercialAccessSnapshot {
    return cloneCommercialAccessSnapshot(this.current);
  }

  private nextRefreshId(): number {
    if (this.refreshId >= Number.MAX_SAFE_INTEGER) {
      throw new Error('commercial_grant_refresh_id_exhausted');
    }
    this.refreshId += 1;
    return this.refreshId;
  }
}
