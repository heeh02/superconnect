import { HarmonyCommercialAccessRuntime } from './CommercialAccessRuntime';
import type { HarmonyCommercialDeviceKey } from './CommercialDeviceKey';
import {
  CommercialDeviceProof,
} from './CommercialDeviceProof';
import type {
  HarmonyDeviceProofChallenge,
  HarmonyDeviceProofSubmission,
} from './CommercialDeviceProof';
import type { HarmonyVerifiedCommercialGrant } from './CommercialGrantVerifier';
import {
  CommercialLicenseServiceWire,
  HarmonyLicenseOperation,
} from './CommercialLicenseServiceWire';
import type {
  HarmonyEnrollmentReceipt,
  HarmonyGrantResponse,
} from './CommercialLicenseServiceWire';
import type { HarmonyCommercialLicenseTransport } from './CommercialLicenseTransport';

/** One-time challenge owner. Every enroll/refresh obtains and consumes a fresh server challenge. */
export class CommercialLicenseExchange {
  private readonly runtime: HarmonyCommercialAccessRuntime;
  private readonly key: HarmonyCommercialDeviceKey;
  private readonly transport: HarmonyCommercialLicenseTransport;
  private readonly audience: string;

  constructor(
    runtime: HarmonyCommercialAccessRuntime,
    key: HarmonyCommercialDeviceKey,
    transport: HarmonyCommercialLicenseTransport,
    audience: string,
  ) {
    if (audience !== 'com.superconnect.harmony') {
      throw new Error('commercial_license_exchange_audience_invalid');
    }
    this.runtime = runtime;
    this.key = key;
    this.transport = transport;
    this.audience = audience;
  }

  async enroll(): Promise<HarmonyEnrollmentReceipt> {
    const proof: HarmonyDeviceProofSubmission = await this.proof(HarmonyLicenseOperation.Enroll);
    try {
      const raw: string = await this.transport.submitEnrollment(
        CommercialLicenseServiceWire.proofRequest(proof));
      const receipt: HarmonyEnrollmentReceipt = CommercialLicenseServiceWire.enrollment(raw);
      if (!CommercialLicenseExchange.equal(
        receipt.deviceThumbprintSHA256, proof.deviceThumbprintSHA256)) {
        receipt.deviceThumbprintSHA256.fill(0);
        throw new Error('commercial_license_enrollment_binding_invalid');
      }
      return receipt;
    } finally {
      proof.signatureDER.fill(0);
      proof.deviceThumbprintSHA256.fill(0);
    }
  }

  async refresh(nowUnixSeconds: number): Promise<HarmonyVerifiedCommercialGrant> {
    const proof: HarmonyDeviceProofSubmission = await this.proof(HarmonyLicenseOperation.Refresh);
    try {
      const raw: string = await this.transport.submitRefresh(
        CommercialLicenseServiceWire.proofRequest(proof));
      const response: HarmonyGrantResponse = CommercialLicenseServiceWire.grant(raw);
      return await this.runtime.acceptAuthenticatedServerGrant(
        response.compactToken,
        response.authenticatedServerTimeUnixSeconds,
        nowUnixSeconds,
      );
    } finally {
      proof.signatureDER.fill(0);
      proof.deviceThumbprintSHA256.fill(0);
    }
  }

  private async proof(operation: HarmonyLicenseOperation): Promise<HarmonyDeviceProofSubmission> {
    const body: string = CommercialLicenseServiceWire.challengeRequest(operation, this.audience);
    const response: string = await this.transport.requestChallenge(body);
    const challenge: HarmonyDeviceProofChallenge = CommercialLicenseServiceWire.challenge(
      response, operation, this.audience);
    try {
      return await CommercialDeviceProof.create(challenge, this.key);
    } finally {
      challenge.nonce.fill(0);
    }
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
