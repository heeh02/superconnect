import { http } from '@kit.NetworkKit';
import type {
  AppGalleryPurchaseReference,
  AppGalleryStoreReceipt,
  AppGalleryStoreReferenceVerifier,
} from './AppGalleryPurchaseCoordinator';

export interface HarmonyCommercialAccountSession {
  readonly applicationUserName: string;
  authorizationHeaders(method: string, url: string, body: string): Promise<Record<string, string>>;
  /** Optional best-effort clear for a short-lived email activation session. */
  dispose?(): void;
}

interface StoreResponseWire {
  contract: string;
  verified: boolean;
  changed: boolean;
  authenticatedServerTimeUnixSeconds: number;
}

/** Strict authenticated Store-reference transport. It submits no account, price, receipt or grant. */
export class CommercialStoreReferenceTransport implements AppGalleryStoreReferenceVerifier {
  private readonly endpoint: string;
  private readonly account: HarmonyCommercialAccountSession;

  constructor(endpoint: string, account: HarmonyCommercialAccountSession) {
    if (!/^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?\/v1\/store\/verify$/.test(endpoint) ||
        endpoint.includes('@') || endpoint.includes('..')) {
      throw new Error('commercial_store_endpoint_invalid');
    }
    if (!CommercialStoreReferenceTransport.validIdentifier(account.applicationUserName, 256)) {
      throw new Error('commercial_account_binding_invalid');
    }
    this.endpoint = endpoint;
    this.account = account;
  }

  async verify(reference: AppGalleryPurchaseReference): Promise<AppGalleryStoreReceipt> {
    if (!CommercialStoreReferenceTransport.validIdentifier(reference.purchaseOrderId, 256) ||
        !CommercialStoreReferenceTransport.validIdentifier(reference.purchaseToken, 256) ||
        !CommercialStoreReferenceTransport.validIdentifier(reference.productId, 256)) {
      throw new Error('commercial_store_reference_invalid');
    }
    const body: string = JSON.stringify({
      storefront: 'appgallery',
      application: 'harmonyos',
      purchaseOrderId: reference.purchaseOrderId,
      purchaseToken: reference.purchaseToken,
      productId: reference.productId,
    });
    if (body.length === 0 || body.length > 8192) {
      throw new Error('commercial_store_request_too_large');
    }
    const authorization: Record<string, string> = await this.account.authorizationHeaders(
      'POST', this.endpoint, body);
    const headers: Record<string, string> = CommercialStoreReferenceTransport.headers(authorization);
    const request: http.HttpRequest = http.createHttp();
    try {
      let response: http.HttpResponse;
      try {
        response = await request.request(this.endpoint, {
          method: http.RequestMethod.POST,
          extraData: body,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 15000,
          readTimeout: 15000,
          maxRedirects: 0,
          header: headers,
        });
      } catch (error) {
        throw new Error('commercial_store_request_failed');
      }
      if (Number(response.responseCode) !== 200 || typeof response.result !== 'string' ||
          response.result.length === 0 || response.result.length > 4096) {
        throw new Error('commercial_store_response_invalid');
      }
      const contentType: string | null = CommercialStoreReferenceTransport.header(
        response.header as Record<string, Object>, 'content-type');
      if (contentType === null || contentType.toLowerCase().split(';')[0].trim() !== 'application/json') {
        throw new Error('commercial_store_content_type_invalid');
      }
      return CommercialStoreReferenceTransport.decode(response.result);
    } finally {
      request.destroy();
    }
  }

  static decode(raw: string): AppGalleryStoreReceipt {
    const keys: string[] = [
      'contract', 'verified', 'changed', 'authenticatedServerTimeUnixSeconds',
    ];
    if (raw.length === 0 || raw.length > 4096 || keys.some((key: string): boolean =>
      CommercialStoreReferenceTransport.keyCount(raw, key) !== 1)) {
      throw new Error('commercial_store_response_ambiguous');
    }
    const value: StoreResponseWire = JSON.parse(raw) as StoreResponseWire;
    const actual: string[] = Object.keys(value).sort();
    if (actual.length !== keys.length || actual.some((key: string): boolean => !keys.includes(key)) ||
        value.contract !== 'SC-LICENSE-HTTP-v1' || value.verified !== true ||
        typeof value.changed !== 'boolean' ||
        !Number.isSafeInteger(value.authenticatedServerTimeUnixSeconds) ||
        value.authenticatedServerTimeUnixSeconds <= 0) {
      throw new Error('commercial_store_response_rejected');
    }
    return {
      verified: true,
      changed: value.changed,
      authenticatedServerTimeUnixSeconds: value.authenticatedServerTimeUnixSeconds,
    };
  }

  private static headers(authorization: Record<string, string>): Record<string, string> {
    const output: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Cache-Control': 'no-store',
    };
    let total: number = 0;
    const protectedNames: string[] = ['content-type', 'accept', 'cache-control', 'content-length', 'host'];
    for (const name of Object.keys(authorization)) {
      const value: string = authorization[name];
      const lower: string = name.toLowerCase();
      total += name.length + value.length;
      if (name.length === 0 || protectedNames.includes(lower) || total > 8192 ||
          /[\r\n]/.test(name) || /[\r\n]/.test(value)) {
        throw new Error('commercial_authentication_header_invalid');
      }
      output[name] = value;
    }
    if (Object.keys(output).length > 32) {
      throw new Error('commercial_authentication_header_invalid');
    }
    return output;
  }

  private static header(headers: Record<string, Object>, expected: string): string | null {
    for (const name of Object.keys(headers)) {
      if (name.toLowerCase() === expected && typeof headers[name] === 'string') {
        return headers[name] as string;
      }
    }
    return null;
  }

  private static keyCount(raw: string, key: string): number {
    const matches: RegExpMatchArray | null = raw.match(new RegExp('"' + key + '"\\s*:', 'g'));
    return matches === null ? 0 : matches.length;
  }

  private static validIdentifier(value: string, maximumBytes: number): boolean {
    return typeof value === 'string' && value.length > 0 && value.length <= maximumBytes &&
      !/[\u0000-\u001f\u007f]/.test(value);
  }
}
