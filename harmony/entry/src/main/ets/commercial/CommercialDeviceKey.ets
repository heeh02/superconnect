import cryptoFramework from '@ohos.security.cryptoFramework';
import huks from '@ohos.security.huks';

export interface HarmonyCommercialDeviceIdentity {
  publicKeySEC1: Uint8Array;
  thumbprintSHA256: Uint8Array;
}

export interface HarmonyCommercialDeviceKey {
  loadOrCreate(): Promise<HarmonyCommercialDeviceIdentity>;
  sign(message: Uint8Array): Promise<Uint8Array>;
}

/** Permanent, non-exportable HUKS P-256 signing key. Only its public key leaves HUKS. */
export class HuksCommercialDeviceKey implements HarmonyCommercialDeviceKey {
  private static readonly alias: string = 'com.superconnect.harmony.device-signing.v1';
  private static readonly spkiPrefix: number[] = [
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
    0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
  ];

  async loadOrCreate(): Promise<HarmonyCommercialDeviceIdentity> {
    let exists: boolean;
    try {
      exists = await huks.hasKeyItem(HuksCommercialDeviceKey.alias, {});
    } catch (error) {
      throw new Error('commercial_device_key_query_failed');
    }
    if (!exists) {
      try {
        await huks.generateKeyItem(HuksCommercialDeviceKey.alias, HuksCommercialDeviceKey.options());
      } catch (error) {
        // A competing startup may have won the alias race. Confirm existence before continuing.
        try {
          exists = await huks.hasKeyItem(HuksCommercialDeviceKey.alias, {});
        } catch (queryError) {
          throw new Error('commercial_device_key_generate_failed');
        }
        if (!exists) { throw new Error('commercial_device_key_generate_failed'); }
      }
    }
    let exported: huks.HuksReturnResult;
    try {
      exported = await huks.exportKeyItem(HuksCommercialDeviceKey.alias, {});
    } catch (error) {
      throw new Error('commercial_device_public_key_export_failed');
    }
    if (exported.outData === undefined) {
      throw new Error('commercial_device_public_key_missing');
    }
    const publicKey: Uint8Array = HuksCommercialDeviceKey.sec1(exported.outData);
    try {
      const digest: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
      digest.updateSync({ data: publicKey });
      const thumbprint: Uint8Array = digest.digestSync().data;
      if (thumbprint.length !== 32) { throw new Error('commercial_device_thumbprint_invalid'); }
      return { publicKeySEC1: publicKey, thumbprintSHA256: thumbprint };
    } catch (error) {
      throw new Error('commercial_device_thumbprint_failed');
    }
  }

  async sign(message: Uint8Array): Promise<Uint8Array> {
    if (message.length === 0 || message.length > 512) {
      throw new Error('commercial_device_proof_message_invalid');
    }
    const options: huks.HuksOptions = HuksCommercialDeviceKey.options();
    let handle: huks.HuksSessionHandle;
    try {
      handle = await huks.initSession(HuksCommercialDeviceKey.alias, options);
    } catch (error) {
      throw new Error('commercial_device_sign_init_failed');
    }
    try {
      const result: huks.HuksReturnResult = await huks.finishSession(handle.handle, {
        properties: options.properties,
        inData: message,
      });
      if (result.outData === undefined) { throw new Error('commercial_device_signature_missing'); }
      return HuksCommercialDeviceKey.derSignature(result.outData);
    } catch (error) {
      try { await huks.abortSession(handle.handle, options); } catch (abortError) {}
      throw new Error('commercial_device_sign_failed');
    }
  }

  private static options(): huks.HuksOptions {
    return { properties: [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN },
      { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 },
    ] };
  }

  private static sec1(exported: Uint8Array): Uint8Array {
    if (exported.length === 65 && exported[0] === 0x04) { return exported.slice(); }
    if (exported.length !== HuksCommercialDeviceKey.spkiPrefix.length + 65) {
      throw new Error('commercial_device_public_key_format_invalid');
    }
    for (let index: number = 0; index < HuksCommercialDeviceKey.spkiPrefix.length; index += 1) {
      if (exported[index] !== HuksCommercialDeviceKey.spkiPrefix[index]) {
        throw new Error('commercial_device_public_key_format_invalid');
      }
    }
    const key: Uint8Array = exported.slice(HuksCommercialDeviceKey.spkiPrefix.length);
    if (key.length !== 65 || key[0] !== 0x04) {
      throw new Error('commercial_device_public_key_format_invalid');
    }
    return key;
  }

  private static derSignature(signature: Uint8Array): Uint8Array {
    if (signature.length >= 8 && signature.length <= 80 && signature[0] === 0x30 &&
        signature[1] === signature.length - 2) {
      return signature.slice();
    }
    if (signature.length !== 64) { throw new Error('commercial_device_signature_format_invalid'); }
    const r: Uint8Array = HuksCommercialDeviceKey.derInteger(signature.slice(0, 32));
    const s: Uint8Array = HuksCommercialDeviceKey.derInteger(signature.slice(32));
    const output: Uint8Array = new Uint8Array(2 + r.length + s.length);
    output[0] = 0x30;
    output[1] = r.length + s.length;
    output.set(r, 2);
    output.set(s, 2 + r.length);
    return output;
  }

  private static derInteger(raw: Uint8Array): Uint8Array {
    let first: number = 0;
    while (first < raw.length - 1 && raw[first] === 0) { first += 1; }
    const prefix: number = (raw[first] & 0x80) === 0 ? 0 : 1;
    const output: Uint8Array = new Uint8Array(2 + prefix + raw.length - first);
    output[0] = 0x02;
    output[1] = output.length - 2;
    if (prefix === 1) { output[2] = 0; }
    output.set(raw.slice(first), 2 + prefix);
    return output;
  }
}
