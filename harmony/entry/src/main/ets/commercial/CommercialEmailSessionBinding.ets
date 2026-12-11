import util from '@ohos.util';

interface EmailSessionPayloadWire {
  contract: string;
  subject: string;
  issuedAtUnixSeconds: number;
  expiresAtUnixSeconds: number;
  nonceBase64URL: string;
}

/**
 * Extracts the opaque subject only as an AppGallery applicationUserName binding hint.
 * The client cannot verify the emailv1 HMAC. Every Store/license request still sends the complete
 * Bearer token, and the service is the sole authority that authenticates its signature and subject.
 */
export class CommercialEmailSessionBinding {
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  static applicationUserName(sessionToken: string, expectedExpiresAtUnixSeconds: number): string {
    if (sessionToken.length === 0 || sessionToken.length > 2048 ||
        !Number.isSafeInteger(expectedExpiresAtUnixSeconds) || expectedExpiresAtUnixSeconds <= 0) {
      throw new Error('commercial_email_binding_input_invalid');
    }
    const segments: string[] = sessionToken.split('.');
    if (segments.length !== 3 || segments[0] !== 'emailv1') {
      throw new Error('commercial_email_binding_format_invalid');
    }
    let payloadBytes: Uint8Array | null = null;
    let signatureBytes: Uint8Array | null = null;
    let nonceBytes: Uint8Array | null = null;
    try {
      payloadBytes = CommercialEmailSessionBinding.decode(segments[1], 1024);
      signatureBytes = CommercialEmailSessionBinding.decode(segments[2], 32, 32);
      const raw: string = CommercialEmailSessionBinding.decoder.decodeToString(payloadBytes);
      const canonical: Uint8Array = CommercialEmailSessionBinding.encoder.encodeInto(raw);
      try {
        if (!CommercialEmailSessionBinding.equal(payloadBytes, canonical)) {
          throw new Error('commercial_email_binding_utf8_invalid');
        }
      } finally {
        canonical.fill(0);
      }
      const keys: string[] = [
        'contract', 'subject', 'issuedAtUnixSeconds', 'expiresAtUnixSeconds', 'nonceBase64URL',
      ];
      if (raw.includes('\\') || keys.some((key: string): boolean =>
        CommercialEmailSessionBinding.keyCount(raw, key) !== 1)) {
        throw new Error('commercial_email_binding_json_ambiguous');
      }
      let payload: EmailSessionPayloadWire;
      try { payload = JSON.parse(raw) as EmailSessionPayloadWire; }
      catch (error) { throw new Error('commercial_email_binding_json_invalid'); }
      if (payload === null || typeof payload !== 'object' || Array.isArray(payload) ||
          Object.keys(payload).length !== keys.length ||
          Object.keys(payload).some((key: string): boolean => !keys.includes(key)) ||
          payload.contract !== 'SC-EMAIL-ACTIVATION-v1' ||
          !/^email_[A-Za-z0-9_-]{43}$/.test(payload.subject) ||
          !Number.isSafeInteger(payload.issuedAtUnixSeconds) || payload.issuedAtUnixSeconds <= 0 ||
          payload.expiresAtUnixSeconds !== expectedExpiresAtUnixSeconds ||
          payload.expiresAtUnixSeconds - payload.issuedAtUnixSeconds !== 900) {
        throw new Error('commercial_email_binding_payload_invalid');
      }
      nonceBytes = CommercialEmailSessionBinding.decode(payload.nonceBase64URL, 16, 16);
      return payload.subject;
    } finally {
      payloadBytes?.fill(0);
      signatureBytes?.fill(0);
      nonceBytes?.fill(0);
    }
  }

  private static decode(value: string, maximum: number, exact: number = 0): Uint8Array {
    if (value.length === 0 || value.length > maximum * 2 || value.includes('=') ||
        !/^[A-Za-z0-9_-]+$/.test(value)) {
      throw new Error('commercial_email_binding_base64_invalid');
    }
    const decoded: Uint8Array = CommercialEmailSessionBinding.base64.decodeSync(
      value, util.Type.BASIC_URL_SAFE);
    if (decoded.length > maximum || (exact !== 0 && decoded.length !== exact) ||
        CommercialEmailSessionBinding.encode(decoded) !== value) {
      decoded.fill(0);
      throw new Error('commercial_email_binding_base64_invalid');
    }
    return decoded;
  }

  private static encode(value: Uint8Array): string {
    return CommercialEmailSessionBinding.base64.encodeToStringSync(
      value, util.Type.BASIC_URL_SAFE).replaceAll('=', '');
  }

  private static keyCount(raw: string, key: string): number {
    const matches: RegExpMatchArray | null = raw.match(new RegExp('"' + key + '"\\s*:', 'g'));
    return matches === null ? 0 : matches.length;
  }

  private static equal(left: Uint8Array, right: Uint8Array): boolean {
    if (left.length !== right.length) { return false; }
    let difference: number = 0;
    for (let index: number = 0; index < left.length; index += 1) {
      difference |= left[index] ^ right[index];
    }
    return difference === 0;
  }
}
