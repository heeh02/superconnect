import { BusinessError } from '@ohos.base';
import asset from '@ohos.security.asset';
import util from '@ohos.util';

/** Durable local proof that a server-confirmed account deletion supersedes cached grants. */
export interface HarmonyCommercialDeletionFence {
  isSet(): Promise<boolean>;
  set(): Promise<void>;
  clear(): Promise<void>;
}

export class AssetCommercialDeletionFence implements HarmonyCommercialDeletionFence {
  private static readonly alias: Uint8Array = new util.TextEncoder().encodeInto(
    'com.superconnect.harmony.account-deletion-fence.v1');
  private static readonly marker: Uint8Array = new util.TextEncoder().encodeInto(
    'SC-HARMONY-ACCOUNT-DELETED-v1');

  async isSet(): Promise<boolean> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, AssetCommercialDeletionFence.alias);
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let values: Array<asset.AssetMap>;
    try {
      values = await asset.query(query);
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      if (failure.code === asset.ErrorCode.NOT_FOUND) { return false; }
      throw new Error('commercial_deletion_fence_query_failed');
    }
    if (values.length !== 1) { return true; }
    const raw: asset.Value | undefined = values[0].get(asset.Tag.SECRET);
    if (!(raw instanceof Uint8Array)) { return true; }
    try { return true; }
    finally { raw.fill(0); }
  }

  async set(): Promise<void> {
    const secret: Uint8Array = AssetCommercialDeletionFence.marker.slice();
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, AssetCommercialDeletionFence.alias);
    attributes.set(asset.Tag.SECRET, secret);
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    try {
      try {
        await asset.add(attributes);
      } catch (error) {
        const failure: BusinessError = error as BusinessError;
        if (failure.code !== asset.ErrorCode.DUPLICATED) {
          throw new Error('commercial_deletion_fence_set_failed');
        }
      }
    } finally {
      secret.fill(0);
    }
  }

  async clear(): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, AssetCommercialDeletionFence.alias);
    try {
      await asset.remove(query);
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      if (failure.code !== asset.ErrorCode.NOT_FOUND) {
        throw new Error('commercial_deletion_fence_clear_failed');
      }
    }
  }

}
