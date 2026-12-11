import { vibrator } from '@kit.SensorServiceKit';
import { PictureLayout, PicturePoint } from './PictureLayout';

export type TouchMode = 'trackpad' | 'direct';

export class TouchInputSink {
  readonly movePointer: (x: number, y: number) => void;
  readonly moveRelative: (dx: number, dy: number) => void;
  readonly mouseButton: (button: number, down: boolean, x: number, y: number, here: boolean) => void;
  readonly scroll: (dx: number, dy: number) => void;
  readonly onLayoutChanged: () => void;

  constructor(movePointer: (x: number, y: number) => void, moveRelative: (dx: number, dy: number) => void,
    mouseButton: (button: number, down: boolean, x: number, y: number, here: boolean) => void,
    scroll: (dx: number, dy: number) => void, onLayoutChanged: () => void) {
    this.movePointer = movePointer;
    this.moveRelative = moveRelative;
    this.mouseButton = mouseButton;
    this.scroll = scroll;
    this.onLayoutChanged = onLayoutChanged;
  }
}

enum TwoFingerIntent {
  Undecided,
  Scroll,
  Pinch
}

const TOUCH_SLOP: number = 8;
const LONG_PRESS_MS: number = 400;
const DOUBLE_TAP_MS: number = 300;
const MULTI_TAP_MS: number = 260;

export class TouchGestureMachine {
  mode: TouchMode = 'trackpad';
  naturalScroll: boolean = true;
  relativeMode: boolean = false;
  pointerX: number = 0.5;
  pointerY: number = 0.5;

  private gainScale: number = 1;
  private fingers: number = 0;
  private maxFingers: number = 0;
  private downTime: number = 0;
  private lastTime: number = 0;
  private lastTapTime: number = 0;
  private downX: number = 0;
  private downY: number = 0;
  private lastX: number = 0;
  private lastY: number = 0;
  private moved: boolean = false;
  private leftDown: boolean = false;
  private panTouch: boolean = false;
  private longPressed: boolean = false;
  private longPressTimer: number = -1;
  private twoIntent: TwoFingerIntent = TwoFingerIntent.Undecided;
  private spreadStart: number = 0;
  private centerStartX: number = 0;
  private centerStartY: number = 0;
  private anchorZoom: number = 1;
  private anchorSpread: number = 0;
  private anchor: PicturePoint = { x: 0.5, y: 0.5 };
  private thirdOrigins: Map<number, PicturePoint> = new Map<number, PicturePoint>();
  private wheelRestX: number = 0;
  private wheelRestY: number = 0;
  private deltaRestX: number = 0;
  private deltaRestY: number = 0;
  private layout: PictureLayout;
  private sink: TouchInputSink;

  constructor(layout: PictureLayout, sink: TouchInputSink) {
    this.layout = layout;
    this.sink = sink;
  }

  get sensitivity(): number {
    return this.gainScale;
  }

  set sensitivity(value: number) {
    this.gainScale = Math.max(0.4, Math.min(2.5, value));
  }

  handleTouch(event: TouchEvent): void {
    const now = Date.now();
    const touches = event.touches;
    if (event.type === TouchType.Cancel) {
      this.cancel();
      return;
    }
    if (event.type === TouchType.Down) {
      if (touches.length === 1 && this.fingers === 0) {
        this.start(touches[0].x, touches[0].y, now);
      } else if (touches.length >= 2) {
        this.startMultiple(touches, now);
      }
      return;
    }
    if (event.type === TouchType.Move) {
      if (touches.length === 1 && this.fingers === 1) {
        this.moveSingle(touches[0].x, touches[0].y, now);
      } else if (touches.length === 2 && this.fingers === 2 && this.maxFingers <= 2) {
        this.moveTwo(touches[0], touches[1], now);
      } else if (this.maxFingers >= 3) {
        for (const touch of touches) {
          const origin = this.thirdOrigins.get(touch.id);
          if (origin && Math.hypot(touch.x - origin.x, touch.y - origin.y) > TOUCH_SLOP) {
            this.moved = true;
          }
        }
      }
      return;
    }
    if (event.type !== TouchType.Up || this.fingers === 0) return;
    const remaining = touches.filter((point: TouchObject) => {
      return !event.changedTouches.some((up: TouchObject) => point.id === up.id);
    });
    this.clearLongPress();
    if (remaining.length > 0) {
      this.fingers = remaining.length;
      if (remaining.length === 1) {
        this.lastX = this.downX = remaining[0].x;
        this.lastY = this.downY = remaining[0].y;
        this.lastTime = now;
        this.panTouch = this.mode === 'direct' && !this.relativeMode && this.layout.zoom > 1;
      }
      return;
    }
    const released = event.changedTouches[0];
    this.finish(released ? released.x : this.lastX, released ? released.y : this.lastY, now);
  }

  cancel(): void {
    this.clearLongPress();
    this.setLeftDown(false);
    this.fingers = 0;
    this.maxFingers = 0;
    this.lastTapTime = 0;
    this.twoIntent = TwoFingerIntent.Undecided;
    this.thirdOrigins.clear();
    this.deltaRestX = this.deltaRestY = 0;
  }

  nudgeRelativeOrPointer(dxVp: number, dyVp: number, dtMs: number): void {
    if (this.relativeMode) {
      const factor = this.sensitivity * 1.8;
      this.deltaRestX += dxVp * factor;
      this.deltaRestY += dyVp * factor;
      const dx = Math.trunc(this.deltaRestX);
      const dy = Math.trunc(this.deltaRestY);
      this.deltaRestX -= dx;
      this.deltaRestY -= dy;
      if (dx || dy) this.sink.moveRelative(dx, dy);
      return;
    }
    const shown = this.layout.shown();
    if (shown.width <= 0 || shown.height <= 0) return;
    const speed = Math.hypot(dxVp, dyVp) / Math.max(1, dtMs);
    const gain = (0.55 + Math.min(1.05, speed * 0.65)) * this.sensitivity;
    this.movePointer(this.pointerX + dxVp * gain / shown.width, this.pointerY + dyVp * gain / shown.height);
  }

  private start(x: number, y: number, now: number): void {
    this.downX = this.lastX = x;
    this.downY = this.lastY = y;
    this.downTime = this.lastTime = now;
    this.fingers = this.maxFingers = 1;
    this.moved = false;
    this.longPressed = false;
    this.panTouch = this.mode === 'direct' && !this.relativeMode && this.layout.zoom > 1;
    if (this.mode === 'trackpad' && now - this.lastTapTime < DOUBLE_TAP_MS) {
      this.lastTapTime = 0;
      this.setLeftDown(true);
    } else {
      if (this.mode === 'direct' && !this.relativeMode && !this.panTouch) this.pointAt(x, y);
      this.longPressTimer = setTimeout(() => this.onLongPress(), LONG_PRESS_MS);
    }
  }

  private startMultiple(touches: TouchObject[], now: number): void {
    if (this.fingers === 0) this.start(touches[0].x, touches[0].y, now);
    this.clearLongPress();
    this.setLeftDown(false);
    this.fingers = touches.length;
    this.maxFingers = Math.max(this.maxFingers, this.fingers);
    this.lastTapTime = 0;
    if (this.fingers === 2) {
      const a = touches[0];
      const b = touches[1];
      this.spreadStart = Math.hypot(a.x - b.x, a.y - b.y);
      this.centerStartX = this.lastX = (a.x + b.x) / 2;
      this.centerStartY = this.lastY = (a.y + b.y) / 2;
      this.lastTime = now;
      this.twoIntent = TwoFingerIntent.Undecided;
      this.wheelRestX = this.wheelRestY = 0;
    } else {
      this.thirdOrigins.clear();
      for (const touch of touches) {
        this.thirdOrigins.set(touch.id, { x: touch.x, y: touch.y });
      }
    }
  }

  private onLongPress(): void {
    this.longPressTimer = -1;
    if (this.fingers !== 1 || this.maxFingers !== 1 || this.moved) return;
    this.longPressed = true;
    const effect: vibrator.VibratePreset = { type: 'preset', effectId: 'haptic.effect.soft', count: 1 };
    const attribute: vibrator.VibrateAttribute = { usage: 'touch' };
    Promise.resolve().then(() => vibrator.startVibration(effect, attribute)).catch(() => {});
    if (this.panTouch) return;
    this.moved = true;
    if (this.mode === 'direct' && !this.relativeMode) {
      this.pointAt(this.downX, this.downY);
      this.click(1);
    } else {
      this.setLeftDown(true);
    }
  }

  private moveSingle(x: number, y: number, now: number): void {
    if (!this.moved && Math.hypot(x - this.downX, y - this.downY) > TOUCH_SLOP) {
      this.moved = true;
      this.clearLongPress();
      if (this.mode === 'direct' && !this.relativeMode && this.maxFingers === 1 &&
        (!this.panTouch || this.longPressed)) {
        this.pointAt(this.downX, this.downY);
        this.setLeftDown(true);
      }
    }
    if (this.moved) {
      const dx = x - this.lastX;
      const dy = y - this.lastY;
      if (this.panTouch && !this.longPressed && !this.relativeMode) {
        this.layout.panX += dx;
        this.layout.panY += dy;
        this.layout.clampPan();
        this.sink.onLayoutChanged();
      } else if (this.mode === 'direct' && !this.relativeMode) {
        this.pointAt(x, y);
      } else {
        this.nudgeRelativeOrPointer(dx, dy, now - this.lastTime);
      }
    }
    this.lastX = x;
    this.lastY = y;
    this.lastTime = now;
  }

  private moveTwo(a: TouchObject, b: TouchObject, now: number): void {
    const x = (a.x + b.x) / 2;
    const y = (a.y + b.y) / 2;
    const spread = Math.hypot(a.x - b.x, a.y - b.y);
    const spreadDelta = Math.abs(spread - this.spreadStart);
    const centerDelta = Math.hypot(x - this.centerStartX, y - this.centerStartY);
    if (this.twoIntent === TwoFingerIntent.Undecided) {
      const pinch = spreadDelta >= 24 && spreadDelta / Math.max(1, this.spreadStart) >= 0.16 &&
        spreadDelta >= centerDelta * 0.7;
      const swipe = centerDelta >= 10 && spreadDelta < centerDelta * 0.65;
      if (pinch) {
        this.twoIntent = TwoFingerIntent.Pinch;
        this.anchor = this.layout.toRemote(this.centerStartX, this.centerStartY);
        this.anchorSpread = this.spreadStart;
        this.anchorZoom = this.layout.zoom;
      } else if (swipe) {
        this.twoIntent = TwoFingerIntent.Scroll;
        if (this.mode === 'direct' && !this.relativeMode) {
          this.pointAt(this.centerStartX, this.centerStartY);
        }
      } else if (spreadDelta > TOUCH_SLOP || centerDelta > TOUCH_SLOP) {
        this.moved = true;
      }
    }

    if (this.twoIntent === TwoFingerIntent.Pinch) {
      this.moved = true;
      this.layout.zoom = this.anchorZoom * spread / Math.max(1, this.anchorSpread);
      const shown = this.layout.shown();
      this.layout.panX += x - (shown.left + this.anchor.x * shown.width);
      this.layout.panY += y - (shown.top + this.anchor.y * shown.height);
      this.layout.clampPan();
      this.sink.onLayoutChanged();
    } else if (this.twoIntent === TwoFingerIntent.Scroll) {
      this.moved = true;
      this.scrollTouch(x - this.lastX, y - this.lastY, now - this.lastTime);
    }
    this.lastX = x;
    this.lastY = y;
    this.lastTime = now;
  }

  private scrollTouch(dx: number, dy: number, dt: number): void {
    const speed = Math.abs(dy) / Math.max(1, dt);
    const boost = speed < 0.6 ? 1 : (speed < 1.2 ? 2 : 3);
    const direction = this.naturalScroll ? 1 : -1;
    if (Math.abs(dy) <= Math.abs(dx) * 2.5) this.wheelRestX -= direction * dx * 3;
    if (Math.abs(dx) <= Math.abs(dy) * 2.5) this.wheelRestY += direction * dy * 3 * boost;
    const x = Math.trunc(this.wheelRestX);
    const y = Math.trunc(this.wheelRestY);
    this.wheelRestX -= x;
    this.wheelRestY -= y;
    if (x || y) this.sink.scroll(x, y);
  }

  private finish(x: number, y: number, now: number): void {
    if (this.leftDown) {
      this.setLeftDown(false);
    } else if (!this.moved && !this.longPressed && this.maxFingers === 3 && now - this.downTime < MULTI_TAP_MS) {
      this.click(2);
    } else if (!this.moved && !this.longPressed && this.maxFingers === 2 && now - this.downTime < MULTI_TAP_MS) {
      this.click(1);
    } else if (!this.moved && this.maxFingers === 1) {
      if (this.mode === 'direct' && !this.relativeMode) this.pointAt(x, y);
      this.click(this.longPressed ? 1 : 0);
      this.lastTapTime = this.longPressed ? 0 : now;
    }
    this.fingers = 0;
    this.thirdOrigins.clear();
  }

  private pointAt(x: number, y: number): void {
    const remote = this.layout.toRemote(x, y);
    this.movePointer(remote.x, remote.y);
  }

  private movePointer(x: number, y: number): void {
    this.pointerX = PictureLayout.clampUnit(x);
    this.pointerY = PictureLayout.clampUnit(y);
    this.sink.movePointer(this.pointerX, this.pointerY);
  }

  private click(button: number): void {
    this.sink.mouseButton(button, true, this.pointerX, this.pointerY, this.relativeMode);
    this.sink.mouseButton(button, false, this.pointerX, this.pointerY, this.relativeMode);
  }

  private setLeftDown(down: boolean): void {
    if (down === this.leftDown) return;
    this.leftDown = down;
    this.sink.mouseButton(0, down, this.pointerX, this.pointerY, this.relativeMode);
  }

  private clearLongPress(): void {
    if (this.longPressTimer === -1) return;
    clearTimeout(this.longPressTimer);
    this.longPressTimer = -1;
  }
}
