import socket from '@ohos.net.socket';
import { exactArrayBuffer } from './ExactByteView';
import { OrderedSocketWriter } from './OrderedSocketWriter';

export interface SourceTcpSocketHooks {
  connected: () => void;
  bytes: (value: Uint8Array) => void;
  failed: (reason: string) => void;
  closed: () => void;
}

/** One explicit TCP dial owner. It has no discovery or retry policy. */
export class SourceTcpSocketOwner {
  private readonly hooks: SourceTcpSocketHooks;
  private readonly log: (message: string) => void;
  private connection: socket.TCPSocket | null = null;
  private writer: OrderedSocketWriter | null = null;
  private terminal: boolean = false;
  private closeNotified: boolean = false;
  private readonly onMessage = (value: socket.SocketMessageInfo): void => {
    if (this.terminal) { return; }
    this.hooks.bytes(new Uint8Array(value.message));
  };
  private readonly onClose = (): void => {
    if (!this.terminal) { this.fail('TCP peer closed'); }
  };
  private readonly onError = (error: Object): void => {
    if (!this.terminal) { this.fail('TCP error ' + JSON.stringify(error)); }
  };

  constructor(hooks: SourceTcpSocketHooks, log: (message: string) => void) {
    this.hooks = hooks; this.log = log;
  }

  async connect(address: string, port: number): Promise<void> {
    if (this.connection !== null || this.terminal || !SourceTcpSocketOwner.valid(address, port)) {
      throw new Error('invalid source TCP endpoint or owner state');
    }
    const value: socket.TCPSocket = socket.constructTCPSocketInstance();
    this.connection = value;
    this.writer = new OrderedSocketWriter((bytes: Uint8Array): Promise<void> => value.send({
      data: exactArrayBuffer(bytes),
    }).then((): void => {}));
    value.on('message', this.onMessage);
    value.on('close', this.onClose);
    value.on('error', this.onError);
    try {
      await value.connect({ address: { address: address, port: port, family: 1 }, timeout: 10000 });
      if (this.terminal || this.connection !== value) { return; }
      try { await value.setExtraOptions({ TCPNoDelay: true }); } catch (e) {
        this.log('source TCPNoDelay unavailable: ' + JSON.stringify(e));
      }
      if (this.terminal || this.connection !== value) { return; }
      this.hooks.connected();
    } catch (error) {
      this.fail('TCP connect failed ' + JSON.stringify(error));
      throw error instanceof Error ? error : new Error('TCP connect failed');
    }
  }

  send(bytes: Uint8Array): void {
    const writer: OrderedSocketWriter | null = this.writer;
    if (writer === null || this.terminal) { bytes.fill(0); return; }
    const pending: Promise<void> = writer.submit(bytes);
    pending.catch((error: Object): void => {
      this.fail('TCP send failed ' + JSON.stringify(error));
    });
  }

  /** Source media carries keyframe truth beside the encrypted frame; outer flags are zero. */
  sendMedia(bytes: Uint8Array, keyframe: boolean): Promise<void> {
    const writer: OrderedSocketWriter | null = this.writer;
    if (writer === null || this.terminal) {
      bytes.fill(0); return Promise.reject(new Error('source TCP closed'));
    }
    const pending: Promise<void> | null = writer.submitMedia(bytes, keyframe);
    // A queued P-frame may be dropped to keep the bounded writer healthy. That is a media
    // loss, not a transport failure; a keyframe that cannot be admitted is terminal instead.
    if (pending === null) {
      return keyframe
        ? Promise.reject(new Error('source keyframe send backlog'))
        : Promise.resolve();
    }
    return pending.catch((error: Object): Promise<void> => {
      this.fail('TCP media send failed ' + JSON.stringify(error));
      return Promise.reject(error);
    });
  }

  sendCompleted(bytes: Uint8Array): Promise<void> {
    const writer: OrderedSocketWriter | null = this.writer;
    if (writer === null || this.terminal) { bytes.fill(0); return Promise.reject(new Error('source TCP closed')); }
    return writer.submit(bytes).catch((error: Object): Promise<void> => {
      this.fail('TCP send completion failed ' + JSON.stringify(error));
      return Promise.reject(error);
    });
  }

  async close(): Promise<void> {
    if (this.terminal && this.connection === null) { return; }
    this.terminal = true;
    this.writer?.close();
    const value: socket.TCPSocket | null = this.connection;
    this.connection = null;
    this.writer = null;
    if (value !== null) {
      value.off('message', this.onMessage);
      value.off('close', this.onClose);
      value.off('error', this.onError);
      try { await value.close(); } catch (error) { this.log('source TCP close failed'); }
    }
    this.notifyClosed();
  }

  private fail(reason: string): void {
    if (this.terminal) { return; }
    this.log(reason); this.hooks.failed(reason);
    this.close().catch((error: Object): void => { this.log('source TCP failure close failed'); });
  }

  private notifyClosed(): void {
    if (this.closeNotified) { return; }
    this.closeNotified = true; this.hooks.closed();
  }

  private static valid(address: string, port: number): boolean {
    return /^\d{1,3}(?:\.\d{1,3}){3}$/.test(address) && Number.isInteger(port) &&
      port > 0 && port <= 65535 && address.split('.').every((part: string): boolean => Number(part) <= 255);
  }
}
