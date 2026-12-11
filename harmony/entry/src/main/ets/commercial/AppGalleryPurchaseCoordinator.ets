export enum AppGalleryProductKind {
  NonConsumable = 1,
  Unsupported = 255,
}

export interface AppGalleryProductDescriptor {
  id: string;
  displayName: string;
  displayPrice: string;
  currency: string;
  microPrice: number;
  kind: AppGalleryProductKind;
}

export interface AppGalleryPurchaseCatalogContract {
  verified: boolean;
  currency: string;
  supporterMicroPrice: number;
  allDeviceMicroPrice: number;
}

export interface AppGalleryPurchaseReference {
  purchaseToken: string;
  purchaseOrderId: string;
  productId: string;
  applicationUserName: string;
  kind: AppGalleryProductKind;
  /** True only for a restore item returned by AppGallery's unfinished-purchase query. */
  requiresFinish: boolean;
}

export enum AppGalleryPurchaseResultKind {
  Verified = 1,
  Cancelled = 2,
}

export interface AppGalleryPurchaseResult {
  kind: AppGalleryPurchaseResultKind;
  reference: AppGalleryPurchaseReference | null;
}

export interface AppGalleryPurchaseEffect {
  loadProducts(productIds: string[]): Promise<AppGalleryProductDescriptor[]>;
  purchase(productId: string, applicationUserName: string): Promise<AppGalleryPurchaseResult>;
  restore(applicationUserName: string): Promise<AppGalleryPurchaseReference[]>;
  finish(reference: AppGalleryPurchaseReference): Promise<void>;
}

export interface AppGalleryStoreReceipt {
  verified: boolean;
  changed: boolean;
  authenticatedServerTimeUnixSeconds: number;
}

export interface AppGalleryStoreReferenceVerifier {
  verify(reference: AppGalleryPurchaseReference): Promise<AppGalleryStoreReceipt>;
}

export enum AppGalleryPurchaseStateKind {
  Unavailable = 0,
  Loading = 1,
  Ready = 2,
  Purchasing = 3,
  Cancelled = 4,
  AwaitingSignedGrant = 5,
  Failed = 6,
}

export interface AppGalleryPurchaseState {
  kind: AppGalleryPurchaseStateKind;
  products: AppGalleryProductDescriptor[];
  verifiedTransactions: number;
}

const SUPPORTER: string = 'com.superconnect.commercial.supporter6.v1';
const ALL_DEVICE: string = 'com.superconnect.commercial.all-device66.v1';
const CNY: string = 'CNY';
const SUPPORTER_CNY_MICRO_PRICE: number = 28000000;
const ALL_DEVICE_CNY_MICRO_PRICE: number = 68000000;

/** Current AppGallery price points are not independently observed, so new purchase fails closed. */
export function unverifiedAppGalleryPurchaseCatalog(): AppGalleryPurchaseCatalogContract {
  return { verified: false, currency: '', supporterMicroPrice: 0, allDeviceMicroPrice: 0 };
}

/** AppGallery is only an acquisition effect. It can request a signed-grant refresh but never grants. */
export class AppGalleryPurchaseCoordinator {
  readonly supporterProductId: string = SUPPORTER;
  readonly allDeviceProductId: string = ALL_DEVICE;
  private readonly effect: AppGalleryPurchaseEffect;
  private readonly server: AppGalleryStoreReferenceVerifier;
  private readonly applicationUserName: string;
  private readonly catalog: AppGalleryPurchaseCatalogContract;
  private current: AppGalleryPurchaseState = {
    kind: AppGalleryPurchaseStateKind.Unavailable,
    products: [],
    verifiedTransactions: 0,
  };
  onState: ((state: AppGalleryPurchaseState) => void) | null = null;
  onSignedGrantRefreshRequired: (() => void) | null = null;
  onDeletionAvailabilityChanged: ((available: boolean) => void) | null = null;

  constructor(
    effect: AppGalleryPurchaseEffect,
    server: AppGalleryStoreReferenceVerifier,
    applicationUserName: string,
    catalog: AppGalleryPurchaseCatalogContract,
  ) {
    if (!AppGalleryPurchaseCoordinator.validIdentifier(applicationUserName, 256)) {
      throw new Error('appgallery_account_binding_invalid');
    }
    if (!AppGalleryPurchaseCoordinator.validCatalog(catalog)) {
      throw new Error('appgallery_purchase_catalog_invalid');
    }
    this.effect = effect;
    this.server = server;
    this.applicationUserName = applicationUserName;
    this.catalog = {
      verified: catalog.verified,
      currency: catalog.currency,
      supporterMicroPrice: catalog.supporterMicroPrice,
      allDeviceMicroPrice: catalog.allDeviceMicroPrice,
    };
  }

  state(): AppGalleryPurchaseState { return this.current; }

  newPurchaseAvailable(): boolean {
    return this.current.kind === AppGalleryPurchaseStateKind.Ready &&
      this.catalogMatches(this.current.products);
  }

  restoreAvailable(): boolean {
    return this.current.kind === AppGalleryPurchaseStateKind.Unavailable ||
      this.current.kind === AppGalleryPurchaseStateKind.Ready ||
      this.current.kind === AppGalleryPurchaseStateKind.Cancelled ||
      this.current.kind === AppGalleryPurchaseStateKind.Failed;
  }

  accountDeletionAvailable(): boolean {
    return this.current.kind === AppGalleryPurchaseStateKind.Unavailable ||
      this.current.kind === AppGalleryPurchaseStateKind.Ready ||
      this.current.kind === AppGalleryPurchaseStateKind.Cancelled ||
      this.current.kind === AppGalleryPurchaseStateKind.AwaitingSignedGrant ||
      this.current.kind === AppGalleryPurchaseStateKind.Failed;
  }

  /** Drop in-memory purchase delivery state after the authenticated account is deleted. */
  reset(): void {
    this.publish(AppGalleryPurchaseStateKind.Unavailable, [], 0);
  }

  async loadProducts(): Promise<void> {
    this.publish(AppGalleryPurchaseStateKind.Loading, [], 0);
    if (!this.catalog.verified) {
      this.publish(AppGalleryPurchaseStateKind.Failed, [], 0);
      return;
    }
    try {
      const products: AppGalleryProductDescriptor[] = await this.effect.loadProducts(
        [this.supporterProductId, this.allDeviceProductId]);
      const ids: Set<string> = new Set(products.map((value: AppGalleryProductDescriptor): string => value.id));
      if (products.length !== 2 || ids.size !== 2 || !ids.has(this.supporterProductId) ||
          !ids.has(this.allDeviceProductId) || products.some((value: AppGalleryProductDescriptor): boolean =>
            value.kind !== AppGalleryProductKind.NonConsumable || value.displayName.length === 0 ||
            value.displayPrice.length === 0 || value.currency.length === 0 ||
            !Number.isSafeInteger(value.microPrice) || value.microPrice <= 0) ||
          !this.catalogMatches(products)) {
        throw new Error('appgallery_product_contract_invalid');
      }
      products.sort((left: AppGalleryProductDescriptor, right: AppGalleryProductDescriptor): number =>
        left.id.localeCompare(right.id));
      this.publish(AppGalleryPurchaseStateKind.Ready, products, 0);
    } catch (e) {
      this.publish(AppGalleryPurchaseStateKind.Failed, [], 0);
    }
  }

  async purchase(productId: string): Promise<void> {
    if (!this.productIdAllowed(productId) || !this.newPurchaseAvailable() ||
        !this.current.products.some((value: AppGalleryProductDescriptor): boolean =>
          value.id === productId)) {
      this.publish(AppGalleryPurchaseStateKind.Failed, [], 0);
      return;
    }
    this.publish(AppGalleryPurchaseStateKind.Purchasing, this.current.products, 0);
    try {
      const result: AppGalleryPurchaseResult = await this.effect.purchase(
        productId, this.applicationUserName);
      if (result.kind === AppGalleryPurchaseResultKind.Cancelled) {
        this.publish(AppGalleryPurchaseStateKind.Cancelled, this.current.products, 0);
        return;
      }
      if (result.kind !== AppGalleryPurchaseResultKind.Verified || result.reference === null) {
        throw new Error('appgallery_purchase_result_invalid');
      }
      await this.reconcile(result.reference, productId, true);
      this.publish(AppGalleryPurchaseStateKind.AwaitingSignedGrant, this.current.products, 1);
      this.onSignedGrantRefreshRequired?.();
    } catch (e) {
      this.publish(AppGalleryPurchaseStateKind.Failed, this.current.products, 0);
    }
  }

  async restore(): Promise<void> {
    this.publish(AppGalleryPurchaseStateKind.Loading, this.current.products, 0);
    try {
      const references: AppGalleryPurchaseReference[] = await this.effect.restore(
        this.applicationUserName);
      // A token can be visible in both AppGallery query views. Preserve the strongest delivery
      // obligation before server verification: if either view says unfinished, finish it after
      // the server accepts the provider reference.
      const byToken: Map<string, AppGalleryPurchaseReference> = new Map();
      for (const reference of references) {
        if (!this.productIdAllowed(reference.productId)) { continue; }
        const previous: AppGalleryPurchaseReference | undefined = byToken.get(reference.purchaseToken);
        if (previous === undefined) {
          byToken.set(reference.purchaseToken, reference);
        } else {
          previous.requiresFinish = previous.requiresFinish || reference.requiresFinish;
        }
      }
      let verified: number = 0;
      for (const reference of byToken.values()) {
        await this.reconcile(reference, reference.productId, reference.requiresFinish);
        verified += 1;
      }
      if (verified === 0) { throw new Error('appgallery_restore_empty'); }
      this.publish(AppGalleryPurchaseStateKind.AwaitingSignedGrant, this.current.products, verified);
      this.onSignedGrantRefreshRequired?.();
    } catch (e) {
      this.publish(AppGalleryPurchaseStateKind.Failed, this.current.products, 0);
    }
  }

  private async reconcile(
    reference: AppGalleryPurchaseReference,
    expectedProductId: string,
    finish: boolean,
  ): Promise<void> {
    if (reference.productId !== expectedProductId ||
        reference.applicationUserName !== this.applicationUserName ||
        reference.kind !== AppGalleryProductKind.NonConsumable ||
        typeof reference.requiresFinish !== 'boolean' ||
        !AppGalleryPurchaseCoordinator.validIdentifier(reference.purchaseToken, 256) ||
        !AppGalleryPurchaseCoordinator.validIdentifier(reference.purchaseOrderId, 256)) {
      throw new Error('appgallery_purchase_binding_invalid');
    }
    const receipt: AppGalleryStoreReceipt = await this.server.verify(reference);
    if (!receipt.verified || !Number.isSafeInteger(receipt.authenticatedServerTimeUnixSeconds) ||
        receipt.authenticatedServerTimeUnixSeconds <= 0) {
      throw new Error('appgallery_store_verification_rejected');
    }
    if (finish) { await this.effect.finish(reference); }
  }

  private productIdAllowed(productId: string): boolean {
    return productId === this.supporterProductId || productId === this.allDeviceProductId;
  }

  private catalogMatches(products: AppGalleryProductDescriptor[]): boolean {
    if (!this.catalog.verified || products.length !== 2) { return false; }
    const supporter: AppGalleryProductDescriptor | undefined = products.find(
      (value: AppGalleryProductDescriptor): boolean => value.id === this.supporterProductId);
    const allDevice: AppGalleryProductDescriptor | undefined = products.find(
      (value: AppGalleryProductDescriptor): boolean => value.id === this.allDeviceProductId);
    return supporter !== undefined && allDevice !== undefined &&
      supporter.kind === AppGalleryProductKind.NonConsumable &&
      allDevice.kind === AppGalleryProductKind.NonConsumable &&
      supporter.currency === this.catalog.currency && allDevice.currency === this.catalog.currency &&
      supporter.microPrice === this.catalog.supporterMicroPrice &&
      allDevice.microPrice === this.catalog.allDeviceMicroPrice;
  }

  private publish(
    kind: AppGalleryPurchaseStateKind,
    products: AppGalleryProductDescriptor[],
    verifiedTransactions: number,
  ): void {
    this.current = { kind: kind, products: products, verifiedTransactions: verifiedTransactions };
    this.onState?.(this.current);
    this.onDeletionAvailabilityChanged?.(this.accountDeletionAvailable());
  }

  private static validIdentifier(value: string, maximumBytes: number): boolean {
    return value.length > 0 && value.length <= maximumBytes && !/[\u0000-\u001f\u007f]/.test(value);
  }

  private static validCatalog(value: AppGalleryPurchaseCatalogContract): boolean {
    if (!value.verified) {
      return value.currency === '' && value.supporterMicroPrice === 0 && value.allDeviceMicroPrice === 0;
    }
    return value.currency === CNY && value.supporterMicroPrice === SUPPORTER_CNY_MICRO_PRICE &&
      value.allDeviceMicroPrice === ALL_DEVICE_CNY_MICRO_PRICE;
  }
}
