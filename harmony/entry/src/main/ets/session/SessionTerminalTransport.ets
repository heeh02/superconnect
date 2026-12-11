/** Best-effort terminal effects with exactly-once transport close ownership. */
export class SessionTerminalTransport {
  private close: () => void;
  private log: (message: string) => void;
  private closeRequested: boolean = false;

  constructor(close: () => void, log: (message: string) => void) {
    this.close = close;
    this.log = log;
  }

  bestEffort(effect: () => void, failure: string): void {
    try { effect(); }
    catch (error) { this.log(failure); }
  }

  effectThenClose(effect: () => void, failure: string): void {
    try { this.bestEffort(effect, failure); }
    finally { this.closeOnce(); }
  }

  closeOnce(): void {
    if (this.closeRequested) { return; }
    this.closeRequested = true;
    try { this.close(); }
    catch (error) { this.log('close transport callback failed'); }
  }
}
