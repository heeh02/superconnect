import { display } from '@kit.ArkUI';
import { Callback } from '@ohos.base';
import hilog from '@ohos.hilog';
import { encodeControlCapsUpdate } from './ControlEnvelopeRuntime';
import type { HelloAckCaps } from './SessionWireContract';

/** Owns real display facts and the debounced caps_update platform effect. */
export class SessionDisplayCapabilities {
  private readonly log: (message: string) => void;
  private readonly sendUpdate: (payload: Uint8Array) => void;
  private readonly canAdvertiseUpdate: () => boolean;
  private lastWidth: number = 0;
  private lastHeight: number = 0;
  private refreshRateMaxValue: number = 60;
  private timer: number = -1;
  private readonly onChange: Callback<number> = (_id: number): void => {
    hilog.info(0x0, 'SCDIAG', 'display change event');
    if (this.timer >= 0) { clearTimeout(this.timer); }
    this.timer = setTimeout((): void => {
      this.timer = -1;
      if (!this.canAdvertiseUpdate()) {
        this.log('display changed before capability-ready (no caps_update)');
        return;
      }
      const caps: HelloAckCaps = this.current();
      if (caps.screenWidth === this.lastWidth && caps.screenHeight === this.lastHeight) {
        this.log('caps unchanged ' + caps.screenWidth + 'x' + caps.screenHeight + ' (no send)');
        return;
      }
      const payload: Uint8Array | null = encodeControlCapsUpdate({
        codecs: caps.codecs.reduce((bits: number, codec: string): number =>
          bits | (codec === 'h264' ? 1 : codec === 'hevc' ? 2 : 0), 0),
        screenWidth: caps.screenWidth, screenHeight: caps.screenHeight, scale: caps.scale,
        refreshRate: caps.refreshRate, refreshRateMax: caps.refreshRateMax,
        pen: caps.pen, hdrHlg: caps.hdr?.hlg, hdrPq: caps.hdr?.pq,
      });
      if (payload === null) { throw new Error('caps_update Rust encode failed'); }
      try { this.sendUpdate(payload); } finally { payload.fill(0); }
      this.lastWidth = caps.screenWidth; this.lastHeight = caps.screenHeight;
    }, 400);
  };

  constructor(log: (message: string) => void, sendUpdate: (payload: Uint8Array) => void,
              canAdvertiseUpdate: () => boolean) {
    this.log = log; this.sendUpdate = sendUpdate; this.canAdvertiseUpdate = canAdvertiseUpdate;
    try { display.on('change', this.onChange); }
    catch (e) { this.log('display.on failed ' + JSON.stringify(e)); }
  }

  current(): HelloAckCaps {
    let width: number = 2560; let height: number = 1600;
    let scale: number = 2; let refresh: number = 60; let refreshMax: number = 60;
    try {
      const value: display.Display = display.getDefaultDisplaySync();
      const longEdge: number = Math.max(value.width, value.height);
      const shortEdge: number = Math.min(value.width, value.height);
      const portrait: boolean = value.orientation === display.Orientation.PORTRAIT ||
        value.orientation === display.Orientation.PORTRAIT_INVERTED;
      width = portrait ? shortEdge : longEdge; height = portrait ? longEdge : shortEdge;
      scale = Math.max(1, Math.round(value.densityPixels));
      refresh = value.refreshRate; refreshMax = refresh;
      const rates: number[] | undefined = value.supportedRefreshRates;
      if (rates !== undefined) { for (const rate of rates) refreshMax = Math.max(refreshMax, rate); }
      hilog.info(0x0, 'SCDIAG', 'display caps=%{public}dx%{public}d hz=%{public}d/%{public}d',
        width, height, refresh, refreshMax);
    } catch (e) { this.log('display query failed: ' + JSON.stringify(e)); }
    this.refreshRateMaxValue = refreshMax;
    return { codecs: ['h264'], pen: true, screenWidth: width, screenHeight: height,
      scale: scale, refreshRate: refresh, refreshRateMax: refreshMax, hdr: undefined };
  }

  markAdvertised(caps: HelloAckCaps): void {
    this.lastWidth = caps.screenWidth; this.lastHeight = caps.screenHeight;
  }

  refreshRateMax(): number { return this.refreshRateMaxValue; }

  dispose(): void {
    if (this.timer >= 0) { clearTimeout(this.timer); this.timer = -1; }
    try { display.off('change', this.onChange); } catch (e) { /* best-effort */ }
  }
}
