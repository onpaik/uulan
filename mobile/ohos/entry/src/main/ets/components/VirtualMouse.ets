const MOUSE_WIDTH: number = 216;
const TAP_SLOP: number = 8;

@Component
export struct VirtualMouse {
  @Prop containerWidth: number = 0;
  @Prop containerHeight: number = 0;
  onClose: () => void = () => {};
  onMove: (dx: number, dy: number, dtMs: number) => void = () => {};
  onWheel: (dy: number) => void = () => {};
  onButton: (button: number, down: boolean) => void = () => {};
  @State private left: number = 12;
  @State private top: number = 54;
  @State private cardHeight: number = 198;
  @State private pressedMask: number = 0;
  private dragStartX: number = 0;
  private dragStartY: number = 0;
  private padFinger: number = -1;
  private padDownX: number = 0;
  private padDownY: number = 0;
  private padX: number = 0;
  private padY: number = 0;
  private padDownAt: number = 0;
  private padAt: number = 0;
  private lastTap: number = 0;
  private padMoved: boolean = false;
  private padDragging: boolean = false;
  private wheelFinger: number = -1;
  private wheelY: number = 0;

  aboutToDisappear(): void {
    for (let button = 0; button < 3; ++button) {
      if ((this.pressedMask & (1 << button)) !== 0 || (button === 0 && this.padDragging)) {
        this.onButton(button, false);
      }
    }
    this.pressedMask = 0;
    this.padDragging = false;
  }

  private clampX(value: number): number {
    return Math.max(0, Math.min(value, this.containerWidth - MOUSE_WIDTH));
  }

  private clampY(value: number): number {
    return Math.max(0, Math.min(value, this.containerHeight - this.cardHeight));
  }

  private buttonDown(button: number): boolean {
    return (this.pressedMask & (1 << button)) !== 0 || (button === 0 && this.padDragging);
  }

  private setButton(button: number, down: boolean): void {
    const wasDown = this.buttonDown(button);
    if (down) this.pressedMask |= 1 << button;
    else this.pressedMask &= ~(1 << button);
    const isDown = this.buttonDown(button);
    if (wasDown !== isDown) this.onButton(button, isDown);
  }

  private setPadDragging(down: boolean): void {
    const wasDown = this.buttonDown(0);
    this.padDragging = down;
    const isDown = this.buttonDown(0);
    if (wasDown !== isDown) this.onButton(0, isDown);
  }

  private handlePad(event: TouchEvent): void {
    const now = Date.now();
    const changed = event.changedTouches;
    if (event.type === TouchType.Down && this.padFinger === -1 && changed.length > 0) {
      const touch = changed[0];
      this.padFinger = touch.id;
      this.padDownX = this.padX = touch.x;
      this.padDownY = this.padY = touch.y;
      this.padDownAt = this.padAt = now;
      this.padMoved = false;
      if (now - this.lastTap < 300) {
        this.lastTap = 0;
        this.setPadDragging(true);
      }
    } else if (event.type === TouchType.Move) {
      const touch = event.touches.find((item: TouchObject) => item.id === this.padFinger);
      if (!touch) return;
      if (Math.hypot(touch.x - this.padDownX, touch.y - this.padDownY) > TAP_SLOP) this.padMoved = true;
      if (this.padMoved || this.padDragging) this.onMove(touch.x - this.padX, touch.y - this.padY, now - this.padAt);
      this.padX = touch.x;
      this.padY = touch.y;
      this.padAt = now;
    } else if (this.padFinger !== -1 && (event.type === TouchType.Cancel ||
      (event.type === TouchType.Up && changed.some((item: TouchObject) => item.id === this.padFinger)))) {
      if (this.padDragging) {
        this.setPadDragging(false);
      } else if (event.type === TouchType.Up && !this.padMoved && now - this.padDownAt < 300 && !this.buttonDown(0)) {
        this.onButton(0, true);
        this.onButton(0, false);
        this.lastTap = now;
      }
      this.padFinger = -1;
    }
  }

  private handleWheel(event: TouchEvent): void {
    const changed = event.changedTouches;
    if (event.type === TouchType.Down && this.wheelFinger === -1 && changed.length > 0) {
      this.wheelFinger = changed[0].id;
      this.wheelY = changed[0].y;
    } else if (event.type === TouchType.Move) {
      const touch = event.touches.find((item: TouchObject) => item.id === this.wheelFinger);
      if (touch) {
        this.onWheel(touch.y - this.wheelY);
        this.wheelY = touch.y;
      }
    } else if (event.type === TouchType.Cancel ||
      (event.type === TouchType.Up && changed.some((item: TouchObject) => item.id === this.wheelFinger))) {
      this.wheelFinger = -1;
    }
  }

  @Builder
  private mouseButton(label: string, button: number) {
    Button(label)
      .layoutWeight(1)
      .height(30)
      .fontSize(12)
      .fontColor('#E5E9F2')
      .backgroundColor((this.pressedMask & (1 << button)) !== 0 ? '#3B82F6' : '#27314A')
      .borderRadius(8)
      .focusable(false)
      .onTouch((event: TouchEvent) => {
        if (event.source === SourceType.Mouse) return;
        if (event.type === TouchType.Down) this.setButton(button, true);
        if (event.type === TouchType.Up || event.type === TouchType.Cancel) this.setButton(button, false);
      })
      .onMouse((event: MouseEvent) => {
        if (event.button !== MouseButton.Left) return;
        if (event.action === MouseAction.Press) this.setButton(button, true);
        if (event.action === MouseAction.Release) this.setButton(button, false);
      })
      .onHover((hover: boolean) => {
        if (!hover) this.setButton(button, false);
      })
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Row() {
          Text('虚拟鼠标').fontSize(12).fontColor('#E5E9F2')
          Blank()
        }
        .layoutWeight(1)
        .height(28)
        .gesture(PanGesture({ fingers: 1, distance: 1 })
          .onActionStart(() => {
            this.dragStartX = this.clampX(this.left);
            this.dragStartY = this.clampY(this.top);
          })
          .onActionUpdate((event: GestureEvent) => {
            this.left = this.clampX(this.dragStartX + event.offsetX);
            this.top = this.clampY(this.dragStartY + event.offsetY);
          }))

        Button('×')
          .width(28)
          .height(28)
          .fontSize(17)
          .fontColor('#E5E9F2')
          .backgroundColor('#27314A')
          .accessibilityText('关闭虚拟鼠标')
          .focusable(false)
          .onClick(() => this.onClose())
      }
      .width('100%')

      Row({ space: 8 }) {
        Stack() {}
        .layoutWeight(1)
        .height(112)
        .backgroundColor('#1D2434')
        .borderRadius(10)
        .accessibilityText('虚拟触控板')
        .onTouch((event: TouchEvent) => this.handlePad(event))

        Stack() {
          Text('↕').fontSize(17).fontColor('#CBD5E1')
        }
        .width(38)
        .height(112)
        .backgroundColor('#1D2434')
        .borderRadius(10)
        .accessibilityText('虚拟滚轮')
        .onTouch((event: TouchEvent) => this.handleWheel(event))
      }
      .width('100%')

      Row({ space: 6 }) {
        this.mouseButton('左键', 0)
        this.mouseButton('中键', 2)
        this.mouseButton('右键', 1)
      }
      .width('100%')
    }
    .width(MOUSE_WIDTH)
    .padding(8)
    .backgroundColor('#E6141824')
    .border({ width: '1px', color: '#33FFFFFF' })
    .borderRadius(14)
    .position({ x: this.clampX(this.left), y: this.clampY(this.top) })
    .onAreaChange((_previous: Area, area: Area) => {
      const height = Number(area.height);
      if (height > 0 && height !== this.cardHeight) this.cardHeight = height;
    })
  }
}
