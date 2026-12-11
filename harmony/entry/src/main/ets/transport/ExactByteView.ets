/**
 * Return an ArrayBuffer containing exactly the bytes admitted by this view.
 *
 * Harmony socket send accepts ArrayBuffer rather than Uint8Array. Passing
 * `bytes.buffer` directly is only correct when the view spans the complete
 * backing buffer; subarray views would otherwise leak/send prefix and suffix
 * bytes that are not part of the logical record.
 */
export function exactArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const backing: ArrayBuffer = bytes.buffer as ArrayBuffer;
  if (bytes.byteOffset === 0 && bytes.byteLength === backing.byteLength) {
    return backing;
  }

  const copy: Uint8Array = new Uint8Array(bytes.byteLength);
  copy.set(bytes);
  return copy.buffer as ArrayBuffer;
}
