import { http } from '@kit.NetworkKit';
import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';

export interface HarmonyCommercialLicenseTransport {
  requestChallenge(body: string): Promise<string>;
  submitEnrollment(body: string): Promise<string>;
  submitRefresh(body: string): Promise<string>;
}

/** Authenticated HTTPS effect for challenge, enrollment and grant refresh. */
export class CommercialLicenseTransport implements HarmonyCommercialLicenseTransport {
  private readonly origin: string;
  private readonly account: HarmonyCommercialAccountSession;

  constructor(refreshEndpoint: string, account: HarmonyCommercialAccountSession) {
    const match: RegExpMatchArray | null = refreshEndpoint.match(
      /^(https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?)\/v1\/grants\/refresh$/);
    if (match === null || refreshEndpoint.includes('@') || refreshEndpoint.includes('..')) {
      throw new Error('commercial_license_endpoint_invalid');
    }
    this.origin = match[1];
    this.account = account;
  }

  requestChallenge(body: string): Promise<string> {
    return this.post('/v1/device/challenge', body, 1024, 4096);
  }

  submitEnrollment(body: string): Promise<string> {
    return this.post('/v1/device/enroll', body, 4096, 8192);
  }

  submitRefresh(body: string): Promise<string> {
    return this.post('/v1/grants/refresh', body, 4096, 8192);
  }

  private async post(
    path: string,
    body: string,
    maximumRequestBytes: number,
    maximumResponseBytes: number,
  ): Promise<string> {
    if (body.length === 0 || body.length > maximumRequestBytes) {
      throw new Error('commercial_license_request_invalid');
    }
    const endpoint: string = this.origin + path;
    const authorization: Record<string, string> = await this.account.authorizationHeaders(
      'POST', endpoint, body);
    const headers: Record<string, string> = CommercialLicenseTransport.headers(authorization);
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
          header: headers,
        });
      } catch (error) {
        throw new Error('commercial_license_request_failed');
      }
      if (Number(response.responseCode) !== 200 || typeof response.result !== 'string' ||
          response.result.length === 0 || response.result.length > maximumResponseBytes) {
        throw new Error('commercial_license_response_invalid');
      }
      const contentType: string | null = CommercialLicenseTransport.header(
        response.header as Record<string, Object>, 'content-type');
      if (contentType === null || contentType.toLowerCase().split(';')[0].trim() !== 'application/json') {
        throw new Error('commercial_license_content_type_invalid');
      }
      return response.result;
    } finally {
      request.destroy();
    }
  }

  private static headers(authorization: Record<string, string>): Record<string, string> {
    const output: Record<string, string> = {
      'Content-Type': 'application/json', 'Accept': 'application/json', 'Cache-Control': 'no-store',
    };
    const protectedNames: string[] = ['content-type', 'accept', 'cache-control', 'content-length', 'host'];
    let total: number = 0;
    for (const name of Object.keys(authorization)) {
      const value: string = authorization[name];
      total += name.length + value.length;
      if (name.length === 0 || protectedNames.includes(name.toLowerCase()) || total > 8192 ||
          /[\r\n]/.test(name) || /[\r\n]/.test(value)) {
        throw new Error('commercial_license_auth_header_invalid');
      }
      output[name] = value;
    }
    if (Object.keys(output).length > 32) { throw new Error('commercial_license_auth_header_invalid'); }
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
}
