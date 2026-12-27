import sc from 'libsuperconnect.so';
import type { SourceCaptureEvent } from 'libsuperconnect.so';
import {
  CAPABILITY_MEDIA_HOST, CAPABILITY_PROJECTION_MIRROR, CAPABILITY_TRANSPORT_TCP,
} from '../../../session/CoreCapabilityContract';
import {
  INTENT_INPUT_VIEW_ONLY_BIT, INTENT_ROLE_SOURCE_BIT, INTENT_SINK_WINDOWED_BIT,
  INTENT_SOURCE_MIRROR_BIT, INTENT_TOPOLOGY_DIRECT_BIT, INTENT_TRANSPORT_RELIABLE_BIT,
} from '../../../session/CoreCapabilityIntentV2Contract';
import { ProductCapabilityProfileV2 } from '../../../session/CapabilityIntentProfileV2WireCodec';
import { Session } from '../../../session/Session';
import type { AuthGate } from '../../../session/Session';
import {
  CoreSessionMediaRole, CoreSessionSide,
} from '../../../session/CoreSessionContract';
import { SourceTcpSocketOwner } from '../../../transport/SourceTcpSocketOwner';
import { SourceVideoWorkQueue } from '../SourceVideoWorkQueue';
import type { SourceVideoWorkItem } from '../SourceVideoWorkQueue';
import {
  SourceConnectionRecoveryDriver,
  SourceMediaRecoveryDriver,
} from './SourceRecoveryDriver';
import type { SourceRecoveryEndpoint } from './SourceRecoveryDriver';
import { SourceNetworkPathOwner } from './SourceNetworkPathOwner';
import { SourceBackgroundTaskOwner } from '../../SourceBackgroundTaskOwner';
import { SourceConnectionFailure } from '../../../session/SourceRecoveryRuntime';
import { KeyframeRequestReason } from '../RecoveryAnchorTransaction';
import type { RecoveryAnchorIdentity } from '../RecoveryAnchorTransaction';

export interface SourceConnectionHooks {
  status: (state: string, detail: string) => void;
  log: (message: string) => void;
}

function sourceProfile(): ProductCapabilityProfileV2 {
  const profile: ProductCapabilityProfileV2 | null = ProductCapabilityProfileV2.create({
    localRoleBits: INTENT_ROLE_SOURCE_BIT,
    sourceTopologyBits: INTENT_SOURCE_MIRROR_BIT,
    sinkPresentationBits: INTENT_SINK_WINDOWED_BIT,
    inputPolicyBits: INTENT_INPUT_VIEW_ONLY_BIT,
    transportPreferenceBits: INTENT_TRANSPORT_RELIABLE_BIT,
    topologyBits: INTENT_TOPOLOGY_DIRECT_BIT,
  });
  if (profile === null) { throw new Error('invalid source capability profile'); }
  return profile;
}

/** Source composition root: TCP dial, canonical Session owner, then capture after Ready. */
export class SourceConnectionOwner {
  private static nextGeneration: number = 1;
  // The native module registers one TSFN per environment. A role switch replaces
  // AppEnvironment, so a bound method on an individual owner cannot be the TSFN.
  private static captureOwner: SourceConnectionOwner | null = null;
  private static readonly deliverCapture = (event: SourceCaptureEvent): void => {
    const owner: SourceConnectionOwner | null = SourceConnectionOwner.captureOwner;
    if (owner !== null) { owner.onCapture(event); }
    else if (event.type === 'video') { new Uint8Array(event.data).fill(0); }
  };
  private readonly hooks: SourceConnectionHooks;
  private readonly auth: AuthGate;
  private readonly profile: ProductCapabilityProfileV2 = sourceProfile();
  private socket: SourceTcpSocketOwner | null = null;
  private transportClose: Promise<void> | null = null;
  private session: Session | null = null;
  private ready: Promise<void> | null = null;
  private readyResolve: (() => void) | null = null;
  private readyReject: ((reason?: Error) => void) | null = null;
  private active: boolean = false;
  private finalState: string = 'idle';
  private finalDetail: string = '';
  private stopSerial: number = 0;
  private captureActive: boolean = false;
  private streamEpoch: number = 0;
  private sourceFrameID: number = 0;
  private accessUnitSeq: number = 0;
  private videoQueue: SourceVideoWorkQueue | null = null;
  private connectionRecovery: SourceConnectionRecoveryDriver | null = null;
  private networkPath: SourceNetworkPathOwner | null = null;
  private mediaRecovery: SourceMediaRecoveryDriver | null = null;
  private dialAttempt: number = 0;
  private captureWidth: number = 0;
  private captureHeight: number = 0;
  private readonly backgroundTask: SourceBackgroundTaskOwner | null;
  private stopCompletion: Promise<void> | null = null;

  constructor(auth: AuthGate, hooks: SourceConnectionHooks,
              backgroundTask: SourceBackgroundTaskOwner | null = null) {
    this.auth = auth; this.hooks = hooks; this.backgroundTask = backgroundTask;
  }

  async start(address: string, port: number, width: number, height: number): Promise<boolean> {
    const beforeWait: number = this.stopSerial;
    const pendingStop: Promise<void> | null = this.stopCompletion;
    if (pendingStop !== null) { await pendingStop; }
    if (this.active || beforeWait !== this.stopSerial) { return false; }
    this.active = true;
    this.finalState = 'idle'; this.finalDetail = '已停止共享';
    this.captureWidth = width; this.captureHeight = height;
    this.streamEpoch = SourceConnectionOwner.allocateGeneration();
    const epoch: number = this.streamEpoch;
    this.hooks.status('connecting', '正在连接接收设备');
    this.ready = new Promise<void>((resolve: () => void,
                                    reject: (reason?: Error) => void): void => {
      this.readyResolve = resolve; this.readyReject = reject;
    });
    this.connectionRecovery = new SourceConnectionRecoveryDriver({
      dial: (attempt: number, endpoint: SourceRecoveryEndpoint): void => {
        this.openAttempt(attempt, endpoint);
      },
      cancelAttempt: (attempt: number): void => {
        if (this.dialAttempt === attempt) { this.closeTransport(); }
      },
      closeSession: (_session: number): void => { this.closeTransport(); },
      recovering: (_reason: number): void => { this.hooks.status('recovering', '正在恢复连接'); },
      connected: (session: number): void => {
        this.hooks.status('tcp_connected', '正在确认设备身份。首次连接时，请在接收设备上确认。');
        this.createSession(session);
      },
      terminal: (_reason: number): void => {
        // Leave the Core effect callback before closing its runtime. The Ready waiter
        // may already have resolved, so expiry must also retire an active capture.
        Promise.resolve().then((): void => {
          if (this.active && this.streamEpoch === epoch) {
            this.fail('连接已中断，共享已停止。请确认两台设备仍在同一网络后重试。');
          }
        });
      },
    });
    this.networkPath = new SourceNetworkPathOwner({
      pathChanged: (generation: number, available: boolean, defaultRouteReady: boolean): void => {
        this.connectionRecovery?.pathChanged(generation, available, defaultRouteReady);
      },
      log: (message: string): void => { this.hooks.log(message); },
    });
    try {
      this.connectionRecovery.start({ address: address, port: port });
      if (!this.networkPath.start()) {
        this.hooks.status('recovering', '等待系统网络状态');
      }
      await this.waitReady();
      if (!this.active || this.streamEpoch !== epoch) { return false; }
      if (this.session?.isSourceReady() !== true) { throw new Error('source session retired'); }
      const started: boolean = await this.startCaptureForSession(this.session);
      if (!started && this.active && this.streamEpoch === epoch) {
        this.finalState = 'error'; this.finalDetail = '授权前连接已中断，请重新连接。';
        await this.stop();
      }
      return started;
    } catch (error) {
      if (this.active && this.streamEpoch === epoch) {
        this.finalState = 'error';
        this.finalDetail = '未能连接。请检查地址、端口和配对确认，然后重试。';
        await this.stop();
      }
      return false;
    }
  }

  private fail(detail: string): void {
    if (!this.active) { return; }
    this.finalState = 'error'; this.finalDetail = detail;
    this.stop().catch((_error: Object): void => { this.hooks.log('source cleanup failed'); });
  }

  async stop(): Promise<void> {
    this.stopSerial++;
    const pendingStop: Promise<void> | null = this.stopCompletion;
    if (pendingStop !== null) { await pendingStop; return; }
    if (!this.active && this.socket === null && this.session === null) { return; }
    const completion: Promise<void> = this.completeStop();
    this.stopCompletion = completion;
    try { await completion; }
    finally { if (this.stopCompletion === completion) { this.stopCompletion = null; } }
  }

  private async completeStop(): Promise<void> {
    this.active = false;
    if (SourceConnectionOwner.captureOwner === this) { SourceConnectionOwner.captureOwner = null; }
    this.videoQueue?.close(); this.videoQueue = null;
    if (this.captureActive) {
      this.captureActive = false;
      try { sc.stopSourceCapture(); } catch (error) { this.hooks.log('capture stop failed'); }
    }
    this.networkPath?.stop(); this.networkPath = null;
    try { this.connectionRecovery?.stop(); }
    catch (_error) { this.hooks.log('source recovery shutdown failed'); }
    this.connectionRecovery = null;
    try { await this.backgroundTask?.stop(); }
    catch (error) { this.hooks.log('source background task stop failed'); }
    await this.closeTransport();
    this.readyReject?.(new Error('source stopped'));
    this.ready = null; this.readyResolve = null; this.readyReject = null;
    this.hooks.status(this.finalState, this.finalDetail);
  }

  private createSession(sessionGeneration: number): void {
    const socket: SourceTcpSocketOwner | null = this.socket;
    if (!this.active || socket === null || this.session !== null) { return; }
    const session: Session = new Session(
      (bytes: Uint8Array): void => { socket.send(bytes); },
      (bytes: Uint8Array): Promise<void> => socket.sendCompleted(bytes),
      this.hooks.log,
      CoreSessionSide.Initiator,
      CoreSessionMediaRole.Host,
      (bytes: Uint8Array, keyframe: boolean): Promise<void> => socket.sendMedia(bytes, keyframe),
    );
    const mediaRecovery: SourceMediaRecoveryDriver = new SourceMediaRecoveryDriver(this.streamEpoch, {
      requestKeyframe: (_attempt: number): void => {
        try { sc.requestSourceKeyframe(); }
        catch (error) { this.hooks.log('source keyframe request failed'); }
      },
      recovered: (identity: RecoveryAnchorIdentity): void => {
        this.hooks.log('source media recovery complete frame=' + identity.sourceFrameId);
      },
      fallback: (_reason: number): void => { this.hooks.log('source media recovery fell back to reliable'); },
    });
    this.mediaRecovery = mediaRecovery;
    session.setAuthGate(this.auth);
    session.setCapabilityAuthorization(
      CAPABILITY_MEDIA_HOST | CAPABILITY_PROJECTION_MIRROR | CAPABILITY_TRANSPORT_TCP);
    session.setCapabilityIntentProductProfile(this.profile);
    const current: () => boolean = (): boolean =>
      this.active && this.session === session && this.socket === socket;
    session.onSessionReady = (): void => {
      if (!current()) { return; }
      mediaRecovery.setPeerSupportsRecovery(session.peerMediaRecoveryVersion() === 1);
      this.hooks.status('ready', '已验证接收设备，正在准备画面');
      this.readyResolve?.(); this.readyResolve = null;
      if (this.captureActive) {
        this.reconfigureSession(session).then((configured: boolean): void => {
          if (!current()) { return; }
          if (configured) { this.hooks.status('started', '已恢复屏幕共享'); }
          else { this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown); }
        }).catch((_error: Object): void => {
          if (current()) { this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown); }
        });
      }
    };
    session.onCloseRequested = (): void => {
      if (!current()) { return; }
      this.hooks.status('closing', '连接已结束');
      this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown);
    };
    session.onKeyframeRequested = (_reason: KeyframeRequestReason): void => {
      if (current()) { mediaRecovery.requested(); }
    };
    session.onRecoveryAnchorAccepted = (identity: RecoveryAnchorIdentity): void => {
      if (current()) { mediaRecovery.receiverAccepted(identity); }
    };
    session.onRecoveryAnchorOutput = (identity: RecoveryAnchorIdentity): void => {
      if (current()) { mediaRecovery.receiverOutput(identity); }
    };
    this.session = session;
    // The socket is already connected; this starts the Core initiator and sends canonical hello.
    this.sourceFrameID = 0; this.accessUnitSeq = 0;
    session.setOwnerId(sessionGeneration);
    session.setClientLocalhost(false);
  }

  private openAttempt(attempt: number, endpoint: SourceRecoveryEndpoint): void {
    if (!this.active) { return; }
    this.dialAttempt = attempt;
    let ended: boolean = false;
    const failed: (unreachable: boolean) => void = (unreachable: boolean): void => {
      if (ended || !this.active || this.socket !== socket) { return; }
      ended = true;
      this.hooks.status('recovering', '连接已中断，正在重试');
      this.connectionRecovery?.connectionLost(unreachable
        ? SourceConnectionFailure.NetworkUnreachable : SourceConnectionFailure.NetworkDown);
    };
    const socket: SourceTcpSocketOwner = new SourceTcpSocketOwner({
      connected: (): void => {
        if (!ended && this.active && this.socket === socket) { this.connectionRecovery?.dialSucceeded(attempt); }
      },
      bytes: (value: Uint8Array): void => {
        if (!ended && this.active && this.socket === socket) { this.session?.onBytes(value); }
      },
      failed: (_reason: string): void => { failed(false); },
      closed: (): void => { failed(false); },
    }, this.hooks.log);
    this.socket = socket;
    this.hooks.status('connecting', '正在连接 ' + endpoint.address + ':' + endpoint.port);
    socket.connect(endpoint.address, endpoint.port).catch((_error: Object): void => { failed(true); });
  }

  private async startCaptureForSession(session: Session): Promise<boolean> {
    const configured: boolean = await this.reconfigureSession(session);
    if (!this.active || this.session !== session) { return false; }
    if (!configured || !session.isSourceReady()) {
      this.finalState = 'error'; this.finalDetail = '接收设备暂时无法显示画面，请重新连接。';
      await this.stop(); return false;
    }
    if (this.captureActive) { return true; }
    if (SourceConnectionOwner.captureOwner !== null) {
      this.finalState = 'error'; this.finalDetail = '已有屏幕共享，请先停止再重试。';
      await this.stop(); return false;
    }
    SourceConnectionOwner.captureOwner = this;
    // A thrown binding can leave an allocated picker without a return code. Keep
    // stop ownership until the native call has definitively rejected this start.
    this.captureActive = true;
    let result: number;
    try {
      result = sc.startSourceCapture(
        this.captureWidth, this.captureHeight, this.streamEpoch, SourceConnectionOwner.deliverCapture);
    } catch (_error) {
      this.finalState = 'error'; this.finalDetail = '系统无法打开屏幕选择，请重试。';
      await this.stop(); return false;
    }
    if (result !== 0) {
      this.captureActive = false;
      this.hooks.log('screen picker failed code=' + result);
      this.finalState = 'error'; this.finalDetail = '无法打开系统屏幕选择，请关闭其他录屏后重试。';
      await this.stop(); return false;
    }
    this.hooks.status('awaiting_picker', '等待系统确认屏幕选择');
    return true;
  }

  private async reconfigureSession(session: Session): Promise<boolean> {
    if (!this.active || this.session !== session || !session.isSourceReady()) { return false; }
    if (!await session.sendSourceVideoConfig(this.captureWidth, this.captureHeight, 60)) {
      return false;
    }
    if (!this.active || this.session !== session || !session.isSourceReady()) { return false; }
    // Admit frames only after this socket's configuration write has completed.
    this.videoQueue?.close();
    this.videoQueue = new SourceVideoWorkQueue(
      (item: SourceVideoWorkItem): Promise<void> => this.processCapture(item),
      (reason: string): void => {
        if (!this.active || this.session !== session) { return; }
        this.hooks.log(reason);
        this.fail('画面发送中断。请检查网络后重试。');
      });
    if (this.captureActive) {
      try { sc.requestSourceKeyframe(); } catch (error) {}
    }
    return true;
  }

  private async closeTransport(): Promise<void> {
    const pending: Promise<void> | null = this.transportClose;
    const session: Session | null = this.session;
    this.session = null;
    this.videoQueue?.close(); this.videoQueue = null;
    const mediaRecovery: SourceMediaRecoveryDriver | null = this.mediaRecovery;
    this.mediaRecovery = null;
    const socket: SourceTcpSocketOwner | null = this.socket;
    this.socket = null;
    // Detach and retire logical owners synchronously. A recovery retry may install its next
    // socket before the previous native close Promise settles; queue the exact detached socket
    // behind that Promise instead of returning early and leaking the retry generation.
    try { mediaRecovery?.close(); } catch (_error) { this.hooks.log('source media cleanup failed'); }
    try { session?.dispose(); } catch (_error) { this.hooks.log('source session cleanup failed'); }
    const release: () => Promise<void> = async (): Promise<void> => {
      if (socket !== null) { await socket.close(); }
    };
    const close: Promise<void> = pending === null
      ? release()
      : pending.then(release, release);
    this.transportClose = close;
    try { await close; }
    finally { if (this.transportClose === close) this.transportClose = null; }
  }

  private static allocateGeneration(): number {
    const generation: number = SourceConnectionOwner.nextGeneration;
    if (!Number.isSafeInteger(generation) || generation <= 0 || generation >= 9007199254740991) {
      throw new Error('source session generation exhausted');
    }
    SourceConnectionOwner.nextGeneration = generation + 1;
    return generation;
  }

  private async waitReady(): Promise<void> {
    const pending: Promise<void> | null = this.ready;
    if (pending === null) { throw new Error('source Ready waiter unavailable'); }
    let timeout: number = -1;
    try {
      await Promise.race([
        pending,
        new Promise<void>((_resolve: () => void, reject: (reason?: Object) => void): void => {
          timeout = setTimeout((): void => { reject(new Error('source Ready timeout')); }, 15000);
        }),
      ]);
    } finally {
      if (timeout >= 0) clearTimeout(timeout);
    }
  }

  private readonly onCapture = (event: SourceCaptureEvent): void => {
    if (!this.active || !this.captureActive || event.generation !== this.streamEpoch) {
      if (event.type === 'video') { new Uint8Array(event.data).fill(0); }
      return;
    }
    if (event.type === 'state') {
      const detail: string = event.state === 'error'
        ? '屏幕共享失败，系统错误码 ' + event.errorCode
        : 'screen capture state=' + event.code;
      this.hooks.log(detail);
      if (event.state === 'started') { this.hooks.status('started', '对方仅可观看，随时可以停止。'); }
      if (event.state === 'started' && this.backgroundTask !== null) {
        const captureEpoch: number = this.streamEpoch;
        this.backgroundTask.start().then((started: boolean): void => {
          if (!started && this.active && this.captureActive && this.streamEpoch === captureEpoch) {
            this.fail('后台屏幕共享不可用，已停止共享');
          }
        }).catch((error: Object): void => {
          if (!this.active || !this.captureActive || this.streamEpoch !== captureEpoch) { return; }
          this.fail('后台屏幕共享不可用，已停止共享');
        });
      }
      if (event.state === 'error' || event.state === 'canceled' || event.state === 'stopped' ||
          event.state === 'interrupted' || event.state === 'stopped_by_call' ||
          event.state === 'stopped_by_user_switches') {
        this.finalState = event.state;
        this.finalDetail = event.state === 'error' ? '系统无法共享屏幕。请关闭其他录屏后重试。'
          : event.state === 'canceled' ? '已取消屏幕选择。' : '系统已停止共享。';
        this.captureActive = false;
        this.stop().catch((error: Object): void => { this.hooks.log('source terminal cleanup failed'); });
      }
      return;
    }
    // The native event bridge gives each callback its own ArrayBuffer. Transfer its
    // view to the bounded queue; every completion and drop clears it in place.
    const bytes: Uint8Array = new Uint8Array(event.data);
    const queue: SourceVideoWorkQueue | null = this.videoQueue;
    if (!this.active || !this.captureActive || this.session?.isSourceReady() !== true || queue === null) {
      bytes.fill(0);
      return;
    }
    queue.enqueue({ generation: event.generation, bytes: bytes,
      keyframe: event.keyframe, ptsUs: event.ptsUs });
  };

  private async processCapture(item: SourceVideoWorkItem): Promise<void> {
    try {
      const session: Session | null = this.session;
      if (!this.active || !this.captureActive || item.generation !== this.streamEpoch ||
          session === null || !session.isSourceReady()) { return; }
      const mediaRecovery: SourceMediaRecoveryDriver | null = this.mediaRecovery;
      const sourceFrameID: number = this.nextSourceFrameID();
      const accessUnitSeq: number = this.nextAccessUnitSeq();
      const recoveryPending: boolean = mediaRecovery?.needsAnchor() === true;
      if (recoveryPending && !item.keyframe) { return; }
      const recovery: RecoveryAnchorIdentity | null = recoveryPending
        ? mediaRecovery?.prepare(sourceFrameID) ?? null : null;
      if (recoveryPending && recovery === null) { return; }
      const sent: boolean = recovery === null
        ? await session.sendVideoAccessUnit(item.bytes, item.keyframe, item.ptsUs,
          sourceFrameID, accessUnitSeq, this.streamEpoch)
        : await session.sendSourceRecoveryAnchorAndVideo(recovery, item.bytes, item.keyframe,
          item.ptsUs, sourceFrameID, accessUnitSeq, this.streamEpoch);
      if (!this.active || this.session !== session) { return; }
      if (recovery !== null && sent) {
        mediaRecovery?.localSubmitted(recovery);
      }
      if (!sent) {
        this.hooks.log('encoded video dropped before authenticated source Ready');
      }
    } finally { item.bytes.fill(0); }
  }

  private nextSourceFrameID(): number {
    if (this.sourceFrameID >= 0xffffffff) { throw new Error('source frame identity exhausted'); }
    this.sourceFrameID += 1;
    return this.sourceFrameID;
  }

  private nextAccessUnitSeq(): number {
    if (this.accessUnitSeq >= 0xffffffff) { throw new Error('source access unit sequence exhausted'); }
    this.accessUnitSeq += 1;
    return this.accessUnitSeq;
  }
}
