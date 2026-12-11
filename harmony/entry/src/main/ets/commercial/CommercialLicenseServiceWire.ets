import util from '@ohos.util';
import {
  HarmonyDeviceProofOperation,
} from './CommercialDeviceProof';
import type {
  HarmonyDeviceProofChallenge,
  HarmonyDeviceProofSubmission,
} from './CommercialDeviceProof';

export enum HarmonyLicenseOperation {
  Enroll = 'enroll',
  Refresh = 'refresh',
}

export interface HarmonyEnrollmentReceipt {
  deviceThumbprintSHA256: Uint8Array;
  changed: boolean;
  authenticatedServerTimeUnixSeconds: number;
}

export interface HarmonyGrantResponse {
  compactToken: string;
  authenticatedServerTimeUnixSeconds: number;
}

interface ChallengeWire {
  contract: string;
  operation: string;
  audience: string;
  challengeId: string;
  nonceBase64URL: string;
  expiresAtUnixSeconds: number;
  authenticatedServerTimeUnixSeconds: number;
}

interface EnrollmentWire {
  contract: string;
  deviceKeyThumbprintBase64URL: string;
  changed: boolean;
  authenticatedServerTimeUnixSeconds: number;
}

interface GrantWire {
  contract: string;
  token: string;
  authenticatedServerTimeUnixSeconds: number;
}

/** Strict flat JSON codec for the account-free SC-LICENSE-HTTP-v1 application DTOs. */
export class CommercialLicenseServiceWire {
  private static readonly contract: string = 'SC-LICENSE-HTTP-v1';
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  static challengeRequest(operation: HarmonyLicenseOperation, audience: string): string {
    if (audience !== 'com.superconnect.harmony') {
      throw new Error('commercial_license_audience_invalid');
    }
    return JSON.stringify({ operation: operation, audience: audience });
  }

  static challenge(
    raw: string,
    expectedOperation: HarmonyLicenseOperation,
    expectedAudience: string,
  ): HarmonyDeviceProofChallenge {
    const keys: string[] = [
      'contract', 'operation', 'audience', 'challengeId', 'nonceBase64URL',
      'expiresAtUnixSeconds', 'authenticatedServerTimeUnixSeconds',
    ];
    const value: ChallengeWire = CommercialLicenseServiceWire.exact<ChallengeWire>(raw, 4096, keys);
    if (value.contract !== CommercialLicenseServiceWire.contract ||
        value.operation !== expectedOperation || value.audience !== expectedAudience ||
        expectedAudience !== 'com.superconnect.harmony' ||
        !CommercialLicenseServiceWire.identifier(value.challengeId, 128)) {
      throw new Error('commercial_license_challenge_binding_invalid');
    }
    const nonce: Uint8Array = CommercialLicenseServiceWire.decode(value.nonceBase64URL, 32, 32);
    if (nonce.every((byte: number): boolean => byte === 0) ||
        !CommercialLicenseServiceWire.time(value.authenticatedServerTimeUnixSeconds) ||
        !CommercialLicenseServiceWire.time(value.expiresAtUnixSeconds) ||
        value.expiresAtUnixSeconds <= value.authenticatedServerTimeUnixSeconds ||
        value.expiresAtUnixSeconds - value.authenticatedServerTimeUnixSeconds > 300) {
      nonce.fill(0);
      throw new Error('commercial_license_challenge_time_invalid');
    }
    return {
      challengeId: value.challengeId,
      operation: expectedOperation === HarmonyLicenseOperation.Enroll ?
        HarmonyDeviceProofOperation.Enroll : HarmonyDeviceProofOperation.Refresh,
      audience: expectedAudience,
      nonce: nonce,
      expiresAtUnixSeconds: value.expiresAtUnixSeconds,
    };
  }

  static proofRequest(proof: HarmonyDeviceProofSubmission): string {
    if (!CommercialLicenseServiceWire.identifier(proof.challengeId, 128) ||
        proof.publicKeySEC1.length !== 65 || proof.publicKeySEC1[0] !== 0x04 ||
        proof.signatureDER.length < 8 || proof.signatureDER.length > 80 ||
        proof.signatureDER[0] !== 0x30) {
      throw new Error('commercial_license_proof_invalid');
    }
    return JSON.stringify({
      challengeId: proof.challengeId,
      publicKeySEC1Base64URL: CommercialLicenseServiceWire.encode(proof.publicKeySEC1),
      signatureDERBase64URL: CommercialLicenseServiceWire.encode(proof.signatureDER),
    });
  }

  static enrollment(raw: string): HarmonyEnrollmentReceipt {
    const keys: string[] = [
      'contract', 'deviceKeyThumbprintBase64URL', 'changed',
      'authenticatedServerTimeUnixSeconds',
    ];
    const value: EnrollmentWire = CommercialLicenseServiceWire.exact<EnrollmentWire>(raw, 8192, keys);
    if (value.contract !== CommercialLicenseServiceWire.contract || typeof value.changed !== 'boolean' ||
        !CommercialLicenseServiceWire.time(value.authenticatedServerTimeUnixSeconds)) {
      throw new Error('commercial_license_enrollment_invalid');
    }
    return {
      deviceThumbprintSHA256: CommercialLicenseServiceWire.decode(
        value.deviceKeyThumbprintBase64URL, 32, 32),
      changed: value.changed,
      authenticatedServerTimeUnixSeconds: value.authenticatedServerTimeUnixSeconds,
    };
  }

  static grant(raw: string): HarmonyGrantResponse {
    const keys: string[] = ['contract', 'token', 'authenticatedServerTimeUnixSeconds'];
    const value: GrantWire = CommercialLicenseServiceWire.exact<GrantWire>(raw, 8192, keys);
    if (value.contract !== CommercialLicenseServiceWire.contract ||
        !CommercialLicenseServiceWire.identifier(value.token, 4096) ||
        /\s/.test(value.token) || !CommercialLicenseServiceWire.time(
          value.authenticatedServerTimeUnixSeconds)) {
      throw new Error('commercial_license_grant_invalid');
    }
    return {
      compactToken: value.token,
      authenticatedServerTimeUnixSeconds: value.authenticatedServerTimeUnixSeconds,
    };
  }

  private static exact<T>(raw: string, maximum: number, keys: string[]): T {
    if (raw.length === 0 || raw.length > maximum || keys.some((key: string): boolean =>
      CommercialLicenseServiceWire.keyCount(raw, key) !== 1)) {
      throw new Error('commercial_license_json_ambiguous');
    }
    const value: T = JSON.parse(raw) as T;
    const actual: string[] = Object.keys(value as Object);
    if (actual.length !== keys.length || actual.some((key: string): boolean => !keys.includes(key))) {
      throw new Error('commercial_license_json_shape_invalid');
    }
    return value;
  }

  private static keyCount(raw: string, key: string): number {
    const matches: RegExpMatchArray | null = raw.match(new RegExp('"' + key + '"\\s*:', 'g'));
    return matches === null ? 0 : matches.length;
  }

  private static encode(value: Uint8Array): string {
    return CommercialLicenseServiceWire.base64.encodeToStringSync(value, util.Type.BASIC_URL_SAFE)
      .replaceAll('=', '');
  }

  private static decode(value: string, maximum: number, exact: number = 0): Uint8Array {
    if (value.length === 0 || value.length > maximum * 2 || value.includes('=')) {
      throw new Error('commercial_license_base64_invalid');
    }
    const output: Uint8Array = CommercialLicenseServiceWire.base64.decodeSync(
      value, util.Type.BASIC_URL_SAFE);
    if (output.length > maximum || (exact !== 0 && output.length !== exact) ||
        CommercialLicenseServiceWire.encode(output) !== value) {
      output.fill(0);
      throw new Error('commercial_license_base64_invalid');
    }
    return output;
  }

  private static identifier(value: string, maximum: number): boolean {
    return typeof value === 'string' && value.length > 0 && value.length <= maximum &&
      !/[\u0000-\u001f\u007f]/.test(value);
  }

  private static time(value: number): boolean {
    return Number.isSafeInteger(value) && value > 0;
  }
}
