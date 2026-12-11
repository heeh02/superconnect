import sc, {
  CoreRecordOpenResult, CoreRecordOpenerHandle, CoreRecordSealerHandle,
} from 'libsuperconnect.so';
import { Channel } from '../protocol/FrameCodec';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 96;
const CONTEXT_SIZE: number = 48;
const SECRET_SIZE: number = 32;
const CHALLENGE_SIZE: number = 32;
const MAX_PLAINTEXT: number = 16 * 1024 * 1024;
const DIRECTION_INITIATOR_TO_RESPONDER: number = 1;
const DIRECTION_RESPONDER_TO_INITIATOR: number = 2;

export interface OpenedRecord {
  flags: number;
  payload: Uint8Array;
}

function recordType(channel: number): number {
  switch (channel) {
    case Channel.CONTROL: return 1;
    case Channel.VIDEO: return 2;
    case Channel.INPUT: return 3;
    default: throw new Error('channel has no SC-RECORD-v1 type');
  }
}

function config(pairSecret: Uint8Array, context: Uint8Array, direction: number): Uint8Array {
  if (pairSecret.length !== SECRET_SIZE || context.length !== CONTEXT_SIZE) {
    throw new Error('invalid SC-RECORD-v1 configuration material');
  }
  const raw: Uint8Array = new Uint8Array(CONFIG_SIZE);
  const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, CONFIG_SIZE, true);
  view.setUint32(4, API_VERSION, true);
  raw.set(pairSecret, 8);
  raw.set(context.subarray(8, 40), 40);
  raw.set(context.subarray(40, 48), 72);
  view.setUint32(80, MAX_PLAINTEXT, true);
  view.setUint32(84, 0, true);
  view.setUint8(88, direction);
  return raw;
}

/** Single-session Harmony adapter. All cryptography and replay state live in Rust. */
export class CoreRecordRuntime {
  private sealer: CoreRecordSealerHandle | null = null;
  private opener: CoreRecordOpenerHandle | null = null;

  static responder(pairSecret: Uint8Array,
                   initiatorPeerId: string,
                   responderPeerId: string,
                   responderChallenge: Uint8Array,
                   initiatorChallenge: Uint8Array): CoreRecordRuntime {
    if (sc.coreRecordAbiVersion() !== API_VERSION) {
      throw new Error('SC-RECORD-v1 native ABI mismatch');
    }
    if (responderChallenge.length !== CHALLENGE_SIZE ||
        initiatorChallenge.length !== CHALLENGE_SIZE) {
      throw new Error('invalid SC-RECORD-v1 challenges');
    }
    const context: Uint8Array = sc.coreRecordContextDerive(
      initiatorPeerId, responderPeerId, responderChallenge, initiatorChallenge,
    );
    try {
      if (context.length !== CONTEXT_SIZE ||
          new DataView(context.buffer, context.byteOffset, context.byteLength).getUint32(0, true) !==
            CONTEXT_SIZE) {
        throw new Error('invalid SC-RECORD-v1 context output');
      }
      return new CoreRecordRuntime(pairSecret, context,
        DIRECTION_RESPONDER_TO_INITIATOR, DIRECTION_INITIATOR_TO_RESPONDER);
    } finally {
      context.fill(0);
    }
  }

  private constructor(pairSecret: Uint8Array, context: Uint8Array,
                      sealDirection: number, openDirection: number) {
    const sealConfig: Uint8Array = config(pairSecret, context, sealDirection);
    const openConfig: Uint8Array = config(pairSecret, context, openDirection);
    try {
      this.sealer = sc.coreRecordSealerNew(sealConfig);
      this.opener = sc.coreRecordOpenerNew(openConfig);
    } catch (e) {
      this.dispose();
      throw new Error('SC-RECORD-v1 native handle creation failed');
    } finally {
      sealConfig.fill(0);
      openConfig.fill(0);
    }
  }

  seal(channel: number, flags: number, plaintext: Uint8Array): Uint8Array {
    const handle: CoreRecordSealerHandle | null = this.sealer;
    if (handle === null) { throw new Error('SC-RECORD-v1 sealer is closed'); }
    return sc.coreRecordSeal(handle, recordType(channel), flags, plaintext);
  }

  open(channel: number, record: Uint8Array): OpenedRecord {
    const handle: CoreRecordOpenerHandle | null = this.opener;
    if (handle === null) { throw new Error('SC-RECORD-v1 opener is closed'); }
    const opened: CoreRecordOpenResult = sc.coreRecordOpen(handle, recordType(channel), record);
    return { flags: opened.flags, payload: opened.payload };
  }

  dispose(): void {
    if (this.sealer !== null) {
      sc.coreRecordSealerFree(this.sealer);
      this.sealer = null;
    }
    if (this.opener !== null) {
      sc.coreRecordOpenerFree(this.opener);
      this.opener = null;
    }
  }
}
