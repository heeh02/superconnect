import { InputSender } from './Sender';
import { InputType, InputTool, InputEvent } from '../protocol/InputCodec';
import { KeyCode } from '@kit.InputKit';

// Physical keyboard + soft-keyboard (IME) → Mac, mirroring the keyboard concern that was
// inline in Index.ets. Every physical key is forwarded RAW (keycode + modifier flags) so the
// MAC's own input method composes (typing/delete/shortcuts unified); Caps switches the Mac
// input source (Control+Space); soft-keyboard insert/delete become committed text / a
// Backspace keystroke. All sends go through the InputSender seam.
export class KeyboardHandler {
  private sender: InputSender;
  private metaHeld: boolean = false;   // ⊙ (Meta/Super) held → maps to macOS Option (as a FLAG, not a key)
  private capsDown: boolean = false;   // de-bounce: Caps auto-repeat must not flap the Mac input source

  constructor(sender: InputSender) { this.sender = sender; }

  /** Clear latched modifier state — call when the controlling session ends / IME focus is lost, so a
   *  ⊙ held at disconnect can't leave a stale Option flag riding the first key of the next session. */
  reset(): void { this.metaHeld = false; this.capsDown = false; }

  private modFlags(e: KeyEvent): number {
    let f: number = 0;
    if (e.getModifierKeyState !== undefined) {
      if (e.getModifierKeyState(['shift'])) { f |= 0x01; }
      if (e.getModifierKeyState(['ctrl'])) { f |= 0x02; }
      if (e.getModifierKeyState(['alt'])) { f |= 0x04; }
    }
    if (this.metaHeld) { f |= 0x08; }
    return f;
  }

  private sendKey(type: number, keyCode: number, flags: number): void {
    const ev: InputEvent = {
      type: type, tool: InputTool.Finger, buttons: 0, flags: flags,
      timestampMs: Date.now(), x: 0, y: 0, pressure: 0, tiltX: 0, tiltY: 0,
      scrollX: 0, scrollY: 0, keyCode: keyCode & 0xffff, pointerId: 0,
    };
    this.sender.sendInput(ev);
  }

  /** onKeyPreIme delegate — returns true when consumed (so the tablet IME never composes). */
  onKeyPreIme(e: KeyEvent): boolean {
    if (e.keySource !== KeySource.Keyboard) { return false; }
    if (e.keyCode === KeyCode.KEYCODE_CAPS_LOCK) {
      // Switch the Mac input source ONCE per physical press (Control+Space). Without the capsDown
      // de-bounce, a held Caps auto-repeats Down events and flaps the input source repeatedly.
      if (e.type === KeyType.Down && !this.capsDown) {
        this.capsDown = true;
        this.sendKey(InputType.KeyDown, KeyCode.KEYCODE_SPACE, 0x02); // Space + Control
        this.sendKey(InputType.KeyUp, KeyCode.KEYCODE_SPACE, 0x02);
      } else if (e.type === KeyType.Up) {
        this.capsDown = false;
      }
      return true;
    }
    if (e.keyCode === KeyCode.KEYCODE_META_LEFT || e.keyCode === KeyCode.KEYCODE_META_RIGHT) {
      // ⊙ is a PURE modifier-arming key: track it and let it ride as the 0x08 flag on the NEXT key
      // (→ Mac Option). Do NOT forward the META keycode itself — that posts a real standalone Option
      // keyDown on the Mac that fires Option-alone behaviors and STICKS if the Up is lost on disconnect.
      if (e.type === KeyType.Down) { this.metaHeld = true; }
      else if (e.type === KeyType.Up) { this.metaHeld = false; }
      return true;
    }
    // Only Down/Up are meaningful. Ignore any other KeyType rather than misclassifying it as KeyUp,
    // which could release a held key/modifier mid-shortcut.
    let t: number;
    if (e.type === KeyType.Down) { t = InputType.KeyDown; }
    else if (e.type === KeyType.Up) { t = InputType.KeyUp; }
    else { return true; }
    this.sendKey(t, e.keyCode & 0xffff, this.modFlags(e));
    return true;
  }

  /** Soft-keyboard insert → committed text (return false: don't insert into the field). */
  onWillInsert(info: InsertValue): boolean {
    this.sender.sendText(info.insertValue);
    return false;
  }

  /** 3rd-party IME commit via onChange (skip while still composing a preview). */
  onCommit(value: string, preview?: PreviewText): void {
    if (preview !== undefined && preview.value.length > 0) { return; }
    if (value.length > 0) { this.sender.sendText(value); }
  }

  /** Soft-keyboard backspace/forward-delete → Mac keystroke (return false: keep field empty). */
  onWillDelete(info: DeleteValue): boolean {
    const code: number = (info.direction === TextDeleteDirection.FORWARD)
      ? KeyCode.KEYCODE_FORWARD_DEL : KeyCode.KEYCODE_DEL;
    this.sendKey(InputType.KeyDown, code, 0);
    this.sendKey(InputType.KeyUp, code, 0);
    return false;
  }
}
