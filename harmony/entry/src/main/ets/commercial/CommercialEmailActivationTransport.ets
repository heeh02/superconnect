import { http } from '@kit.NetworkKit';
import type { CommercialEmailActivationTransport } from './CommercialEmailActivation';

/** HTTPS effect for SC-EMAIL-ACTIVATION-v1. It has no casting or grant authority. */
export class HarmonyCommercialEmailActivationTransport implements CommercialEmailActivationTransport {
  private readonly codeEndpoint: string;
  private readonly sessionEndpoint: string;

  constructor(codeEndpoint: string, sessionEndpoint: string) {
    if (!HarmonyCommercialEmailActivationTransport.validEndpoint(
      codeEndpoint, '/v1/account/email/code') ||
        !HarmonyCommercialEmailActivationTransport.validEndpoint(
          sessionEndpoint, '/v1/account/email/session')) {
      throw new Error('commercial_email_endpoint_invalid');
    }
    const codeOrigin: string = codeEndpoint.slice(0, codeEndpoint.length - '/v1/account/email/code'.length);
    const sessionOrigin: string = sessionEndpoint.slice(0, sessionEndpoint.length - '/v1/account/email/session'.length);
    if (codeOrigin !== sessionOrigin) { throw new Error('commercial_email_endpoint_origin_mismatch'); }
    this.codeEndpoint = codeEndpoint;
    this.sessionEndpoint = sessionEndpoint;
  }

  requestCode(body: string): Promise<string> {
    return this.post(this.codeEndpoint, body, 202, 1024);
  }

  verifyCode(body: string): Promise<string> {
    // The envelope may carry the contract's maximum 2048-byte opaque session token.
    return this.post(this.sessionEndpoint, body, 200, 4096);
  }

  private async post(endpoint: string, body: string, expectedStatus: number,
                     maximumResponseBytes: number): Promise<string> {
    if (body.length === 0 || body.length > 1024) {
      throw new Error('commercial_email_request_invalid');
    }
    const request: http.HttpRequest = http.createHttp();
    try {
      let response: http.HttpResponse;
      try {
        response = await request.request(endpoint, {
          method: http.RequestMethod.POST,
          extraData: body,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 15000,
          readTimeout: 15000,
          maxRedirects: 0,
          header: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'Cache-Control': 'no-store',
          },
        });
      } catch (error) {
        throw new Error('commercial_email_request_failed');
      }
      if (Number(response.responseCode) !== expectedStatus || typeof response.result !== 'string' ||
          response.result.length === 0 || response.result.length > maximumResponseBytes) {
        throw new Error('commercial_email_response_invalid');
      }
      const contentType: string | null = HarmonyCommercialEmailActivationTransport.header(
        response.header as Record<string, Object>, 'content-type');
      if (contentType === null || contentType.toLowerCase().split(';')[0].trim() !== 'application/json') {
        throw new Error('commercial_email_content_type_invalid');
      }
      return response.result;
    } finally {
      request.destroy();
    }
  }

  private static validEndpoint(value: string, path: string): boolean {
    const prefix: string = 'https://';
    if (!value.startsWith(prefix) || !value.endsWith(path) || value.includes('@') ||
        value.includes('..') || value.includes('?') || value.includes('#')) { return false; }
    const origin: string = value.slice(0, value.length - path.length);
    return /^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(origin);
  }

  private static header(headers: Record<string, Object>, expected: string): string | null {
    for (const name of Object.keys(headers)) {
      if (name.toLowerCase() === expected && typeof headers[name] === 'string') {
        return headers[name] as string;
      }
    }
    return null;
  }
}
