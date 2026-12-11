import sc, {
  CoreDecodedFrame,
  CoreFrameDecoderHandle,
  CoreVideoMetaDecode,
} from 'libsuperconnect.so';

const CORE_ABI_V1: number = 1;
let abiVerified: boolean = false;

function requireAbi(): void {
  if (!abiVerified) {
    if (sc.coreWireAbiVersion() !== CORE_ABI_V1) {
      throw new Error('Rust wire ABI version mismatch');
    }
    abiVerified = true;
  }
}

export function coreEncodeFrame(channel: number, flags: number, payload: Uint8Array): Uint8Array {
  requireAbi();
  return sc.coreEncodeFrame(channel, flags, payload);
}

export class CoreFrameDecoderRuntime {
  private handle: CoreFrameDecoderHandle | null;

  constructor() {
    requireAbi();
    this.handle = sc.coreFrameDecoderNew();
  }

  push(bytes: Uint8Array): CoreDecodedFrame[] {
    if (this.handle === null) { throw new Error('frame decoder is closed'); }
    return sc.coreFrameDecoderPush(this.handle, bytes);
  }

  reset(): void {
    if (this.handle === null) { throw new Error('frame decoder is closed'); }
    sc.coreFrameDecoderReset(this.handle);
  }

  close(): void {
    if (this.handle !== null) {
      sc.coreFrameDecoderFree(this.handle);
      this.handle = null;
    }
  }
}

export function coreEncodeInput(integerFields: Uint32Array, floatFields: Float32Array): Uint8Array {
  requireAbi();
  return sc.coreEncodeInput(integerFields, floatFields);
}

export function coreParseVideoMeta(payload: Uint8Array): CoreVideoMetaDecode {
  requireAbi();
  return sc.coreParseVideoMeta(payload);
}
