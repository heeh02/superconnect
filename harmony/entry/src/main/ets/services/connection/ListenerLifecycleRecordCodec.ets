export const LISTENER_API_VERSION: number = 1;
export const LISTENER_CONFIG_SIZE: number = 96;
export const LISTENER_EVENT_SIZE: number = 48;
export const LISTENER_EFFECT_SIZE: number = 64;
export const LISTENER_SNAPSHOT_SIZE: number = 96;
export const LISTENER_MAX_EFFECTS: number = 8;

const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

export interface ListenerWireEvent {
  kind: number;
  route: number;
  endpointGeneration: number;
  attemptId: number;
  timerToken: number;
}

export interface ListenerWireEffect {
  kind: number;
  route: number;
  status: number;
  backoffStep: number;
  endpointGeneration: number;
  attemptId: number;
  timerToken: number;
  delayMs: number;
}

export interface ListenerWireSnapshot {
  running: boolean;
  wirelessObservationGeneration: number;
  wirelessEndpointGeneration: number;
  wiredPhase: number;
  wirelessPhase: number;
  wiredAttemptId: number;
  wirelessAttemptId: number;
  wiredRetryToken: number;
  wirelessRetryToken: number;
  wiredBackoffStep: number;
  wirelessBackoffStep: number;
  nextOperationId: number;
}

function exactU64(value: number, allowZero: boolean = false): boolean {
  return Number.isFinite(value) && Number.isSafeInteger(value) && Math.floor(value) === value &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactU64(value, true)) { throw new Error('invalid listener u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_BASE;
  if (!exactU64(value, true)) { throw new Error('listener u64 exceeds ArkTS exact range'); }
  return value;
}

function routeIsValid(route: number, allowNone: boolean): boolean {
  return route === 1 || route === 2 || (allowNone && route === 0);
}

export function encodeListenerConfig(retryDelaysMs: number[]): Uint8Array {
  if (retryDelaysMs.length === 0 || retryDelaysMs.length > 8) {
    throw new Error('invalid listener retry count');
  }
  let previous: number = 0;
  const raw: Uint8Array = new Uint8Array(LISTENER_CONFIG_SIZE);
  const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, LISTENER_CONFIG_SIZE, true);
  view.setUint32(4, LISTENER_API_VERSION, true);
  view.setUint32(8, 1, true);
  view.setUint32(12, retryDelaysMs.length, true);
  writeU64(view, 16, 1);
  for (let index: number = 0; index < retryDelaysMs.length; index++) {
    const delay: number = retryDelaysMs[index];
    if (!exactU64(delay) || delay > 60000 || delay < previous) {
      throw new Error('invalid listener retry delay');
    }
    writeU64(view, 24 + index * 8, delay);
    previous = delay;
  }
  return raw;
}

export function encodeListenerEvent(event: ListenerWireEvent): Uint8Array {
  if (event.kind < 1 || event.kind > 8 || !routeIsValid(event.route, true) ||
      !exactU64(event.endpointGeneration, true) || !exactU64(event.attemptId, true) ||
      !exactU64(event.timerToken, true)) {
    throw new Error('invalid listener event');
  }
  const raw: Uint8Array = new Uint8Array(LISTENER_EVENT_SIZE);
  const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, LISTENER_EVENT_SIZE, true);
  view.setUint32(4, LISTENER_API_VERSION, true);
  view.setUint32(8, event.kind, true);
  view.setUint32(12, event.route, true);
  writeU64(view, 16, event.endpointGeneration);
  writeU64(view, 24, event.attemptId);
  writeU64(view, 32, event.timerToken);
  return raw;
}

export function decodeListenerEffects(raw: Uint8Array): ListenerWireEffect[] {
  if (raw.length % LISTENER_EFFECT_SIZE !== 0 ||
      raw.length > LISTENER_EFFECT_SIZE * LISTENER_MAX_EFFECTS) {
    throw new Error('invalid Rust listener effect batch');
  }
  const output: ListenerWireEffect[] = [];
  for (let offset: number = 0; offset < raw.length; offset += LISTENER_EFFECT_SIZE) {
    const view: DataView = new DataView(raw.buffer, raw.byteOffset + offset, LISTENER_EFFECT_SIZE);
    if (view.getUint32(0, true) !== LISTENER_EFFECT_SIZE ||
        view.getUint32(4, true) !== LISTENER_API_VERSION || readU64(view, 56) !== 0) {
      throw new Error('invalid Rust listener effect header');
    }
    const effect: ListenerWireEffect = {
      kind: view.getUint32(8, true), route: view.getUint32(12, true),
      status: view.getUint32(16, true), backoffStep: view.getUint32(20, true),
      endpointGeneration: readU64(view, 24), attemptId: readU64(view, 32),
      timerToken: readU64(view, 40), delayMs: readU64(view, 48),
    };
    validateEffect(effect);
    output.push(effect);
  }
  return output;
}

function validateEffect(effect: ListenerWireEffect): void {
  if (effect.kind < 1 || effect.kind > 5 || !routeIsValid(effect.route, effect.kind === 5) ||
      effect.status < 0 || effect.status > 8 || effect.backoffStep > 8) {
    throw new Error('invalid Rust listener effect fields');
  }
  if (effect.kind === 1) {
    if (effect.status !== 0 || effect.attemptId === 0 || effect.timerToken !== 0 ||
        effect.delayMs !== 0 || effect.backoffStep !== 0 ||
        (effect.route === 1 && effect.endpointGeneration !== 0) ||
        (effect.route === 2 && effect.endpointGeneration === 0)) {
      throw new Error('invalid Rust start-listener effect');
    }
  } else if (effect.kind === 2) {
    if (effect.status !== 0 || effect.endpointGeneration !== 0 || effect.attemptId === 0 ||
        effect.timerToken !== 0 || effect.delayMs !== 0 || effect.backoffStep !== 0) {
      throw new Error('invalid Rust stop-listener effect');
    }
  } else if (effect.kind === 3) {
    if (effect.status !== 0 || effect.endpointGeneration !== 0 || effect.attemptId !== 0 ||
        effect.timerToken === 0 || effect.delayMs === 0 || effect.backoffStep !== 0) {
      throw new Error('invalid Rust arm-timer effect');
    }
  } else if (effect.kind === 4) {
    if (effect.status !== 0 || effect.endpointGeneration !== 0 || effect.attemptId !== 0 ||
        effect.timerToken === 0 || effect.delayMs !== 0 || effect.backoffStep !== 0) {
      throw new Error('invalid Rust cancel-timer effect');
    }
  } else if (effect.status === 0) {
    throw new Error('invalid Rust listener status effect');
  }
}

export function decodeListenerSnapshot(raw: Uint8Array): ListenerWireSnapshot {
  if (raw.length !== LISTENER_SNAPSHOT_SIZE) { throw new Error('invalid listener snapshot size'); }
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const running: number = view.getUint32(8, true);
  const wiredEnabled: number = view.getUint32(12, true);
  const wiredPhase: number = view.getUint32(32, true);
  const wirelessPhase: number = view.getUint32(36, true);
  if (view.getUint32(0, true) !== LISTENER_SNAPSHOT_SIZE ||
      view.getUint32(4, true) !== LISTENER_API_VERSION || running > 1 || wiredEnabled !== 1 ||
      wiredPhase < 1 || wiredPhase > 4 || wirelessPhase < 1 || wirelessPhase > 4 ||
      view.getUint32(72, true) > 8 || view.getUint32(76, true) > 8 ||
      readU64(view, 88) !== 0) {
    throw new Error('invalid Rust listener snapshot');
  }
  return {
    running: running === 1,
    wirelessObservationGeneration: readU64(view, 16),
    wirelessEndpointGeneration: readU64(view, 24),
    wiredPhase: wiredPhase, wirelessPhase: wirelessPhase,
    wiredAttemptId: readU64(view, 40), wirelessAttemptId: readU64(view, 48),
    wiredRetryToken: readU64(view, 56), wirelessRetryToken: readU64(view, 64),
    wiredBackoffStep: view.getUint32(72, true),
    wirelessBackoffStep: view.getUint32(76, true),
    nextOperationId: readU64(view, 80),
  };
}
