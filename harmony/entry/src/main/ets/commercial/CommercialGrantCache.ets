import { BusinessError } from '@ohos.base';
import asset from '@ohos.security.asset';
import util from '@ohos.util';

export interface HarmonyCachedCommercialGrant {
  token: Uint8Array;
  deviceThumbprintSHA256: Uint8Array;
  lastTrustedServerUnixSeconds: number;
}

export interface HarmonyCommercialGrantCache {
  load(): Promise<HarmonyCachedCommercialGrant | null>;
  store(record: HarmonyCachedCommercialGrant): Promise<void>;
  remove(): Promise<void>;
}

interface CachedGrantWire {
  contract: string;
  tokenBase64URL: string;
  deviceThumbprintBase64URL: string;
  lastTrustedServerUnixSeconds: number;
}

/** Asset Store persists one device-bound token; the StoreKit/AppGallery result is never cached here. */
export class AssetCommercialGrantCache implements HarmonyCommercialGrantCache {
  private static readonly alias: Uint8Array = new util.TextEncoder().encodeInto(
    'com.superconnect.harmony.grant-cache.v1');
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  async load(): Promise<HarmonyCachedCommercialGrant | null> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, AssetCommercialGrantCache.alias);
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let values: Array<asset.AssetMap>;
    try {
      values = await asset.query(query);
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      if (failure.code === asset.ErrorCode.NOT_FOUND) { return null; }
      throw new Error('commercial_grant_cache_query_failed');
    }
    if (values.length !== 1) { return null; }
    const raw: asset.Value | undefined = values[0].get(asset.Tag.SECRET);
    if (!(raw instanceof Uint8Array) || raw.length === 0 || raw.length > 8192) { return null; }
    try {
      const wire: CachedGrantWire = JSON.parse(
        AssetCommercialGrantCache.decoder.decodeToString(raw)) as CachedGrantWire;
      if (Object.keys(wire).length !== 4 || wire.contract !== 'SC-HARMONY-GRANT-CACHE-v1' ||
          !Number.isSafeInteger(wire.lastTrustedServerUnixSeconds) ||
          wire.lastTrustedServerUnixSeconds <= 0) {
        return null;
      }
      const token: Uint8Array = AssetCommercialGrantCache.decode(wire.tokenBase64URL, 4096);
      const thumbprint: Uint8Array = AssetCommercialGrantCache.decode(
        wire.deviceThumbprintBase64URL, 32, 32);
      if (token.length === 0 || token.some((value: number): boolean => value <= 0x20 || value > 0x7e)) {
        token.fill(0);
        thumbprint.fill(0);
        return null;
      }
      return {
        token: token,
        deviceThumbprintSHA256: thumbprint,
        lastTrustedServerUnixSeconds: wire.lastTrustedServerUnixSeconds,
      };
    } catch (error) {
      return null;
    } finally {
      raw.fill(0);
    }
  }

  async store(record: HarmonyCachedCommercialGrant): Promise<void> {
    if (!AssetCommercialGrantCache.valid(record)) {
      throw new Error('commercial_grant_cache_record_invalid');
    }
    const previous: HarmonyCachedCommercialGrant | null = await this.load();
    if (previous !== null && !AssetCommercialGrantCache.equal(
      previous.deviceThumbprintSHA256, record.deviceThumbprintSHA256)) {
      previous.token.fill(0);
      previous.deviceThumbprintSHA256.fill(0);
      await this.remove();
      throw new Error('commercial_grant_cache_device_mismatch');
    }
    const trusted: number = Math.max(
      record.lastTrustedServerUnixSeconds,
      previous?.lastTrustedServerUnixSeconds ?? 0,
    );
    previous?.token.fill(0);
    previous?.deviceThumbprintSHA256.fill(0);
    const wire: CachedGrantWire = {
      contract: 'SC-HARMONY-GRANT-CACHE-v1',
      tokenBase64URL: AssetCommercialGrantCache.encode(record.token),
      deviceThumbprintBase64URL: AssetCommercialGrantCache.encode(record.deviceThumbprintSHA256),
      lastTrustedServerUnixSeconds: trusted,
    };
    const secret: Uint8Array = AssetCommercialGrantCache.encoder.encodeInto(JSON.stringify(wire));
    try {
      const attributes: asset.AssetMap = new Map();
      attributes.set(asset.Tag.ALIAS, AssetCommercialGrantCache.alias);
      attributes.set(asset.Tag.SECRET, secret);
      attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      try {
        await asset.add(attributes);
        return;
      } catch (error) {
        const failure: BusinessError = error as BusinessError;
        if (failure.code !== asset.ErrorCode.DUPLICATED) {
          throw new Error('commercial_grant_cache_add_failed');
        }
      }
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, AssetCommercialGrantCache.alias);
      const update: asset.AssetMap = new Map();
      update.set(asset.Tag.SECRET, secret);
      try {
        await asset.update(query, update);
      } catch (error) {
        throw new Error('commercial_grant_cache_update_failed');
      }
    } finally {
      secret.fill(0);
    }
  }

  async remove(): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, AssetCommercialGrantCache.alias);
    try {
      await asset.remove(query);
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      if (failure.code !== asset.ErrorCode.NOT_FOUND) {
        throw new Error('commercial_grant_cache_remove_failed');
      }
    }
  }

  private static valid(record: HarmonyCachedCommercialGrant): boolean {
    return record.token.length > 0 && record.token.length <= 4096 &&
      record.deviceThumbprintSHA256.length === 32 &&
      Number.isSafeInteger(record.lastTrustedServerUnixSeconds) &&
      record.lastTrustedServerUnixSeconds > 0;
  }

  private static equal(left: Uint8Array, right: Uint8Array): boolean {
    if (left.length !== right.length) { return false; }
    let difference: number = 0;
    for (let index: number = 0; index < left.length; index += 1) {
      difference |= left[index] ^ right[index];
    }
    return difference === 0;
  }

  private static encode(value: Uint8Array): string {
    return AssetCommercialGrantCache.base64.encodeToStringSync(value, util.Type.BASIC_URL_SAFE)
      .replaceAll('=', '');
  }

  private static decode(value: string, maximum: number, exact: number = 0): Uint8Array {
    if (value.length === 0 || value.length > maximum * 2 || value.includes('=')) {
      throw new Error('commercial_grant_cache_base64_invalid');
    }
    const decoded: Uint8Array = AssetCommercialGrantCache.base64.decodeSync(
      value, util.Type.BASIC_URL_SAFE);
    if (decoded.length > maximum || (exact !== 0 && decoded.length !== exact) ||
        AssetCommercialGrantCache.encode(decoded) !== value) {
      decoded.fill(0);
      throw new Error('commercial_grant_cache_base64_invalid');
    }
    return decoded;
  }
}
