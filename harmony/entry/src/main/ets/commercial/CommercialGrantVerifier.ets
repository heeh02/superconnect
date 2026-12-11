import util from '@ohos.util';
import sc from 'libsuperconnect.so';
import type { CommercialGrantVerification } from 'libsuperconnect.so';

export enum HarmonyCommercialRuntimeGrant {
  Supporter = 1,
  AllDevice = 2,
}

export interface HarmonyCommercialVerificationKey {
  keyId: string;
  publicKeySEC1: Uint8Array;
}

export interface HarmonyCommercialGrantConfiguration {
  issuer: string;
  audience: string;
  verificationKeys: HarmonyCommercialVerificationKey[];
}

export interface HarmonyVerifiedCommercialGrant {
  grant: HarmonyCommercialRuntimeGrant;
  offlineGrace: boolean;
  expiresAtUnixSeconds: number;
  offlineGraceUntilUnixSeconds: number;
  grantVersion: number;
}

interface LicenseHeader { alg: string; typ: string; kid: string; }

/** Strict header routing plus the canonical Rust SC-LICENSE verifier. */
export class CommercialGrantVerifier {
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  static verify(
    compactToken: string,
    configuration: HarmonyCommercialGrantConfiguration,
    deviceThumbprintSHA256: Uint8Array,
    nowUnixSeconds: number,
    lastTrustedServerUnixSeconds: number,
  ): HarmonyVerifiedCommercialGrant {
    if (compactToken.length === 0 || compactToken.length > 4096 ||
        !CommercialGrantVerifier.validIdentifier(configuration.issuer, 256) ||
        configuration.audience !== 'com.superconnect.harmony' ||
        deviceThumbprintSHA256.length !== 32 ||
        !CommercialGrantVerifier.safeTime(nowUnixSeconds) ||
        !CommercialGrantVerifier.safeTime(lastTrustedServerUnixSeconds)) {
      throw new Error('commercial_grant_input_invalid');
    }
    const keyId: string = CommercialGrantVerifier.keyId(compactToken);
    const matches: HarmonyCommercialVerificationKey[] = configuration.verificationKeys.filter(
      (value: HarmonyCommercialVerificationKey): boolean => value.keyId === keyId);
    if (matches.length !== 1 || matches[0].publicKeySEC1.length !== 65 ||
        matches[0].publicKeySEC1[0] !== 0x04) {
      throw new Error('commercial_grant_key_unknown');
    }
    const token: Uint8Array = CommercialGrantVerifier.encoder.encodeInto(compactToken);
    try {
      const result: CommercialGrantVerification = sc.commercialGrantVerify(
        token,
        matches[0].publicKeySEC1,
        configuration.issuer,
        configuration.audience,
        deviceThumbprintSHA256,
        nowUnixSeconds,
        lastTrustedServerUnixSeconds,
      );
      if (result.status !== 0 || (result.grant !== 1 && result.grant !== 2) ||
          (result.validity !== 1 && result.validity !== 2) ||
          !CommercialGrantVerifier.safeTime(result.expiresAtUnixSeconds) ||
          !CommercialGrantVerifier.safeTime(result.offlineGraceUntilUnixSeconds) ||
          !Number.isSafeInteger(result.grantVersion) || result.grantVersion <= 0) {
        throw new Error('commercial_grant_rejected');
      }
      return {
        grant: result.grant === 1 ? HarmonyCommercialRuntimeGrant.Supporter :
          HarmonyCommercialRuntimeGrant.AllDevice,
        offlineGrace: result.validity === 2,
        expiresAtUnixSeconds: result.expiresAtUnixSeconds,
        offlineGraceUntilUnixSeconds: result.offlineGraceUntilUnixSeconds,
        grantVersion: result.grantVersion,
      };
    } finally {
      token.fill(0);
    }
  }

  private static keyId(token: string): string {
    const segments: string[] = token.split('.');
    if (segments.length !== 3 || segments.some((value: string): boolean =>
      value.length === 0 || value.includes('='))) {
      throw new Error('commercial_grant_format_invalid');
    }
    let headerBytes: Uint8Array | null = null;
    try {
      headerBytes = CommercialGrantVerifier.base64.decodeSync(
        segments[0], util.Type.BASIC_URL_SAFE);
      if (headerBytes.length === 0 || headerBytes.length > 1024) {
        throw new Error('commercial_grant_header_invalid');
      }
      const raw: string = CommercialGrantVerifier.decoder.decodeToString(headerBytes);
      const keys: string[] = ['alg', 'typ', 'kid'];
      if (keys.some((key: string): boolean => CommercialGrantVerifier.keyCount(raw, key) !== 1)) {
        throw new Error('commercial_grant_header_ambiguous');
      }
      const header: LicenseHeader = JSON.parse(raw) as LicenseHeader;
      const actual: string[] = Object.keys(header);
      if (actual.length !== 3 || actual.some((key: string): boolean => !keys.includes(key)) ||
          header.alg !== 'ES256' || header.typ !== 'SC-LICENSE-v1' ||
          !CommercialGrantVerifier.validIdentifier(header.kid, 128)) {
        throw new Error('commercial_grant_header_rejected');
      }
      return header.kid;
    } finally {
      headerBytes?.fill(0);
    }
  }

  private static keyCount(raw: string, key: string): number {
    const matches: RegExpMatchArray | null = raw.match(new RegExp('"' + key + '"\\s*:', 'g'));
    return matches === null ? 0 : matches.length;
  }

  private static safeTime(value: number): boolean {
    return Number.isSafeInteger(value) && value >= 0;
  }

  private static validIdentifier(value: string, maximumBytes: number): boolean {
    return value.length > 0 && value.length <= maximumBytes && !/[\u0000-\u001f\u007f]/.test(value);
  }
}
