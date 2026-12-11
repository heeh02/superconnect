import type { ArtifactRecord } from './SessionHandshakeTypes';

/** Overwrite every platform-owned authentication buffer before dropping its reference. */
export function wipeArtifact(record: ArtifactRecord): void {
  record.bytes?.fill(0);
  record.keyPair?.scalar32.fill(0);
  record.keyPair?.pubX963_65.fill(0);
  record.envelope?.encryptedSecret.fill(0);
  record.envelope?.salt.fill(0);
  record.envelope?.nonce.fill(0);
}

/** Single owner for opaque Rust artifact IDs and their platform byte buffers. */
export class SessionArtifactOwner {
  private records: Map<number, ArtifactRecord> = new Map<number, ArtifactRecord>();
  private nextId: number;
  private maxRecords: number;
  private terminal: boolean = false;

  constructor(maxRecords: number, firstId: number = 2) {
    this.maxRecords = maxRecords;
    this.nextId = firstId;
  }

  allocate(record: ArtifactRecord): number {
    if (this.terminal || this.records.size >= this.maxRecords || this.nextId > 1000) {
      wipeArtifact(record);
      throw new Error('session artifact budget exhausted or owner terminal');
    }
    const id: number = this.nextId++;
    this.records.set(id, record);
    return id;
  }

  set(id: number, record: ArtifactRecord): void {
    if (this.terminal || !Number.isSafeInteger(id) || id <= 0 ||
        (this.records.size >= this.maxRecords && !this.records.has(id))) {
      wipeArtifact(record);
      throw new Error('invalid or terminal session artifact owner');
    }
    const previous: ArtifactRecord | undefined = this.records.get(id);
    if (previous !== undefined && previous !== record) { wipeArtifact(previous); }
    this.records.set(id, record);
  }

  get(id: number): ArtifactRecord {
    const record: ArtifactRecord | undefined = this.records.get(id);
    if (record === undefined) { throw new Error('missing session artifact'); }
    return record;
  }

  remove(id: number): void {
    const record: ArtifactRecord | undefined = this.records.get(id);
    if (record === undefined) { return; }
    wipeArtifact(record);
    this.records.delete(id);
  }

  clear(): void {
    this.records.forEach((record: ArtifactRecord): void => { wipeArtifact(record); });
    this.records.clear();
  }

  close(): void {
    this.terminal = true;
    this.clear();
  }
}
