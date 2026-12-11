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
    const pendingStop: Promise<void> | null = this.stopCompletion;
    if (pendingStop !== null) { await pendingStop; }
    if (this.active) { return false; }
    this.active = true;
    this.captureWidth = width; this.captureHeight = height;
    this.streamEpoch = SourceConnectionOwner.allocateGeneration();
    this.videoQueue = new SourceVideoWorkQueue(
      (item: SourceVideoWorkItem): Promise<void> => this.processCapture(item),
      (reason: string): void => {
        this.hooks.status('error', reason);
        this.stop().catch((error: Object): void => { this.hooks.log('source queue stop failed'); });
      });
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
        this.hooks.status('tcp_connected', 'TCP 已连接，等待 Rust Session Ready');
        this.createSession(session);
      },
      terminal: (_reason: number): void => {
        this.hooks.status('error', 'source recovery window expired');
        this.readyReject?.(new Error('source recovery window expired')); this.readyReject = null;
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
      if (!this.active || this.session?.isSourceReady() !== true) { return false; }
      return await this.startCaptureForSession(this.session);
    } catch (error) {
      this.hooks.status('error', 'source start failed ' + JSON.stringify(error));
      await this.stop();
      return false;
    }
  }

  async stop(): Promise<void> {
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
    this.networkPath?.stop();
    this.networkPath = null;
    this.connectionRecovery?.stop();
    this.connectionRecovery = null;
    this.videoQueue?.close();
    this.videoQueue = null;
    if (this.captureActive) {
      this.captureActive = false;
      try { sc.stopSourceCapture(); } catch (error) { this.hooks.log('capture stop failed'); }
    }
    try { await this.backgroundTask?.stop(); }
    catch (error) { this.hooks.log('source background task stop failed'); }
    await this.closeTransport();
    this.readyReject?.(new Error('source stopped'));
    this.ready = null; this.readyResolve = null; this.readyReject = null;
    this.hooks.status('idle', 'source stopped');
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
    session.onSessionReady = (): void => {
      mediaRecovery.setPeerSupportsRecovery(session.peerMediaRecoveryVersion() === 1);
      this.hooks.status('ready', '已完成 Auth→Record→Capability→Ready');
      this.readyResolve?.(); this.readyResolve = null;
      if (this.captureActive) {
        this.reconfigureSession(session).catch((_error: Object): void => {
          this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown);
        });
      }
    };
    session.onCloseRequested = (): void => {
      this.hooks.status('closing', 'Rust session requested close');
      this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown);
    };
    session.onKeyframeRequested = (_reason: KeyframeRequestReason): void => {
      mediaRecovery.requested();
    };
    session.onRecoveryAnchorAccepted = (identity: RecoveryAnchorIdentity): void => {
      mediaRecovery.receiverAccepted(identity);
    };
    session.onRecoveryAnchorOutput = (identity: RecoveryAnchorIdentity): void => {
      mediaRecovery.receiverOutput(identity);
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
    const socket = new SourceTcpSocketOwner({
      connected: (): void => { this.connectionRecovery?.dialSucceeded(attempt); },
      bytes: (value: Uint8Array): void => { this.session?.onBytes(value); },
      failed: (reason: string): void => {
        if (this.socket !== socket) { return; }
        this.hooks.status('recovering', reason);
        this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown);
      },
      closed: (): void => {
        if (this.socket !== socket) { return; }
        this.hooks.status('recovering', 'source TCP closed');
        this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkDown);
      },
    }, this.hooks.log);
    this.socket = socket;
    this.hooks.status('connecting', endpoint.address + ':' + endpoint.port);
    socket.connect(endpoint.address, endpoint.port).catch((_error: Object): void => {
      this.connectionRecovery?.connectionLost(SourceConnectionFailure.NetworkUnreachable);
    });
  }

  private async startCaptureForSession(session: Session): Promise<boolean> {
    if (!await this.reconfigureSession(session)) { await this.stop(); return false; }
    if (this.captureActive) { return true; }
    const result: number = sc.startSourceCapture(
      this.captureWidth, this.captureHeight, this.streamEpoch, this.onCapture);
    if (result !== 0) {
      this.hooks.status('error', 'screen picker failed code=' + result);
      await this.stop(); return false;
    }
    this.captureActive = true;
    this.hooks.status('awaiting_picker', '等待系统确认屏幕选择');
    return true;
  }

  private async reconfigureSession(session: Session): Promise<boolean> {
    if (!this.active || this.session !== session || !session.isSourceReady()) { return false; }
    if (!await session.sendSourceVideoConfig(this.captureWidth, this.captureHeight, 60)) {
      return false;
    }
    if (this.captureActive) {
      try { sc.requestSourceKeyframe(); } catch (error) {}
    }
    return true;
  }

  private async closeTransport(): Promise<void> {
    const pending: Promise<void> | null = this.transportClose;
    const session: Session | null = this.session;
    this.session = null;
    const mediaRecovery: SourceMediaRecoveryDriver | null = this.mediaRecovery;
    this.mediaRecovery = null;
    const socket: SourceTcpSocketOwner | null = this.socket;
    this.socket = null;
    // Detach and retire logical owners synchronously. A recovery retry may install its next
    // socket before the previous native close Promise settles; queue the exact detached socket
    // behind that Promise instead of returning early and leaking the retry generation.
    mediaRecovery?.close();
    session?.dispose();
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
    if (event.generation !== this.streamEpoch) {
      this.hooks.log('stale source capture event ignored generation=' + event.generation);
      return;
    }
    if (event.type === 'state') {
      const detail: string = event.state === 'error'
        ? '屏幕共享失败，系统错误码 ' + event.errorCode
        : 'screen capture state=' + event.code;
      this.hooks.status(event.state, detail);
      if (event.state === 'started' && this.backgroundTask !== null) {
        const captureEpoch: number = this.streamEpoch;
        this.backgroundTask.start().then((started: boolean): void => {
          if (!started && this.active && this.captureActive && this.streamEpoch === captureEpoch) {
            this.hooks.status('error', '后台屏幕共享不可用，已停止共享');
            this.stop().catch((error: Object): void => { this.hooks.log('source lease cleanup failed'); });
          }
        }).catch((error: Object): void => {
          if (!this.active || !this.captureActive || this.streamEpoch !== captureEpoch) { return; }
          this.hooks.status('error', '后台屏幕共享不可用，已停止共享');
          this.stop().catch((stopError: Object): void => { this.hooks.log('source lease cleanup failed'); });
        });
      }
      if (event.state === 'error' || event.state === 'canceled' || event.state === 'stopped' ||
          event.state === 'interrupted' || event.state === 'stopped_by_call' ||
          event.state === 'stopped_by_user_switches') {
        this.captureActive = false;
        this.stop().catch((error: Object): void => { this.hooks.log('source terminal cleanup failed'); });
      }
      return;
    }
    const bytes: Uint8Array = new Uint8Array(event.data).slice();
    new Uint8Array(event.data).fill(0);
    const queue: SourceVideoWorkQueue | null = this.videoQueue;
    if (!this.active || !this.captureActive || this.session?.isSourceReady() !== true || queue === null) {
      bytes.fill(0);
      this.hooks.log('encoded video dropped before authenticated source Ready');
      return;
    }
    queue.enqueue({ generation: event.generation, bytes: bytes,
      keyframe: event.keyframe, ptsUs: event.ptsUs });
  };

  private async processCapture(item: SourceVideoWorkItem): Promise<void> {
    try {
      const session: Session | null = this.session;
      const mediaRecovery: SourceMediaRecoveryDriver | null = this.mediaRecovery;
      const sourceFrameID: number = this.nextSourceFrameID();
      const accessUnitSeq: number = this.nextAccessUnitSeq();
      const recoveryPending: boolean = mediaRecovery?.needsAnchor() === true;
      if (recoveryPending && !item.keyframe) { return; }
      const recovery: RecoveryAnchorIdentity | null = recoveryPending
        ? mediaRecovery?.prepare(sourceFrameID) ?? null : null;
      if (recoveryPending && recovery === null) { return; }
      const sent: boolean = this.active && this.captureActive &&
        item.generation === this.streamEpoch && session !== null && session.isSourceReady()
        ? recovery === null
          ? await session.sendVideoAccessUnit(item.bytes, item.keyframe, item.ptsUs,
            sourceFrameID, accessUnitSeq, this.streamEpoch)
          : await session.sendSourceRecoveryAnchorAndVideo(recovery, item.bytes, item.keyframe,
            item.ptsUs, sourceFrameID, accessUnitSeq, this.streamEpoch)
        : false;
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
