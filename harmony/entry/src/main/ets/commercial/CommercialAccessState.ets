/**
 * Composition-root commercial state projected by the Harmony adapter.
 *
 * These values deliberately never cross the casting session, Rust reducers, wire codecs or peer
 * capabilities. A verified email session is only an account-control fact; only a verified,
 * device-bound SC-LICENSE grant can move the composition to Authorized.
 */
export enum CommercialAccessStage {
  Locked = 'locked',
  RequestingEmailCode = 'requesting-email-code',
  AwaitingEmailCode = 'awaiting-email-code',
  AccountAuthenticated = 'account-authenticated',
  VerifyingPaymentOrRestore = 'verifying-payment-or-restore',
  EnrollingDevice = 'enrolling-device',
  RefreshingGrant = 'refreshing-grant',
  Authorized = 'authorized',
}

export interface CommercialAccessSnapshot {
  stage: CommercialAccessStage;
  generation: number;
  operation: number;
  requestId: string;
  detail: string;
  accountAuthenticated: boolean;
  grantVerified: boolean;
  canCast: boolean;
  /** Composition-only projection of the verified SC-LICENSE grant; never enters casting. */
  allDeviceAuthorized: boolean;
}

export function lockedCommercialAccessSnapshot(): CommercialAccessSnapshot {
  return {
    stage: CommercialAccessStage.Locked,
    generation: 0,
    operation: 0,
    requestId: '',
    detail: '需要先验证邮箱账户；验证码本身不会解锁投屏。',
    accountAuthenticated: false,
    grantVerified: false,
    canCast: false,
    allDeviceAuthorized: false,
  };
}

export function cloneCommercialAccessSnapshot(value: CommercialAccessSnapshot): CommercialAccessSnapshot {
  return {
    stage: value.stage,
    generation: value.generation,
    operation: value.operation,
    requestId: value.requestId,
    detail: value.detail,
    accountAuthenticated: value.accountAuthenticated,
    grantVerified: value.grantVerified,
    canCast: value.canCast,
    allDeviceAuthorized: value.allDeviceAuthorized,
  };
}

export function commercialStageLabel(stage: CommercialAccessStage): string {
  switch (stage) {
    case CommercialAccessStage.RequestingEmailCode: return '正在发送邮件验证码';
    case CommercialAccessStage.AwaitingEmailCode: return '等待邮件验证码';
    case CommercialAccessStage.AccountAuthenticated: return '账户已验证';
    case CommercialAccessStage.VerifyingPaymentOrRestore: return '正在验证购买或恢复';
    case CommercialAccessStage.EnrollingDevice: return '正在绑定设备';
    case CommercialAccessStage.RefreshingGrant: return '正在刷新设备授权';
    case CommercialAccessStage.Authorized: return '已获得投屏授权';
    default: return '尚未激活';
  }
}
