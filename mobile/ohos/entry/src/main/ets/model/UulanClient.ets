import { hilog } from '@kit.PerformanceAnalysisKit';
import uulan from 'libuulan_ohos.so';
import { KeyCodeMapping, Keys } from './Keys';
import { SessionEngine } from './SessionEngine';

export { RemoteComboItem } from './Models';

const DOMAIN: number = 0x3200;
const TAG: string = 'UulanClient';

interface KeyStep {
  scancode: number;
  down: boolean;
  delayMs: number;
}

function waitMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

export class UulanClient {
  private static textGeneration: number = 0;
  private static textQueue: Promise<void> = Promise.resolve();

  static sendMouseMove(x: number, y: number): void { uulan.sendMouseMove(x, y); }
  static sendMouseRelative(dx: number, dy: number): void { uulan.sendMouseRelative(dx, dy); }

  static setPlacement(left: number, top: number, width: number, height: number): void {
    uulan.setPlacement(left, top, width, height);
  }

  static setCursorState(normX: number, normY: number, visible: boolean): void {
    uulan.setCursorState(normX, normY, visible);
  }

  static sendMouseButton(button: number, down: boolean, x: number, y: number, here: boolean = false): void {
    uulan.sendMouseButton(button, down, x, y, here);
  }

  static sendScroll(dx: number, dy: number, precise: boolean): void { uulan.sendScroll(dx, dy, precise); }
  static sendKey(scancode: number, down: boolean): void { uulan.sendKey(scancode, down); }

  static shortcutScancode(code: number): number {
    const session = SessionEngine.get().snapshot().session;
    if (!session || session.info.hostOs !== 0 || !session.settings.swapCtrlCmd) return code;
    switch (code) {
      case Keys.CTRL: return Keys.WIN;
      case Keys.CTRL_RIGHT: return Keys.WIN_RIGHT;
      case Keys.WIN: return Keys.CTRL;
      case Keys.WIN_RIGHT: return Keys.CTRL_RIGHT;
      default: return code;
    }
  }

  static cancelPendingText(): void {
    UulanClient.textGeneration++;
  }

  private static enqueueText(task: (gen: number) => Promise<void>): void {
    const generation = UulanClient.textGeneration;
    UulanClient.textQueue = UulanClient.textQueue
      .then(() => task(generation))
      .catch(() => {});
  }

  static sendText(text: string, heldModifiers: number[] = []): string | null {
    if (!text) return null;
    const mappings: KeyCodeMapping[] = [];
    let allAsciiMapped = true;
    for (let i = 0; i < text.length; ++i) {
      const ch = text.charAt(i);
      if (ch === '\r') continue;
      const mapping = Keys.forChar(ch);
      if (mapping === null) {
        allAsciiMapped = false;
        break;
      }
      mappings.push(mapping);
    }

    const modifiers = heldModifiers.slice();
    if (allAsciiMapped) {
      if (mappings.length === 0) return null;
      const steps: KeyStep[] = [];
      for (const mapping of mappings) {
        if (mapping.shift) {
          steps.push({ scancode: Keys.SHIFT, down: true, delayMs: 14 });
          steps.push({ scancode: mapping.scancode, down: true, delayMs: 18 });
          steps.push({ scancode: mapping.scancode, down: false, delayMs: 14 });
          steps.push({ scancode: Keys.SHIFT, down: false, delayMs: 22 });
        } else {
          steps.push({ scancode: mapping.scancode, down: true, delayMs: 18 });
          steps.push({ scancode: mapping.scancode, down: false, delayMs: 22 });
        }
      }
      hilog.info(DOMAIN, TAG, 'sendText: mode=ascii-paced len=%{public}d steps=%{public}d',
        mappings.length, steps.length);
      UulanClient.enqueueText(async (gen: number) => {
        if (gen !== UulanClient.textGeneration) return;
        modifiers.forEach((code: number) => uulan.sendKey(code, false));
        if (modifiers.length > 0) await waitMs(12);
        let shiftHeld = false;
        for (const step of steps) {
          if (gen !== UulanClient.textGeneration) {
            if (shiftHeld) uulan.sendKey(Keys.SHIFT, false);
            return;
          }
          uulan.sendKey(step.scancode, step.down);
          if (step.scancode === Keys.SHIFT) shiftHeld = step.down;
          await waitMs(step.delayMs);
        }
        if (gen !== UulanClient.textGeneration) return;
        modifiers.forEach((code: number) => uulan.sendKey(code, true));
      });
      return null;
    }

    const session = SessionEngine.get().snapshot().session;
    if (!session || !session.settings.clipboard || !session.info.clipboard) {
      hilog.warn(DOMAIN, TAG, 'sendText: clipboard disabled for non-ascii len=%{public}d', text.length);
      return '请先开启剪贴板同步以输入中文或特殊符号';
    }
    const modifier = UulanClient.shortcutScancode(session.info.hostOs === 0 ? Keys.WIN : Keys.CTRL);
    hilog.info(DOMAIN, TAG, 'sendText: mode=clipboard len=%{public}d', text.length);
    UulanClient.enqueueText(async (gen: number) => {
      if (gen !== UulanClient.textGeneration) return;
      modifiers.forEach((code: number) => uulan.sendKey(code, false));
      uulan.sendClipboard(text);
      await waitMs(35);
      if (gen !== UulanClient.textGeneration) return;
      uulan.sendKey(modifier, true);
      await waitMs(14);
      if (gen !== UulanClient.textGeneration) {
        uulan.sendKey(modifier, false);
        return;
      }
      uulan.sendKey(Keys.KEY_V, true);
      await waitMs(18);
      uulan.sendKey(Keys.KEY_V, false);
      await waitMs(14);
      uulan.sendKey(modifier, false);
      if (gen !== UulanClient.textGeneration) return;
      modifiers.forEach((code: number) => uulan.sendKey(code, true));
    });
    return null;
  }

  static sendComboQueued(codes: number[], heldModifiers: number[] = []): void {
    if (codes.length === 0) return;
    const mapped = codes.map((code: number) => UulanClient.shortcutScancode(code));
    const held = new Set<number>(heldModifiers);
    UulanClient.enqueueText(async (gen: number) => {
      if (gen !== UulanClient.textGeneration) return;
      const pressed: number[] = [];
      for (const code of mapped) {
        if (!held.has(code)) {
          uulan.sendKey(code, true);
          pressed.push(code);
        }
      }
      if (pressed.length > 0) await waitMs(18);
      for (let i = pressed.length - 1; i >= 0; --i) {
        uulan.sendKey(pressed[i], false);
      }
      await waitMs(16);
    });
  }

  static requestKeyframe(): void { uulan.requestKeyframe(); }
  static releaseAll(): void { uulan.releaseAll(); }
}
