import { http } from '@kit.NetworkKit';
import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';

/** Authenticated effect for the canonical account deletion operation. */
export class HarmonyCommercialAccountDeletionTransport {
  private readonly endpoint: string;
  private readonly account: HarmonyCommercialAccountSession;

  constructor(endpoint: string, account: HarmonyCommercialAccountSession) {
    if (!HarmonyCommercialAccountDeletionTransport.validEndpoint(endpoint)) {
      throw new Error('commercial_account_deletion_endpoint_invalid');
    }
    this.endpoint = endpoint;
    this.account = account;
  }

  async deleteAccount(): Promise<void> {
    const body: string = '{"confirm":true}';
    const authorization: Record<string, string> = await this.account.authorizationHeaders(
      'POST', this.endpoint, body);
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Cache-Control': 'no-store',
    };
    for (const name of Object.keys(authorization)) {
      headers[name] = authorization[name];
    }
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
        throw new Error('commercial_account_deletion_request_failed');
      }
      if (Number(response.responseCode) !== 204 || typeof response.result !== 'string' ||
          response.result.length !== 0) {
        throw new Error('commercial_account_deletion_rejected');
      }
    } finally {
      request.destroy();
    }
  }

  private static validEndpoint(value: string): boolean {
    const path: string = '/v1/account/delete';
    if (!value.startsWith('https://') || !value.endsWith(path) || value.includes('@') ||
        value.includes('..') || value.includes('?') || value.includes('#')) {
      return false;
    }
    const origin: string = value.slice(0, value.length - path.length);
    return /^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(origin);
  }
}
