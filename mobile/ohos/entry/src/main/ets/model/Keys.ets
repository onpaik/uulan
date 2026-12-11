import { KeyCode } from '@ohos.multimodalInput.keyCode';

export class KeyCodeMapping {
  scancode: number;
  shift: boolean;

  constructor(scancode: number, shift: boolean) {
    this.scancode = scancode;
    this.shift = shift;
  }
}

export class Keys {
  static readonly ESC: number = 0x01;
  static readonly BACKSPACE: number = 0x0E;
  static readonly TAB: number = 0x0F;
  static readonly ENTER: number = 0x1C;
  static readonly CTRL: number = 0x1D;
  static readonly SHIFT: number = 0x2A;
  static readonly ALT: number = 0x38;
  static readonly SPACE: number = 0x39;
  static readonly KEY_C: number = 0x2E;
  static readonly KEY_V: number = 0x2F;
  static readonly KEY_A: number = 0x1E;
  static readonly KEY_Z: number = 0x2C;
  static readonly SHIFT_RIGHT: number = 0x36;
  static readonly CAPS_LOCK: number = 0x3A;
  static readonly F1: number = 0x3B;
  static readonly F2: number = 0x3C;
  static readonly F3: number = 0x3D;
  static readonly F4: number = 0x3E;
  static readonly F5: number = 0x3F;
  static readonly F6: number = 0x40;
  static readonly F7: number = 0x41;
  static readonly F8: number = 0x42;
  static readonly F9: number = 0x43;
  static readonly F10: number = 0x44;
  static readonly NUM_LOCK: number = 0x45;
  static readonly SCROLL_LOCK: number = 0x46;
  static readonly F11: number = 0x57;
  static readonly F12: number = 0x58;
  static readonly FUNCTION_KEYS: number[] = [
    Keys.F1, Keys.F2, Keys.F3, Keys.F4, Keys.F5, Keys.F6, Keys.F7, Keys.F8, Keys.F9, Keys.F10, Keys.F11, Keys.F12
  ];

  static readonly NUMPAD_0: number = 0x52;
  static readonly NUMPAD_1: number = 0x4F;
  static readonly NUMPAD_2: number = 0x50;
  static readonly NUMPAD_3: number = 0x51;
  static readonly NUMPAD_4: number = 0x4B;
  static readonly NUMPAD_5: number = 0x4C;
  static readonly NUMPAD_6: number = 0x4D;
  static readonly NUMPAD_7: number = 0x47;
  static readonly NUMPAD_8: number = 0x48;
  static readonly NUMPAD_9: number = 0x49;
  static readonly NUMPAD_MULTIPLY: number = 0x37;
  static readonly NUMPAD_SUBTRACT: number = 0x4A;
  static readonly NUMPAD_ADD: number = 0x4E;
  static readonly NUMPAD_DOT: number = 0x53;
  static readonly NUMPAD_ENTER: number = 0xE01C;
  static readonly NUMPAD_DIVIDE: number = 0xE035;
  static readonly NUMPAD_COMMA: number = 0x7E;
  static readonly NUMPAD_EQUALS: number = 0x59;

  static readonly HOME: number = 0xE047;
  static readonly UP: number = 0xE048;
  static readonly PAGE_UP: number = 0xE049;
  static readonly LEFT: number = 0xE04B;
  static readonly RIGHT: number = 0xE04D;
  static readonly END: number = 0xE04F;
  static readonly DOWN: number = 0xE050;
  static readonly PAGE_DOWN: number = 0xE051;
  static readonly INSERT: number = 0xE052;
  static readonly DELETE: number = 0xE053;
  static readonly CTRL_RIGHT: number = 0xE01D;
  static readonly ALT_RIGHT: number = 0xE038;
  static readonly PRINT_SCREEN: number = 0xE037;
  static readonly WIN: number = 0xE05B;
  static readonly WIN_RIGHT: number = 0xE05C;
  static readonly MENU: number = 0xE05D;
  static readonly PAUSE: number = 0xE11D;

  private static readonly LETTER_CODES: number[] = [
    0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
    0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C
  ];
  private static readonly NUMPAD_CODES: number[] = [
    Keys.NUMPAD_0, Keys.NUMPAD_1, Keys.NUMPAD_2, Keys.NUMPAD_3, Keys.NUMPAD_4, Keys.NUMPAD_5,
    Keys.NUMPAD_6, Keys.NUMPAD_7, Keys.NUMPAD_8, Keys.NUMPAD_9
  ];

  static forOhosKeyCode(keyCode: number): number | null {
    if (keyCode >= KeyCode.KEYCODE_A && keyCode <= KeyCode.KEYCODE_Z) {
      return Keys.LETTER_CODES[keyCode - KeyCode.KEYCODE_A];
    }
    if (keyCode >= KeyCode.KEYCODE_1 && keyCode <= KeyCode.KEYCODE_9) {
      return 0x02 + keyCode - KeyCode.KEYCODE_1;
    }
    if (keyCode >= KeyCode.KEYCODE_F1 && keyCode <= KeyCode.KEYCODE_F12) {
      return Keys.FUNCTION_KEYS[keyCode - KeyCode.KEYCODE_F1];
    }
    if (keyCode >= KeyCode.KEYCODE_NUMPAD_0 && keyCode <= KeyCode.KEYCODE_NUMPAD_9) {
      return Keys.NUMPAD_CODES[keyCode - KeyCode.KEYCODE_NUMPAD_0];
    }
    switch (keyCode) {
      case KeyCode.KEYCODE_0: return 0x0B;
      case KeyCode.KEYCODE_MINUS: return 0x0C;
      case KeyCode.KEYCODE_EQUALS: return 0x0D;
      case KeyCode.KEYCODE_LEFT_BRACKET: return 0x1A;
      case KeyCode.KEYCODE_RIGHT_BRACKET: return 0x1B;
      case KeyCode.KEYCODE_BACKSLASH: return 0x2B;
      case KeyCode.KEYCODE_SEMICOLON: return 0x27;
      case KeyCode.KEYCODE_APOSTROPHE: return 0x28;
      case KeyCode.KEYCODE_GRAVE: return 0x29;
      case KeyCode.KEYCODE_COMMA: return 0x33;
      case KeyCode.KEYCODE_PERIOD: return 0x34;
      case KeyCode.KEYCODE_SLASH: return 0x35;
      case KeyCode.KEYCODE_DEL: return Keys.BACKSPACE;
      case KeyCode.KEYCODE_FORWARD_DEL: return Keys.DELETE;
      case KeyCode.KEYCODE_DPAD_CENTER:
      case KeyCode.KEYCODE_ENTER: return Keys.ENTER;
      case KeyCode.KEYCODE_TAB: return Keys.TAB;
      case KeyCode.KEYCODE_ESCAPE: return Keys.ESC;
      case KeyCode.KEYCODE_SPACE: return Keys.SPACE;
      case KeyCode.KEYCODE_DPAD_UP: return Keys.UP;
      case KeyCode.KEYCODE_DPAD_DOWN: return Keys.DOWN;
      case KeyCode.KEYCODE_DPAD_LEFT: return Keys.LEFT;
      case KeyCode.KEYCODE_DPAD_RIGHT: return Keys.RIGHT;
      case KeyCode.KEYCODE_MOVE_HOME: return Keys.HOME;
      case KeyCode.KEYCODE_MOVE_END: return Keys.END;
      case KeyCode.KEYCODE_PAGE_UP: return Keys.PAGE_UP;
      case KeyCode.KEYCODE_PAGE_DOWN: return Keys.PAGE_DOWN;
      case KeyCode.KEYCODE_INSERT: return Keys.INSERT;
      case KeyCode.KEYCODE_SYSRQ: return Keys.PRINT_SCREEN;
      case KeyCode.KEYCODE_BREAK: return Keys.PAUSE;
      case KeyCode.KEYCODE_MENU: return Keys.MENU;
      case KeyCode.KEYCODE_CAPS_LOCK: return Keys.CAPS_LOCK;
      case KeyCode.KEYCODE_NUM_LOCK: return Keys.NUM_LOCK;
      case KeyCode.KEYCODE_SCROLL_LOCK: return Keys.SCROLL_LOCK;
      case KeyCode.KEYCODE_SHIFT_LEFT: return Keys.SHIFT;
      case KeyCode.KEYCODE_SHIFT_RIGHT: return Keys.SHIFT_RIGHT;
      case KeyCode.KEYCODE_CTRL_LEFT: return Keys.CTRL;
      case KeyCode.KEYCODE_CTRL_RIGHT: return Keys.CTRL_RIGHT;
      case KeyCode.KEYCODE_ALT_LEFT: return Keys.ALT;
      case KeyCode.KEYCODE_ALT_RIGHT: return Keys.ALT_RIGHT;
      case KeyCode.KEYCODE_META_LEFT: return Keys.WIN;
      case KeyCode.KEYCODE_META_RIGHT: return Keys.WIN_RIGHT;
      case KeyCode.KEYCODE_NUMPAD_DOT: return Keys.NUMPAD_DOT;
      case KeyCode.KEYCODE_NUMPAD_ADD: return Keys.NUMPAD_ADD;
      case KeyCode.KEYCODE_NUMPAD_SUBTRACT: return Keys.NUMPAD_SUBTRACT;
      case KeyCode.KEYCODE_NUMPAD_MULTIPLY: return Keys.NUMPAD_MULTIPLY;
      case KeyCode.KEYCODE_NUMPAD_DIVIDE: return Keys.NUMPAD_DIVIDE;
      case KeyCode.KEYCODE_NUMPAD_ENTER: return Keys.NUMPAD_ENTER;
      case KeyCode.KEYCODE_NUMPAD_COMMA: return Keys.NUMPAD_COMMA;
      case KeyCode.KEYCODE_NUMPAD_EQUALS: return Keys.NUMPAD_EQUALS;
      case KeyCode.KEYCODE_VOLUME_MUTE:
      case KeyCode.KEYCODE_MUTE: return 0xE020;
      case KeyCode.KEYCODE_VOLUME_DOWN: return 0xE02E;
      case KeyCode.KEYCODE_VOLUME_UP: return 0xE030;
      case KeyCode.KEYCODE_MEDIA_PLAY_PAUSE: return 0xE022;
      case KeyCode.KEYCODE_MEDIA_STOP: return 0xE024;
      case KeyCode.KEYCODE_MEDIA_PREVIOUS: return 0xE010;
      case KeyCode.KEYCODE_MEDIA_NEXT: return 0xE019;
      default: return null;
    }
  }

  static isModifierKeyCode(keyCode: number): boolean {
    return keyCode === KeyCode.KEYCODE_CTRL_LEFT || keyCode === KeyCode.KEYCODE_CTRL_RIGHT ||
      keyCode === KeyCode.KEYCODE_ALT_LEFT || keyCode === KeyCode.KEYCODE_ALT_RIGHT ||
      keyCode === KeyCode.KEYCODE_SHIFT_LEFT || keyCode === KeyCode.KEYCODE_SHIFT_RIGHT ||
      keyCode === KeyCode.KEYCODE_META_LEFT || keyCode === KeyCode.KEYCODE_META_RIGHT;
  }

  private static readonly ROW1: string = '1234567890-=';
  private static readonly ROW1_SHIFT: string = '!@#$%^&*()_+';
  private static readonly ROW1_CODES: number[] = [
    0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D
  ];

  private static readonly ROW2: string = 'qwertyuiop[]';
  private static readonly ROW2_SHIFT: string = 'QWERTYUIOP{}';
  private static readonly ROW2_CODES: number[] = [
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B
  ];

  private static readonly ROW3: string = "asdfghjkl;'`";
  private static readonly ROW3_SHIFT: string = 'ASDFGHJKL:"~';
  private static readonly ROW3_CODES: number[] = [
    0x1E, 0x1F, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29
  ];

  private static readonly ROW4: string = '\\zxcvbnm,./';
  private static readonly ROW4_SHIFT: string = '|ZXCVBNM<>?';
  private static readonly ROW4_CODES: number[] = [
    0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x32, 0x33, 0x34, 0x35
  ];

  static forChar(ch: string): KeyCodeMapping | null {
    if (ch === ' ') {
      return new KeyCodeMapping(Keys.SPACE, false);
    }
    if (ch === '\n') {
      return new KeyCodeMapping(Keys.ENTER, false);
    }
    if (ch === '\t') {
      return new KeyCodeMapping(Keys.TAB, false);
    }
    let idx = Keys.ROW1.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW1_CODES[idx], false);
    idx = Keys.ROW1_SHIFT.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW1_CODES[idx], true);

    idx = Keys.ROW2.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW2_CODES[idx], false);
    idx = Keys.ROW2_SHIFT.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW2_CODES[idx], true);

    idx = Keys.ROW3.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW3_CODES[idx], false);
    idx = Keys.ROW3_SHIFT.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW3_CODES[idx], true);

    idx = Keys.ROW4.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW4_CODES[idx], false);
    idx = Keys.ROW4_SHIFT.indexOf(ch);
    if (idx >= 0) return new KeyCodeMapping(Keys.ROW4_CODES[idx], true);

    return null;
  }
}
