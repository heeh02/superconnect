import type { common } from '@kit.AbilityKit';
import util from '@ohos.util';
import type {
  HarmonyCommercialGrantConfiguration,
  HarmonyCommercialVerificationKey,
} from './CommercialGrantVerifier';

export enum HarmonyCommercialEnvironment {
  Unconfigured = 'UNCONFIGURED',
  Production = 'PRODUCTION',
}

interface CommercialConfigurationKeyWire {
  keyId: string;
  publicKeySEC1Base64URL: string;
}

interface CommercialConfigurationWire {
  contract: string;
  environment: string;
  serviceOrigin: string;
  issuer: string;
  audience: string;
  verificationKeys: CommercialConfigurationKeyWire[];
}

/** Strict non-secret raw-resource configuration. Invalid input is a hard product lock. */
export class HarmonyCommercialConfiguration {
  private static readonly contract: string = 'superconnect.harmony-commercial-license-config.v1';
  private static readonly audience: string = 'com.superconnect.harmony';
  private static readonly resource: string = 'superconnect-commercial-config.json';
  private static readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private static readonly encoder: util.TextEncoder = new util.TextEncoder();
  private static readonly base64: util.Base64Helper = new util.Base64Helper();

  readonly environment: HarmonyCommercialEnvironment;
  readonly serviceOrigin: string;
  readonly issuer: string;
  private readonly verificationKeys: HarmonyCommercialVerificationKey[];

  private constructor(environment: HarmonyCommercialEnvironment, serviceOrigin: string,
                      issuer: string, verificationKeys: HarmonyCommercialVerificationKey[]) {
    this.environment = environment;
    this.serviceOrigin = serviceOrigin;
    this.issuer = issuer;
    this.verificationKeys = verificationKeys;
  }

  static load(context: common.UIAbilityContext): HarmonyCommercialConfiguration {
    let bytes: Uint8Array;
    try {
      bytes = context.resourceManager.getRawFileContentSync(
        HarmonyCommercialConfiguration.resource);
    } catch (error) {
      throw new Error('commercial_configuration_resource_unavailable');
    }
    try {
      if (bytes.length === 0 || bytes.length > 8192) {
        throw new Error('commercial_configuration_size_invalid');
      }
      const raw: string = HarmonyCommercialConfiguration.decoder.decodeToString(bytes);
      const canonical: Uint8Array = HarmonyCommercialConfiguration.encoder.encodeInto(raw);
      try {
        if (!HarmonyCommercialConfiguration.equal(bytes, canonical)) {
          throw new Error('commercial_configuration_utf8_invalid');
        }
      } finally {
        canonical.fill(0);
      }
      return HarmonyCommercialConfiguration.parse(raw);
    } finally {
      bytes.fill(0);
    }
  }

  static parse(raw: string): HarmonyCommercialConfiguration {
    const keys: string[] = [
      'contract', 'environment', 'serviceOrigin', 'issuer', 'audience', 'verificationKeys',
    ];
    if (raw.length === 0 || raw.length > 8192 || raw.includes('\\') ||
        keys.some((key: string): boolean => HarmonyCommercialConfiguration.keyCount(raw, key) !== 1)) {
      throw new Error('commercial_configuration_json_ambiguous');
    }
    let value: CommercialConfigurationWire;
    try { value = JSON.parse(raw) as CommercialConfigurationWire; }
    catch (error) { throw new Error('commercial_configuration_json_invalid'); }
    if (value === null || typeof value !== 'object' || Array.isArray(value) ||
        Object.keys(value).length !== keys.length ||
        Object.keys(value).some((key: string): boolean => !keys.includes(key)) ||
        value.contract !== HarmonyCommercialConfiguration.contract ||
        value.audience !== HarmonyCommercialConfiguration.audience ||
        !Array.isArray(value.verificationKeys)) {
      throw new Error('commercial_configuration_shape_invalid');
    }
    if (value.environment === HarmonyCommercialEnvironment.Unconfigured) {
      if (value.serviceOrigin !== '' || value.issuer !== '' || value.verificationKeys.length !== 0) {
        throw new Error('commercial_configuration_unconfigured_invalid');
      }
      return new HarmonyCommercialConfiguration(
        HarmonyCommercialEnvironment.Unconfigured, '', '', []);
    }
    if (value.environment !== HarmonyCommercialEnvironment.Production ||
        !HarmonyCommercialConfiguration.validOrigin(value.serviceOrigin) ||
        !HarmonyCommercialConfiguration.validIssuer(value.issuer) ||
        value.serviceOrigin.includes('example') || value.issuer.includes('example') ||
        value.verificationKeys.length === 0 || value.verificationKeys.length > 8 ||
        HarmonyCommercialConfiguration.keyCount(raw, 'keyId') !== value.verificationKeys.length ||
        HarmonyCommercialConfiguration.keyCount(raw, 'publicKeySEC1Base64URL') !==
          value.verificationKeys.length) {
      throw new Error('commercial_configuration_production_invalid');
    }
    const verificationKeys: HarmonyCommercialVerificationKey[] = [];
    const seen: Set<string> = new Set();
    for (const key of value.verificationKeys) {
      const keyNames: string[] = ['keyId', 'publicKeySEC1Base64URL'];
      if (key === null || typeof key !== 'object' || Array.isArray(key) ||
          Object.keys(key).length !== keyNames.length ||
          Object.keys(key).some((name: string): boolean => !keyNames.includes(name)) ||
          !/^[A-Za-z0-9._-]{1,128}$/.test(key.keyId) || seen.has(key.keyId)) {
        throw new Error('commercial_configuration_key_invalid');
      }
      const publicKey: Uint8Array = HarmonyCommercialConfiguration.decode(
        key.publicKeySEC1Base64URL, 65);
      if (publicKey.length !== 65 || publicKey[0] !== 0x04) {
        publicKey.fill(0);
        throw new Error('commercial_configuration_key_invalid');
      }
      seen.add(key.keyId);
      verificationKeys.push({ keyId: key.keyId, publicKeySEC1: publicKey });
    }
    return new HarmonyCommercialConfiguration(
      HarmonyCommercialEnvironment.Production, value.serviceOrigin, value.issuer, verificationKeys);
  }

  productionReady(): boolean { return this.environment === HarmonyCommercialEnvironment.Production; }

  endpoint(path: string): string {
    if (!this.productionReady() || !/^\/v1\/[A-Za-z0-9/-]+$/.test(path)) {
      throw new Error('commercial_configuration_endpoint_invalid');
    }
    return this.serviceOrigin + path;
  }

  grantConfiguration(): HarmonyCommercialGrantConfiguration {
    if (!this.productionReady()) { throw new Error('commercial_configuration_unavailable'); }
    return {
      issuer: this.issuer,
      audience: HarmonyCommercialConfiguration.audience,
      verificationKeys: this.verificationKeys.map(
        (value: HarmonyCommercialVerificationKey): HarmonyCommercialVerificationKey => ({
          keyId: value.keyId,
          publicKeySEC1: value.publicKeySEC1.slice(),
        })),
    };
  }

  private static validOrigin(value: string): boolean {
    return typeof value === 'string' &&
      /^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(value) &&
      !value.includes('@') && !value.includes('..');
  }

  private static validIssuer(value: string): boolean {
    return typeof value === 'string' && value.length > 0 && value.length <= 256 &&
      value.startsWith('https://') &&
      !/[\u0000-\u0020\u007f]/.test(value) && !value.includes('@');
  }

  private static decode(value: string, exact: number): Uint8Array {
    if (typeof value !== 'string' || value.length === 0 || value.length > exact * 2 ||
        value.includes('=') || !/^[A-Za-z0-9_-]+$/.test(value)) {
      throw new Error('commercial_configuration_base64_invalid');
    }
    const decoded: Uint8Array = HarmonyCommercialConfiguration.base64.decodeSync(
      value, util.Type.BASIC_URL_SAFE);
    if (decoded.length !== exact || HarmonyCommercialConfiguration.encode(decoded) !== value) {
      decoded.fill(0);
      throw new Error('commercial_configuration_base64_invalid');
    }
    return decoded;
  }

  private static encode(value: Uint8Array): string {
    return HarmonyCommercialConfiguration.base64.encodeToStringSync(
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
