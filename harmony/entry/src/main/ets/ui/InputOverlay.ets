import { InputRouter } from '../input/InputRouter';
import { InkModel } from './InkModel';

/**
 * Transparent full-bleed layer that captures touch + trackpad input and routes it to the
 * InputRouter. A self-contained input-capture module: the parent just mounts it (in fullscreen)
 * with the router and the paused flag — it knows nothing about display mode, the keyboard, or the
 * floating ball, so a change to any of those can't affect input capture (and vice-versa).
 *
 * `focusable(false)` so it never steals key focus from the ImeCatcher. When `disabled` (input
 * paused so the user can drive the tablet's own UI), hit-testing falls through (HitTestMode.None).
 *
 * low-latency mode: when `lowLatency` AND `drawing`, it ALSO mirrors the stroke into the shared InkModel
 * so the InkOverlay can render it locally/instantly (更跟手). Additive — input is still sent unchanged.
 */
@Component
export struct InputOverlay {
  /** Input routing module (pen / trackpad / finger FSMs). */
  router: InputRouter | null = null;
  /** Paused → let touches fall through to the tablet's own UI instead of capturing them. */
  @Prop disabled: boolean = false;
  /** low-latency mode (video_config.lowLatency) — gates the local-ink mirror. */
  @Prop lowLatency: boolean = false;
  /** Handwriting/drawing mode — only then do we mirror local ink. */
  @Prop drawing: boolean = false;
  /** Shared local-ink model the InkOverlay renders (null ⇒ no local ink). */
  inkModel: InkModel | null = null;
  /** The stylus contact id currently being inked locally (-1 = none); mirrors PenHandler.penId so a
   *  resting palm / second finger never starts, restarts, or ends the pen's local stroke. */
  private inkPenId: number = -1;

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor('#00000000')
      .hitTestBehavior(this.disabled ? HitTestMode.None : HitTestMode.Block)
      .onTouch((e: TouchEvent) => { this.feedInk(e); this.router?.onTouch(e); })
      .onMouse((e: MouseEvent) => { this.router?.onMouse(e); })       // trackpad cursor/click/drag
      .onAxisEvent((e: AxisEvent) => { this.router?.onAxis(e); })     // trackpad scroll/pinch
      .focusable(false)   // never steal key focus from the ImeCatcher
  }

  /** Mirror the active STYLUS stroke into the local-ink model (pro-mode + drawing only). Cosmetic.
   *  Gated on sourceTool === Pen exactly like InputRouter, so a finger/palm never paints phantom ink the
   *  host won't back, and a co-present palm's down/up never breaks the pen's stroke; the pen contact is
   *  tracked by id (PenHandler-style) so multi-touch can't restart/abandon it mid-gesture. */
  private feedInk(e: TouchEvent): void {
    const m = this.inkModel;
    if (m === null || !this.lowLatency || !this.drawing) {
      if (m !== null && this.inkPenId >= 0) { m.end(); }   // mode turned off mid-stroke → close it
      this.inkPenId = -1;
      return;
    }
    if (e.sourceTool !== SourceTool.Pen) { return; }   // only the stylus inks; ignore finger/palm/trackpad
    if (e.type === TouchType.Down) {
      if (e.changedTouches !== undefined && e.changedTouches.length > 0) {
        const ct: TouchObject = e.changedTouches[0];
        this.inkPenId = ct.id;
        m.start(ct.x, ct.y);
      }
    } else if (e.type === TouchType.Move) {
      const t: TouchObject | null = this.penTouch(e);
      if (t !== null) { m.add(t.x, t.y); }
    } else {   // Up / Cancel of the pen
      m.end();
      this.inkPenId = -1;
    }
  }

  /** Locate the tracked pen contact in this event (by id), falling back to the changed touch. */
  private penTouch(e: TouchEvent): TouchObject | null {
    if (this.inkPenId >= 0 && e.touches !== undefined) {
      for (const t of e.touches) { if (t.id === this.inkPenId) { return t; } }
    }
    if (e.changedTouches !== undefined && e.changedTouches.length > 0) { return e.changedTouches[0]; }
    return null;
  }
}
