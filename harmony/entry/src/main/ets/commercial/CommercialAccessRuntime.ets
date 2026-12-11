import util from '@ohos.util';
import {
  AssetCommercialGrantCache,
} from './CommercialGrantCache';
import type {
  HarmonyCachedCommercialGrant,
  HarmonyCommercialGrantCache,
} from './CommercialGrantCache';
import {
  HuksCommercialDeviceKey,
} from './CommercialDeviceKey';
import type {
  HarmonyCommercialDeviceIdentity,
  HarmonyCommercialDeviceKey,
} from './CommercialDeviceKey';
import {
  CommercialGrantVerifier,
} from './CommercialGrantVerifier';
import type {
  HarmonyCommercialGrantConfiguration,
  HarmonyVerifiedCommercialGrant,
} from './CommercialGrantVerifier';
import { AssetCommercialDeletionFence } from './CommercialDeletionFence';
import type { HarmonyCommercialDeletionFence } from './CommercialDeletionFence';

/** Composition-root grant owner. Store state never enters this API. */
export class HarmonyCommercialAccessRuntime {
  private readonly configuration: HarmonyCommercialGrantConfiguration | null;
  private readonly key: HarmonyCommercialDeviceKey;
  private readonly cache: HarmonyCommercialGrantCache;
  private readonly deletionFence: HarmonyCommercialDeletionFence;
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();

  constructor(
    configuration: HarmonyCommercialGrantConfiguration | null,
    key: HarmonyCommercialDeviceKey = new HuksCommercialDeviceKey(),
    cache: HarmonyCommercialGrantCache = new AssetCommercialGrantCache(),
    deletionFence: HarmonyCommercialDeletionFence = new AssetCommercialDeletionFence(),
  ) {
    this.configuration = configuration;
    this.key = key;
    this.cache = cache;
    this.deletionFence = deletionFence;
  }

  async restoreCachedGrant(nowUnixSeconds: number): Promise<HarmonyVerifiedCommercialGrant | null> {
    if (this.configuration === null || !Number.isSafeInteger(nowUnixSeconds) || nowUnixSeconds <= 0) {
      return null;
    }
    let record: HarmonyCachedCommercialGrant | null = null;
    try {
      if (await this.deletionFence.isSet()) { return null; }
      const identity: HarmonyCommercialDeviceIdentity = await this.key.loadOrCreate();
      record = await this.cache.load();
      if (record === null) { return null; }
      if (!HarmonyCommercialAccessRuntime.equal(
        record.deviceThumbprintSHA256, identity.thumbprintSHA256)) {
        await this.cache.remove();
        return null;
      }
      const compact: string = HarmonyCommercialAccessRuntime.decoder.decodeToString(record.token);
      return CommercialGrantVerifier.verify(
        compact,
        this.configuration,
        identity.thumbprintSHA256,
        nowUnixSeconds,
        record.lastTrustedServerUnixSeconds,
      );
    } catch (error) {
      try { await this.cache.remove(); } catch (removeError) {}
      return null;
    } finally {
      record?.token.fill(0);
      record?.deviceThumbprintSHA256.fill(0);
    }
  }

  async acceptAuthenticatedServerGrant(
    compactToken: string,
    authenticatedServerTimeUnixSeconds: number,
    nowUnixSeconds: number,
  ): Promise<HarmonyVerifiedCommercialGrant> {
    if (this.configuration === null || compactToken.length === 0 || compactToken.length > 4096 ||
        !Number.isSafeInteger(authenticatedServerTimeUnixSeconds) ||
        authenticatedServerTimeUnixSeconds <= 0 || !Number.isSafeInteger(nowUnixSeconds) ||
        nowUnixSeconds <= 0) {
      throw new Error('commercial_server_grant_input_invalid');
    }
    const identity: HarmonyCommercialDeviceIdentity = await this.key.loadOrCreate();
    let previous: HarmonyCachedCommercialGrant | null = await this.cache.load();
    let token: Uint8Array | null = null;
    try {
      if (previous !== null && !HarmonyCommercialAccessRuntime.equal(
        previous.deviceThumbprintSHA256, identity.thumbprintSHA256)) {
        await this.cache.remove();
        throw new Error('commercial_server_grant_device_mismatch');
      }
      const trusted: number = Math.max(
        authenticatedServerTimeUnixSeconds,
        previous?.lastTrustedServerUnixSeconds ?? 0,
      );
      const verified: HarmonyVerifiedCommercialGrant = CommercialGrantVerifier.verify(
        compactToken, this.configuration, identity.thumbprintSHA256, nowUnixSeconds, trusted);
      token = HarmonyCommercialAccessRuntime.encoder.encodeInto(compactToken);
      await this.cache.store({
        token: token,
        deviceThumbprintSHA256: identity.thumbprintSHA256,
        lastTrustedServerUnixSeconds: trusted,
      });
      await this.deletionFence.clear();
      return verified;
    } catch (error) {
      try { await this.cache.remove(); } catch (removeError) {}
      throw new Error('commercial_server_grant_rejected');
    } finally {
      previous?.token.fill(0);
      previous?.deviceThumbprintSHA256.fill(0);
      token?.fill(0);
    }
  }

  async revoke(): Promise<void> {
    try { await this.cache.remove(); } catch (error) {
      throw new Error('commercial_grant_revoke_failed');
    }
  }

  async markAccountDeleted(): Promise<void> {
    await this.deletionFence.set();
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
