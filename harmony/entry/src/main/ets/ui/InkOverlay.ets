import { InkModel, InkStroke, InkPoint } from './InkModel';
import sc from 'libsuperconnect.so';

const FADE_MS: number = 260;   // ~glass-to-glass loop; host ink catches up by the time local ink fades

/**
 * PAID pro-mode local-ink layer (auto_claude only): a non-interactive Canvas over the video that draws
 * the user's own stroke instantly with a fade, masking the round-trip so handwriting "sticks to the
 * pen". Mounted only in pro-mode; fed via the shared InkModel. HitTestMode.None ⇒ never steals touch
 * (the InputOverlay below still captures + sends input). Cosmetic only.
 */
@Component
export struct InkOverlay {
  model: InkModel | null = null;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private timer: number = -1;

  aboutToDisappear(): void {
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)   // pure overlay — touches fall through to the InputOverlay
      .onReady(() => {
        // Idle-aware: only tick while there is live ink. A new stroke kicks onActivity → ensureTimer;
        // draw() stops the loop once strokes drain (no 60fps full-screen redraw while not drawing).
        if (this.model !== null) {
          this.model.onActivity = () => { this.ensureTimer(); };
          this.model.stallProvider = (): boolean => sc.isAwaitingKeyframe();   // pause the fade while the picture is frozen
        }
        this.draw();   // initial clear
      })
  }

  aboutToAppear(): void { this.ensureTimer(); }   // flush any ink queued before onReady

  private ensureTimer(): void {
    // 8 ms ≈ 120 Hz panel cadence (was 16 ms/60 Hz — on a 120 Hz panel the local ink visibly lagged
    // the pen by up to a full extra frame). Still idle-aware: draw() stops the loop when ink drains.
    if (this.timer < 0) { this.timer = setInterval(() => { this.draw(); }, 8); }
  }

  private draw(): void {
    const ctx = this.ctx;
    ctx.clearRect(0, 0, ctx.width, ctx.height);
    const model = this.model;
    // Keep ticking while STALLED even with no live ink (so we re-evaluate when the picture resumes);
    // otherwise quiesce once strokes drain (no full-screen redraw every frame while idle).
    if (model === null || (model.strokes.length === 0 && !model.isStalled())) {
      if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
      return;
    }
    const raw: number = Date.now();
    const pn: number = model.pausedNow();   // accumulated stall time → ages below EXCLUDE stalls (frozen fade)
    ctx.lineWidth = 4;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    const strokes: InkStroke[] = model.strokes;
    for (let si = 0; si < strokes.length; si++) {
      const pts: InkPoint[] = strokes[si].pts;
      for (let i = 1; i < pts.length; i++) {
        const a: InkPoint = pts[i - 1];
        const b: InkPoint = pts[i];
        const age: number = (raw - b.t) - (pn - b.bornPaused);
        if (age > FADE_MS) { continue; }
        // Neutral soft blue-gray hint at peak ~70% alpha — a predictive tracer, not a faithful preview of
        // the host brush (white-on-white is the worst case). Reads on both light and dark canvases.
        const alpha: number = (1 - age / FADE_MS) * 0.7;
        ctx.strokeStyle = 'rgba(150,162,178,' + alpha.toFixed(3) + ')';
        ctx.beginPath();
        ctx.moveTo(a.x, a.y);
        ctx.lineTo(b.x, b.y);
        ctx.stroke();
      }
    }
    model.prune(FADE_MS);
  }
}
