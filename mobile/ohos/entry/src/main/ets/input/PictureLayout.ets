export interface RectArea {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface PicturePoint {
  x: number;
  y: number;
}

export class PictureLayout {
  static readonly MIN_ZOOM: number = 1;
  static readonly MAX_ZOOM: number = 8;
  viewWidth: number = 0;
  viewHeight: number = 0;
  pictureWidth: number = 0;
  pictureHeight: number = 0;
  panX: number = 0;
  panY: number = 0;
  coveredBottom: number = 0;
  coveredRight: number = 0;
  private scale: number = 1;

  get zoom(): number {
    return this.scale;
  }

  set zoom(value: number) {
    this.scale = PictureLayout.clamp(value, PictureLayout.MIN_ZOOM, PictureLayout.MAX_ZOOM);
  }

  fitted(): RectArea {
    if (this.viewWidth <= 0 || this.viewHeight <= 0) return { left: 0, top: 0, width: 0, height: 0 };
    const pw = this.pictureWidth > 0 ? this.pictureWidth : 16;
    const ph = this.pictureHeight > 0 ? this.pictureHeight : 9;
    const scale = Math.min(this.viewWidth / pw, this.viewHeight / ph);
    const width = pw * scale;
    const height = ph * scale;
    const left = Math.min((this.viewWidth - width) / 2, Math.max(0, this.openWidth() - width));
    return { left, top: (this.viewHeight - height) / 2, width, height };
  }

  shown(): RectArea {
    const f = this.fitted();
    const width = f.width * this.zoom;
    const height = f.height * this.zoom;
    return {
      left: f.left - (width - f.width) / 2 + this.panX,
      top: f.top - (height - f.height) / 2 + this.panY,
      width,
      height
    };
  }

  clampPan(): void {
    const shown = this.shown();
    const baseLeft = shown.left - this.panX;
    const baseTop = shown.top - this.panY;
    const openW = this.openWidth();
    const openH = this.openHeight();
    const left = shown.width <= openW ? Math.min(baseLeft, openW - shown.width) :
      PictureLayout.clamp(shown.left, openW - shown.width, 0);
    const top = shown.height <= openH ? Math.min(baseTop, openH - shown.height) :
      PictureLayout.clamp(shown.top, openH - shown.height, 0);
    this.panX = left - baseLeft;
    this.panY = top - baseTop;
  }

  movable(): boolean {
    const f = this.fitted();
    return f.width * this.zoom > this.openWidth() + 0.5 || f.height * this.zoom > this.openHeight() + 0.5;
  }

  bringIntoSight(fy: number, margin: number): void {
    this.clampPan();
    const s = this.shown();
    const bottom = Math.max(0, this.openHeight() - margin);
    this.panY -= Math.max(0, s.top + PictureLayout.clampUnit(fy) * s.height - bottom);
    this.clampPan();
  }

  followPointer(fx: number, fy: number, margin: number): boolean {
    if (this.zoom <= 1 || !this.movable()) return false;
    const oldX = this.panX;
    const oldY = this.panY;
    const s = this.shown();
    const x = s.left + fx * s.width;
    const y = s.top + fy * s.height;
    const mx = Math.min(margin, this.openWidth() / 2);
    const my = Math.min(margin, this.openHeight() / 2);
    this.panX += PictureLayout.clamp(x, mx, this.openWidth() - mx) - x;
    this.panY += PictureLayout.clamp(y, my, this.openHeight() - my) - y;
    this.clampPan();
    return this.panX !== oldX || this.panY !== oldY;
  }

  centre(): PicturePoint {
    return this.toRemote(this.viewWidth / 2, this.viewHeight / 2);
  }

  zoomAt(targetZoom: number, cx: number, cy: number): void {
    this.zoom = targetZoom;
    const f = this.fitted();
    this.panX = f.width * this.zoom * (0.5 - PictureLayout.clampUnit(cx));
    this.panY = f.height * this.zoom * (0.5 - PictureLayout.clampUnit(cy));
    this.clampPan();
  }

  toRemote(x: number, y: number): PicturePoint {
    const s = this.shown();
    if (s.width <= 0 || s.height <= 0) return { x: 0.5, y: 0.5 };
    return {
      x: PictureLayout.clampUnit((x - s.left) / s.width),
      y: PictureLayout.clampUnit((y - s.top) / s.height)
    };
  }

  toRemoteU16(x: number, y: number): PicturePoint {
    const remote = this.toRemote(x, y);
    return { x: PictureLayout.normalizedToU16(remote.x), y: PictureLayout.normalizedToU16(remote.y) };
  }

  placement(): RectArea {
    if (this.viewWidth <= 0 || this.viewHeight <= 0) return { left: 0, top: 0, width: 1, height: 1 };
    const s = this.shown();
    return {
      left: s.left / this.viewWidth, top: s.top / this.viewHeight,
      width: s.width / this.viewWidth, height: s.height / this.viewHeight
    };
  }

  resetZoom(): void {
    this.zoom = 1;
    this.panX = 0;
    this.panY = 0;
    this.clampPan();
  }

  static normalizedToU16(v: number): number {
    return Math.trunc(PictureLayout.clampUnit(v) * 65535);
  }

  static clampUnit(v: number): number {
    return PictureLayout.clamp(v, 0, 1);
  }

  private static clamp(v: number, min: number, max: number): number {
    return Math.max(min, Math.min(max, v));
  }

  private openWidth(): number {
    return Math.max(1, this.viewWidth - PictureLayout.clamp(this.coveredRight, 0, this.viewWidth));
  }

  private openHeight(): number {
    return Math.max(1, this.viewHeight - PictureLayout.clamp(this.coveredBottom, 0, this.viewHeight));
  }
}
