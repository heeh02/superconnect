import { iap } from '@kit.IAPKit';
import type { common } from '@kit.AbilityKit';
import util from '@ohos.util';
import {
  AppGalleryProductKind,
  AppGalleryPurchaseResultKind,
} from './AppGalleryPurchaseCoordinator';
import type {
  AppGalleryProductDescriptor,
  AppGalleryPurchaseEffect,
  AppGalleryPurchaseReference,
  AppGalleryPurchaseResult,
} from './AppGalleryPurchaseCoordinator';

interface PurchaseDataEnvelope { jwsPurchaseOrder: string; }
interface PurchaseOrderPayload {
  purchaseToken: string;
  purchaseOrderId: string;
  productId: string;
  productType: number;
  developerPayload: string;
}

/** Thin IAP Kit effect. JWS payload fields are untrusted references until the server verifies them. */
export class AppGalleryIapEffect implements AppGalleryPurchaseEffect {
  private readonly context: common.UIAbilityContext;
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  constructor(context: common.UIAbilityContext) { this.context = context; }

  async loadProducts(productIds: string[]): Promise<AppGalleryProductDescriptor[]> {
    let values: iap.Product[];
    try {
      values = await iap.queryProducts(this.context, {
        productType: iap.ProductType.NONCONSUMABLE,
        productIds: productIds,
      });
    } catch (error) {
      throw new Error('appgallery_product_query_failed');
    }
    return values.map((value: iap.Product): AppGalleryProductDescriptor => ({
      id: value.id,
      displayName: value.name,
      displayPrice: value.localPrice ?? '',
      currency: value.currency,
      microPrice: value.microPrice,
      kind: value.type === iap.ProductType.NONCONSUMABLE &&
        (value.status === undefined || value.status === iap.ProductStatus.VALID)
        ? AppGalleryProductKind.NonConsumable : AppGalleryProductKind.Unsupported,
    }));
  }

  async purchase(productId: string, applicationUserName: string): Promise<AppGalleryPurchaseResult> {
    try {
      const result: iap.CreatePurchaseResult = await iap.createPurchase(this.context, {
        productId: productId,
        productType: iap.ProductType.NONCONSUMABLE,
        developerPayload: applicationUserName,
        applicationUserName: applicationUserName,
      });
      return {
        kind: AppGalleryPurchaseResultKind.Verified,
        reference: AppGalleryIapEffect.reference(result.purchaseData, applicationUserName),
      };
    } catch (error) {
      const candidate: Record<string, Object> = error as Record<string, Object>;
      if (candidate['code'] === iap.IAPErrorCode.USER_CANCELED) {
        return { kind: AppGalleryPurchaseResultKind.Cancelled, reference: null };
      }
      throw new Error('appgallery_purchase_failed');
    }
  }

  async restore(applicationUserName: string): Promise<AppGalleryPurchaseReference[]> {
    const output: AppGalleryPurchaseReference[] = [];
    const seen: Set<string> = new Set();
    await this.queryInto(iap.PurchaseQueryType.CURRENT_ENTITLEMENT, applicationUserName, seen, output);
    await this.queryInto(iap.PurchaseQueryType.UNFINISHED, applicationUserName, seen, output);
    return output;
  }

  async finish(reference: AppGalleryPurchaseReference): Promise<void> {
    try {
      await iap.finishPurchase(this.context, {
        productType: iap.ProductType.NONCONSUMABLE,
        purchaseToken: reference.purchaseToken,
        purchaseOrderId: reference.purchaseOrderId,
      });
    } catch (error) {
      throw new Error('appgallery_finish_purchase_failed');
    }
  }

  private async queryInto(
    queryType: iap.PurchaseQueryType,
    applicationUserName: string,
    seen: Set<string>,
    output: AppGalleryPurchaseReference[],
  ): Promise<void> {
    let continuationToken: string | undefined = undefined;
    for (let page: number = 0; page < 8; page += 1) {
      let result: iap.QueryPurchaseResult;
      try {
        result = await iap.queryPurchases(this.context, {
          productType: iap.ProductType.NONCONSUMABLE,
          queryType: queryType,
          continuationToken: continuationToken,
        });
      } catch (error) {
        throw new Error('appgallery_purchase_restore_failed');
      }
      for (const purchaseData of result.purchaseDataList) {
        const reference: AppGalleryPurchaseReference = AppGalleryIapEffect.reference(
          purchaseData, applicationUserName);
        if (!seen.has(reference.purchaseToken)) {
          seen.add(reference.purchaseToken);
          reference.requiresFinish = queryType === iap.PurchaseQueryType.UNFINISHED;
          output.push(reference);
        } else if (queryType === iap.PurchaseQueryType.UNFINISHED) {
          const existing: AppGalleryPurchaseReference | undefined = output.find(
            (value: AppGalleryPurchaseReference): boolean => value.purchaseToken === reference.purchaseToken);
          if (existing !== undefined) { existing.requiresFinish = true; }
        }
      }
      if (result.continuationToken === undefined || result.continuationToken.length === 0) { return; }
      if (result.continuationToken === continuationToken) {
        throw new Error('appgallery_continuation_token_repeated');
      }
      continuationToken = result.continuationToken;
    }
    throw new Error('appgallery_restore_page_limit');
  }

  static reference(purchaseData: string, expectedApplicationUserName: string): AppGalleryPurchaseReference {
    if (purchaseData.length === 0 || purchaseData.length > 8192) {
      throw new Error('appgallery_purchase_data_invalid');
    }
    const envelope: PurchaseDataEnvelope = JSON.parse(purchaseData) as PurchaseDataEnvelope;
    if (typeof envelope.jwsPurchaseOrder !== 'string') {
      throw new Error('appgallery_purchase_jws_missing');
    }
    const segments: string[] = envelope.jwsPurchaseOrder.split('.');
    if (segments.length !== 3 || segments.some((value: string): boolean =>
      value.length === 0 || value.length > 8192 || value.includes('='))) {
      throw new Error('appgallery_purchase_jws_invalid');
    }
    const payloadBytes: Uint8Array = AppGalleryIapEffect.base64.decodeSync(
      segments[1], util.Type.BASIC_URL_SAFE);
    const payload: PurchaseOrderPayload = JSON.parse(
      AppGalleryIapEffect.decoder.decodeToString(payloadBytes)) as PurchaseOrderPayload;
    if (payload.productType !== iap.ProductType.NONCONSUMABLE ||
        payload.developerPayload !== expectedApplicationUserName ||
        !AppGalleryIapEffect.validIdentifier(payload.purchaseToken, 256) ||
        !AppGalleryIapEffect.validIdentifier(payload.purchaseOrderId, 256) ||
        !AppGalleryIapEffect.validIdentifier(payload.productId, 256)) {
      throw new Error('appgallery_purchase_payload_invalid');
    }
    return {
      purchaseToken: payload.purchaseToken,
      purchaseOrderId: payload.purchaseOrderId,
      productId: payload.productId,
      applicationUserName: expectedApplicationUserName,
      kind: AppGalleryProductKind.NonConsumable,
      requiresFinish: false,
    };
  }

  private static validIdentifier(value: string, maximumBytes: number): boolean {
    return typeof value === 'string' && value.length > 0 && value.length <= maximumBytes &&
      !/[\u0000-\u001f\u007f]/.test(value);
  }
}
