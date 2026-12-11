/**
 * PAID pro-mode "更跟手" ink model (auto_claude only). Holds the user's recent local stroke points with
 * timestamps; the InkOverlay renders them with a fade so handwriting appears instantly — ahead of the
 * host-rendered ink that must ride the encode→net→decode→display loop. The fade clock is STALL-AWARE:
 * while the decoder is frozen waiting for a keyframe, the fade pauses so local ink can't vanish before
 * the real ink reappears (no "ghost gap"). Purely cosmetic. Fed by InputOverlay.onTouch; drawn by InkOverlay.
 */
export class InkPoint {
  x: number = 0;
  y: number = 0;
  t: number = 0;            // wall-clock birth (ms)
  bornPaused: number = 0;   // accumulated stall time at birth — its age excludes stalls that happen after
  constructor(x: number, y: number, t: number, bornPaused: number) {
    this.x = x; this.y = y; this.t = t; this.bornPaused = bornPaused;
  }
}

export class InkStroke {
  pts: InkPoint[] = [];
}

export class InkModel {
  strokes: InkStroke[] = [];
  private cur: InkStroke | null = null;
  /** Called when a new stroke begins, so the InkOverlay can (re)start its render timer on demand. */
  onActivity: (() => void) | null = null;
  /** Returns true while the video is frozen (decoder awaiting a keyframe) — pauses the fade. */
  stallProvider: (() => boolean) | null = null;
  private accumPausedMs: number = 0;
  private stallStartMs: number = 0;

  /** Total stall time observed so far (incl. the ongoing stall); advances the stall-transition bookkeeping. */
  pausedNow(): number {
    const raw: number = Date.now();
    const stalled: boolean = this.stallProvider !== null && this.stallProvider!();
    if (stalled) {
      if (this.stallStartMs === 0) { this.stallStartMs = raw; }
    } else if (this.stallStartMs !== 0) {
      this.accumPausedMs += raw - this.stallStartMs; this.stallStartMs = 0;
    }
    return this.accumPausedMs + (this.stallStartMs !== 0 ? raw - this.stallStartMs : 0);
  }

  isStalled(): boolean { return this.stallProvider !== null && this.stallProvider!(); }

  start(x: number, y: number): void {
    const s = new InkStroke();
    s.pts.push(new InkPoint(x, y, Date.now(), this.pausedNow()));
    this.strokes.push(s);
    this.cur = s;
    while (this.strokes.length > 64) { this.strokes.shift(); }   // cap memory over a long session
    if (this.onActivity !== null) { this.onActivity(); }
  }

  add(x: number, y: number): void {
    if (this.cur !== null) { this.cur.pts.push(new InkPoint(x, y, Date.now(), this.pausedNow())); }
  }

  end(): void { this.cur = null; }   // let it fade on its own

  clear(): void { this.strokes = []; this.cur = null; }

  /** Drop strokes whose last point's stall-excluding age exceeds `fadeMs` (keep the active one). */
  prune(fadeMs: number): void {
    const raw: number = Date.now();
    const pn: number = this.pausedNow();
    const kept: InkStroke[] = [];
    for (let i = 0; i < this.strokes.length; i++) {
      const s = this.strokes[i];
      if (s === this.cur) { kept.push(s); continue; }
      if (s.pts.length === 0) { continue; }
      const last = s.pts[s.pts.length - 1];
      const age: number = (raw - last.t) - (pn - last.bornPaused);
      if (age <= fadeMs) { kept.push(s); }
    }
    this.strokes = kept;
  }
}
