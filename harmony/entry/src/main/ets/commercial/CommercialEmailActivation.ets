import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';
import {
  CommercialAccessStage,
  cloneCommercialAccessSnapshot,
  lockedCommercialAccessSnapshot,
} from './CommercialAccessState';
import type { CommercialAccessSnapshot } from './CommercialAccessState';

export interface EmailCodeChallenge {
  requestId: string;
  expiresAtUnixSeconds: number;
  resendAfterUnixSeconds: number;
}

export interface EmailAccountSession {
  sessionToken: string;
  expiresAtUnixSeconds: number;
}

/** Unauthenticated effects for the two SC-EMAIL-ACTIVATION-v1 endpoints. */
export interface CommercialEmailActivationTransport {
  requestCode(body: string): Promise<string>;
  verifyCode(body: string): Promise<string>;
}

interface CommercialAuthorizationHeaders extends Record<string, string> {
  Authorization: string;
}

/**
 * Resolves the service-issued opaque session into the provider account binding used by AppGallery.
 * The resolver is an injected account authority; this adapter never derives an account subject from
 * raw email, a local preference or a purchase receipt.
 */
export type CommercialAccountSessionFactory =
  (sessionToken: string, expiresAtUnixSeconds: number) => HarmonyCommercialAccountSession | null;

/** Strict SC-EMAIL-ACTIVATION-v1 JSON codec. No account, price, order or grant fields are accepted. */
export class CommercialEmailActivationWire {
  private static readonly contract: string = 'SC-EMAIL-ACTIVATION-v1';

  static requestCode(email: string): string {
    if (!CommercialEmailActivationWire.validEmail(email)) {
      throw new Error('commercial_email_invalid');
    }
    const output: string = JSON.stringify({ email: email });
    if (output.length === 0 || output.length > 1024) {
      throw new Error('commercial_email_request_too_large');
    }
    return output;
  }

  static verifyCode(requestId: string, code: string): string {
    if (!CommercialEmailActivationWire.requestIdentifier(requestId) ||
        !/^\d{6}$/.test(code)) {
      throw new Error('commercial_email_code_invalid');
    }
    const output: string = JSON.stringify({ requestId: requestId, code: code });
    if (output.length === 0 || output.length > 1024) {
      throw new Error('commercial_email_session_request_too_large');
    }
    return output;
  }

  static challenge(raw: string, nowUnixSeconds: number): EmailCodeChallenge {
    const value: Record<string, Object> = CommercialEmailActivationWire.exact(
      raw, 1024, ['contract', 'requestId', 'expiresAtUnixSeconds', 'resendAfterUnixSeconds']);
    const expires: number = value['expiresAtUnixSeconds'] as number;
    const resendAfter: number = value['resendAfterUnixSeconds'] as number;
    if (value['contract'] !== CommercialEmailActivationWire.contract ||
        !CommercialEmailActivationWire.requestIdentifier(value['requestId'] as string) ||
        !CommercialEmailActivationWire.safeTime(nowUnixSeconds) ||
        !CommercialEmailActivationWire.safeTime(expires) ||
        !CommercialEmailActivationWire.safeTime(resendAfter) || expires <= nowUnixSeconds ||
        expires > nowUnixSeconds + 600 || resendAfter < nowUnixSeconds || resendAfter > expires) {
      throw new Error('commercial_email_challenge_invalid');
    }
    return {
      requestId: value['requestId'] as string,
      expiresAtUnixSeconds: expires,
      resendAfterUnixSeconds: resendAfter,
    };
  }

  static session(raw: string, nowUnixSeconds: number): EmailAccountSession {
    const value: Record<string, Object> = CommercialEmailActivationWire.exact(
      raw, 4096, ['contract', 'sessionToken', 'expiresAtUnixSeconds']);
    const token: string = value['sessionToken'] as string;
    const expires: number = value['expiresAtUnixSeconds'] as number;
    if (value['contract'] !== CommercialEmailActivationWire.contract ||
        !CommercialEmailActivationWire.identifier(token, 2048) || /\s/.test(token) ||
        !CommercialEmailActivationWire.safeTime(nowUnixSeconds) ||
        !CommercialEmailActivationWire.safeTime(expires) || expires <= nowUnixSeconds ||
        expires > nowUnixSeconds + 900) {
      throw new Error('commercial_email_session_invalid');
    }
    return { sessionToken: token, expiresAtUnixSeconds: expires };
  }

  static validSessionToken(value: string): boolean {
    return CommercialEmailActivationWire.identifier(value, 2048) && !/\s/.test(value);
  }

  private static exact(raw: string, maximum: number, keys: string[]): Record<string, Object> {
    // These DTOs contain no escaped key or value. Rejecting a backslash before JSON.parse
    // prevents escaped aliases (for example \u0072equestId) from collapsing into duplicate
    // JavaScript object keys after parsing. ArkTS does not need a permissive JSON escape path here.
    if (raw.length === 0 || raw.length > maximum || raw.includes('\\') || keys.some((key: string): boolean =>
      CommercialEmailActivationWire.keyCount(raw, key) !== 1)) {
      throw new Error('commercial_email_json_ambiguous');
    }
    let value: Record<string, Object>;
    try { value = JSON.parse(raw) as Record<string, Object>; }
    catch (error) { throw new Error('commercial_email_json_invalid'); }
    if (value === null || typeof value !== 'object' || Array.isArray(value)) {
      throw new Error('commercial_email_json_shape_invalid');
    }
    const actual: string[] = Object.keys(value);
    if (actual.length !== keys.length || actual.some((key: string): boolean => !keys.includes(key))) {
      throw new Error('commercial_email_json_shape_invalid');
    }
    return value;
  }

  private static keyCount(raw: string, key: string): number {
    const matches: RegExpMatchArray | null = raw.match(new RegExp('"' + key + '"\\s*:', 'g'));
    return matches === null ? 0 : matches.length;
  }

  private static validEmail(value: string): boolean {
    // Keep this in parity with services/licensing email_activation::validate_email: ASCII,
    // total length <=254, local part <=64, and DNS-style domain labels.
    if (typeof value !== 'string' || value.length === 0 || value.length > 254 ||
        !CommercialEmailActivationWire.ascii(value) || /\s/.test(value)) {
      return false;
    }
    const parts: string[] = value.split('@');
    if (parts.length !== 2) { return false; }
    const local: string = parts[0];
    const domain: string = parts[1];
    if (local.length === 0 || local.length > 64 || domain.length === 0 ||
        local.startsWith('.') || local.endsWith('.') || local.includes('..')) {
      return false;
    }
    for (let index = 0; index < local.length; index += 1) {
      if (!CommercialEmailActivationWire.validLocalCharacter(local.charAt(index))) {
        return false;
      }
    }
    const labels: string[] = domain.split('.');
    if (labels.length < 2) { return false; }
    for (const label of labels) {
      if (label.length === 0 || label.length > 63 || label.startsWith('-') || label.endsWith('-')) {
        return false;
      }
      for (let index = 0; index < label.length; index += 1) {
        const character: string = label.charAt(index);
        if (!CommercialEmailActivationWire.asciiAlphaNumeric(character) && character !== '-') {
          return false;
        }
      }
    }
    return true;
  }

  private static identifier(value: string, maximum: number): boolean {
    return typeof value === 'string' && value.length > 0 && value.length <= maximum &&
      CommercialEmailActivationWire.ascii(value) && !/[\u0000-\u001f\u007f]/.test(value);
  }

  private static requestIdentifier(value: string): boolean {
    return CommercialEmailActivationWire.identifier(value, 64) && value.startsWith('em_') &&
      /^[A-Za-z0-9_-]+$/.test(value);
  }

  private static ascii(value: string): boolean {
    for (let index = 0; index < value.length; index += 1) {
      if (value.charCodeAt(index) > 0x7f) { return false; }
    }
    return true;
  }

  private static asciiAlphaNumeric(value: string): boolean {
    return /^[A-Za-z0-9]$/.test(value);
  }

  private static validLocalCharacter(value: string): boolean {
    return CommercialEmailActivationWire.asciiAlphaNumeric(value) ||
      ".!#$%&'*+-/=?^_`{|}~".includes(value);
  }

  private static safeTime(value: number): boolean {
    return Number.isSafeInteger(value) && value > 0;
  }
}

/**
 * One short-lived Bearer account session. The applicationUserName is an injected opaque provider
 * binding, not an email address and not a license key. It is shared by Store verification and device
 * proof requests so a purchase cannot be attached to a different authenticated account.
 */
export class AuthenticatedCommercialAccountSession implements HarmonyCommercialAccountSession {
  readonly applicationUserName: string;
  private sessionToken: string;
  private expiresAtUnixSeconds: number;
  private readonly now: () => number;

  constructor(
    applicationUserName: string,
    sessionToken: string,
    expiresAtUnixSeconds: number,
    now: () => number = (): number => Math.floor(Date.now() / 1000),
  ) {
    const nowSeconds: number = now();
    if (!AuthenticatedCommercialAccountSession.validSubject(applicationUserName) ||
        !CommercialEmailActivationWire.validSessionToken(sessionToken) ||
        !Number.isSafeInteger(expiresAtUnixSeconds) || expiresAtUnixSeconds <= nowSeconds ||
        expiresAtUnixSeconds > nowSeconds + 900) {
      throw new Error('commercial_account_session_invalid');
    }
    this.applicationUserName = applicationUserName;
    this.sessionToken = sessionToken;
    this.expiresAtUnixSeconds = expiresAtUnixSeconds;
    this.now = now;
  }

  isAlive(): boolean {
    return this.sessionToken.length > 0 && this.now() < this.expiresAtUnixSeconds;
  }

  authorizationHeaders(_method: string, _url: string, _body: string): Promise<Record<string, string>> {
    if (!this.isAlive()) { return Promise.reject(new Error('commercial_account_session_expired')); }
    const headers: CommercialAuthorizationHeaders = {
      'Authorization': 'Bearer ' + this.sessionToken,
    };
    return Promise.resolve(headers);
  }

  /**
   * Best-effort clear only: ArkTS strings are immutable and the HTTP/UI stack may retain copies;
   * this adapter cannot promise cryptographic zeroization of those platform-owned copies.
   */
  dispose(): void {
    this.sessionToken = '';
    this.expiresAtUnixSeconds = 0;
  }

  private static validSubject(value: string): boolean {
    return value.length > 0 && value.length <= 256 &&
      !/[\u0000-\u001f\u007f]/.test(value) && !value.includes('@');
  }
}

/** Owns email request/session generations. It never sets grantVerified or canCast. */
export class CommercialEmailActivationOwner {
  private readonly transport: CommercialEmailActivationTransport;
  private readonly accountFactory: CommercialAccountSessionFactory;
  private current: CommercialAccessSnapshot = lockedCommercialAccessSnapshot();
  private accountSessionValue: HarmonyCommercialAccountSession | null = null;
  private generationValue: number = 0;
  private operationValue: number = 0;
  private disposed: boolean = false;
  onStateChanged: ((snapshot: CommercialAccessSnapshot) => void) | null = null;

  constructor(transport: CommercialEmailActivationTransport, accountFactory: CommercialAccountSessionFactory) {
    this.transport = transport;
    this.accountFactory = accountFactory;
  }

  snapshot(): CommercialAccessSnapshot {
    return cloneCommercialAccessSnapshot(this.current);
  }

  accountSession(): HarmonyCommercialAccountSession | null { return this.accountSessionValue; }

  async requestCode(email: string, nowUnixSeconds: number = Math.floor(Date.now() / 1000)): Promise<void> {
    if (this.disposed) { return; }
    let body: string;
    try { body = CommercialEmailActivationWire.requestCode(email); }
    catch (error) {
      this.nextGeneration();
      this.nextOperation();
      this.clearAccountSession();
      this.locked('请输入有效邮箱地址。');
      return;
    }
    this.clearAccountSession();
    const generation: number = this.nextGeneration();
    const operation: number = this.nextOperation();
    this.publish({
      stage: CommercialAccessStage.RequestingEmailCode,
      generation: generation,
      operation: operation,
      requestId: '',
      detail: '正在发送邮件验证码。',
      accountAuthenticated: false,
      grantVerified: false,
      canCast: false,
      allDeviceAuthorized: false,
    });
    try {
      let raw: string;
      try { raw = await this.transport.requestCode(body); }
      finally { body = ''; }
      if (!this.currentRequest(generation, operation)) { return; }
      const challenge: EmailCodeChallenge = CommercialEmailActivationWire.challenge(raw, nowUnixSeconds);
      this.publish({
        stage: CommercialAccessStage.AwaitingEmailCode,
        generation: generation,
        operation: operation,
        requestId: challenge.requestId,
        detail: '验证码已发送；验证码只证明账户控制权，不会直接解锁投屏。',
        accountAuthenticated: false,
        grantVerified: false,
        canCast: false,
        allDeviceAuthorized: false,
      });
    } catch (error) {
      body = '';
      if (this.currentRequest(generation, operation)) { this.locked('验证码发送失败，请稍后重试。'); }
    }
  }

  async verifyCode(code: string, nowUnixSeconds: number = Math.floor(Date.now() / 1000)): Promise<boolean> {
    if (this.disposed || this.current.stage !== CommercialAccessStage.AwaitingEmailCode ||
        this.current.requestId === '') { return false; }
    let body: string;
    try { body = CommercialEmailActivationWire.verifyCode(this.current.requestId, code); }
    catch (error) {
      this.locked('验证码格式无效。');
      return false;
    }
    const generation: number = this.current.generation;
    const operation: number = this.nextOperation();
    const verifying: CommercialAccessSnapshot = cloneCommercialAccessSnapshot(this.current);
    verifying.operation = operation;
    verifying.detail = '正在验证邮件验证码。';
    this.publish(verifying);
    try {
      let raw: string;
      try { raw = await this.transport.verifyCode(body); }
      finally { body = ''; }
      if (!this.currentRequest(generation, operation)) { return false; }
      const session: EmailAccountSession = CommercialEmailActivationWire.session(raw, nowUnixSeconds);
      const account: HarmonyCommercialAccountSession | null = this.accountFactory(
        session.sessionToken, session.expiresAtUnixSeconds);
      if (account === null) { throw new Error('commercial_account_subject_unavailable'); }
      this.accountSessionValue = account;
      this.publish({
        stage: CommercialAccessStage.AccountAuthenticated,
        generation: generation,
        operation: operation,
        requestId: '',
        detail: '账户已验证；还需完成购买/恢复与设备绑定授权。',
        accountAuthenticated: true,
        grantVerified: false,
        canCast: false,
        allDeviceAuthorized: false,
      });
      return true;
    } catch (error) {
      body = '';
      if (this.currentRequest(generation, operation)) {
        this.clearAccountSession();
        this.locked('验证码验证失败或已过期。');
      }
      return false;
    }
  }

  cancel(): void {
    if (this.disposed) { return; }
    this.nextGeneration();
    this.nextOperation();
    this.clearAccountSession();
    this.locked('尚未激活；验证码不会直接解锁投屏。');
  }

  dispose(): void {
    if (this.disposed) { return; }
    this.cancel();
    this.disposed = true;
  }

  private currentRequest(generation: number, operation: number): boolean {
    return !this.disposed && this.current.generation === generation && this.current.operation === operation;
  }

  private publish(snapshot: CommercialAccessSnapshot): void {
    this.current = snapshot;
    this.onStateChanged?.(this.snapshot());
  }

  private locked(detail: string): void {
    this.publish({
      stage: CommercialAccessStage.Locked,
      generation: this.generationValue,
      operation: this.operationValue,
      requestId: '',
      detail: detail,
      accountAuthenticated: false,
      grantVerified: false,
      canCast: false,
      allDeviceAuthorized: false,
    });
  }

  private clearAccountSession(): void {
    this.accountSessionValue?.dispose?.();
    this.accountSessionValue = null;
  }

  private nextGeneration(): number {
    if (this.generationValue >= Number.MAX_SAFE_INTEGER) {
      throw new Error('commercial_email_generation_exhausted');
    }
    this.generationValue += 1;
    return this.generationValue;
  }

  private nextOperation(): number {
    if (this.operationValue >= Number.MAX_SAFE_INTEGER) {
      throw new Error('commercial_email_operation_exhausted');
    }
    this.operationValue += 1;
    return this.operationValue;
  }
}
