import type {
  HarmonyCommercialDeviceIdentity,
  HarmonyCommercialDeviceKey,
} from './CommercialDeviceKey';
import util from '@ohos.util';

export enum HarmonyDeviceProofOperation {
  Enroll = 1,
  Refresh = 2,
}

export interface HarmonyDeviceProofChallenge {
  challengeId: string;
  operation: HarmonyDeviceProofOperation;
  audience: string;
  nonce: Uint8Array;
  expiresAtUnixSeconds: number;
}

export interface HarmonyDeviceProofSubmission {
  challengeId: string;
  publicKeySEC1: Uint8Array;
  signatureDER: Uint8Array;
  deviceThumbprintSHA256: Uint8Array;
}

/** Canonical SC-DEVICE-PROOF-v1 message builder; the private-key effect remains inside HUKS. */
export class CommercialDeviceProof {
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();
  private static readonly domain: Uint8Array = new Uint8Array([
    0x53, 0x43, 0x2d, 0x44, 0x45, 0x56, 0x49, 0x43, 0x45, 0x2d, 0x50, 0x52, 0x4f, 0x4f, 0x46, 0x2d, 0x76, 0x31,
  ]);

  static async create(
    challenge: HarmonyDeviceProofChallenge,
    key: HarmonyCommercialDeviceKey,
  ): Promise<HarmonyDeviceProofSubmission> {
    const identity: HarmonyCommercialDeviceIdentity = await key.loadOrCreate();
    const message: Uint8Array = CommercialDeviceProof.message(challenge, identity.publicKeySEC1);
    try {
      const signature: Uint8Array = await key.sign(message);
      if (signature.length < 8 || signature.length > 80 || signature[0] !== 0x30) {
        throw new Error('commercial_device_proof_signature_invalid');
      }
      return {
        challengeId: challenge.challengeId,
        publicKeySEC1: identity.publicKeySEC1,
        signatureDER: signature,
        deviceThumbprintSHA256: identity.thumbprintSHA256,
      };
    } finally {
      message.fill(0);
    }
  }

  static message(challenge: HarmonyDeviceProofChallenge, publicKeySEC1: Uint8Array): Uint8Array {
    const audience: Uint8Array = CommercialDeviceProof.utf8(challenge.audience, 128);
    const challengeId: Uint8Array = CommercialDeviceProof.utf8(challenge.challengeId, 128);
    if ((challenge.operation !== HarmonyDeviceProofOperation.Enroll &&
         challenge.operation !== HarmonyDeviceProofOperation.Refresh) ||
        challenge.nonce.length !== 32 ||
        challenge.nonce.every((value: number): boolean => value === 0) ||
        !Number.isSafeInteger(challenge.expiresAtUnixSeconds) ||
        challenge.expiresAtUnixSeconds <= 0 || publicKeySEC1.length !== 65 ||
        publicKeySEC1[0] !== 0x04) {
      throw new Error('commercial_device_proof_input_invalid');
    }
    const length: number = CommercialDeviceProof.domain.length + 2 + 2 + audience.length +
      2 + challengeId.length + 32 + 8 + 65;
    const output: Uint8Array = new Uint8Array(length);
    let offset: number = 0;
    output.set(CommercialDeviceProof.domain, offset); offset += CommercialDeviceProof.domain.length;
    output[offset++] = 0;
    output[offset++] = challenge.operation;
    offset = CommercialDeviceProof.writeU16(output, offset, audience.length);
    output.set(audience, offset); offset += audience.length;
    offset = CommercialDeviceProof.writeU16(output, offset, challengeId.length);
    output.set(challengeId, offset); offset += challengeId.length;
    output.set(challenge.nonce, offset); offset += 32;
    offset = CommercialDeviceProof.writeU64(output, offset, challenge.expiresAtUnixSeconds);
    output.set(publicKeySEC1, offset);
    audience.fill(0); challengeId.fill(0);
    return output;
  }

  private static utf8(value: string, maximum: number): Uint8Array {
    if (value.length === 0 || value.length > maximum || /[\u0000-\u001f\u007f]/.test(value)) {
      throw new Error('commercial_device_proof_identifier_invalid');
    }
    return CommercialDeviceProof.encoder.encodeInto(value);
  }

  private static writeU16(output: Uint8Array, offset: number, value: number): number {
    output[offset] = (value >>> 8) & 0xff;
    output[offset + 1] = value & 0xff;
    return offset + 2;
  }

  private static writeU64(output: Uint8Array, offset: number, value: number): number {
    let remaining: number = value;
    for (let index: number = 7; index >= 0; index -= 1) {
      output[offset + index] = remaining % 256;
      remaining = Math.floor(remaining / 256);
    }
    return offset + 8;
  }
}
