import { LengthMetrics } from '@kit.ArkUI';
import { clamp } from '../model/Models';

const HANDLE_HEIGHT: number = 54;

@Component
struct RailActionButton {
  @Prop caption: string = '';
  @Prop highlighted: boolean = false;
  action: () => void = () => {};

  build() {
    Button(this.caption)
      .height(30)
      .fontSize(11)
      .padding({ left: 8, right: 8 })
      .fontColor('#E5E9F2')
      .backgroundColor(this.highlighted ? '#3B82F6' : '#27314A')
      .focusable(false)
      .onClick(() => this.action())
  }
}

@Component
export struct QuickRail {
  @Prop viewportHeight: number = 0;
  @Prop viewportWidth: number = 0;
  @Prop edgePos: number = 0.5;
  @Prop expanded: boolean = true;
  @Prop trackpad: boolean = true;
  @Prop virtualMouse: boolean = false;
  @Prop keyboard: boolean = false;
  @Prop canSwitchDisplay: boolean = false;
  @Prop canPaste: boolean = false;
  @Prop canResetZoom: boolean = false;
  @Prop isLandscape: boolean = false;
  onToggleRail: () => void = () => {};
  onEdgePosChange: (ratio: number) => void = () => {};
  onMode: () => void = () => {};
  onRotate: () => void = () => {};
  onVirtualMouse: () => void = () => {};
  onKeyboard: () => void = () => {};
  onNextDisplay: () => void = () => {};
  onResetZoom: () => void = () => {};
  onPaste: (result: PasteButtonOnClickResult) => void = () => {};
  onFiles: () => void = () => {};
  onMore: () => void = () => {};
  onDisconnect: () => void = () => {};

  @State private dragRatio: number = -1;
  @State private railHeight: number = HANDLE_HEIGHT;
  private dragStart: number = 0;
  private lastDragEnd: number = 0;

  private vertical(): boolean {
    return this.viewportHeight >= 350;
  }

  private top(): number {
    const ratio = this.dragRatio >= 0 ? this.dragRatio : this.edgePos;
    const height = this.expanded ? Math.max(this.railHeight, HANDLE_HEIGHT) : HANDLE_HEIGHT;
    return clamp(this.viewportHeight * ratio - height / 2, 0, Math.max(0, this.viewportHeight - height));
  }

  @Builder
  private railActions() {
    RailActionButton({ caption: this.trackpad ? '触控板' : '直触', action: () => this.onMode() })
    RailActionButton({ caption: this.isLandscape ? '竖屏' : '横屏', action: () => this.onRotate() })
    RailActionButton({ caption: '虚拟鼠标', highlighted: this.virtualMouse, action: () => this.onVirtualMouse() })
    RailActionButton({ caption: '键盘', highlighted: this.keyboard, action: () => this.onKeyboard() })
    if (this.canSwitchDisplay) RailActionButton({ caption: '切换显示器', action: () => this.onNextDisplay() })
    if (this.canResetZoom) RailActionButton({ caption: '重置缩放', action: () => this.onResetZoom() })
    RailActionButton({ caption: '文件', action: () => this.onFiles() })
    if (this.canPaste) {
      PasteButton({ icon: PasteIconStyle.LINES, buttonType: ButtonType.Circle })
        .backgroundColor('#27314A')
        .iconColor('#FFFFFF')
        .iconSize(18)
        .padding(8)
        .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
          if (result === PasteButtonOnClickResult.SUCCESS) this.onPaste(result);
        })
    }
    RailActionButton({ caption: '更多', action: () => this.onMore() })
    Button('断开')
      .height(30)
      .fontSize(11)
      .padding({ left: 8, right: 8 })
      .fontColor('#FFFFFF')
      .backgroundColor('#CCDC2626')
      .focusable(false)
      .onClick(() => this.onDisconnect())
  }

  build() {
    Row({ space: 5 }) {
      if (this.expanded) {
        if (this.vertical()) {
          Column({ space: 5 }) {
            this.railActions()
          }
          .alignItems(HorizontalAlign.Center)
          .constraintSize({ maxWidth: 112 })
          .padding(7)
          .backgroundColor('#E6141824')
          .border({ width: '1px', color: '#33FFFFFF' })
          .borderRadius(16)
        } else {
          Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
            space: { main: LengthMetrics.vp(5), cross: LengthMetrics.vp(5) } }) {
            this.railActions()
          }
          .constraintSize({ maxWidth: Math.max(112, Math.min(408, this.viewportWidth - 32)) })
          .padding(7)
          .backgroundColor('#E6141824')
          .border({ width: '1px', color: '#33FFFFFF' })
          .borderRadius(16)
        }
      }
      Button(this.expanded ? '›' : '‹')
        .fontSize(18)
        .fontColor('#E5E9F2')
        .padding(0)
        .width(26)
        .height(HANDLE_HEIGHT)
        .backgroundColor('#E6141824')
        .border({ width: '1px', color: '#33FFFFFF' })
        .borderRadius(13)
        .accessibilityText(this.expanded ? '收起快捷栏' : '展开快捷栏')
        .focusable(false)
        .onClick(() => {
          if (Date.now() - this.lastDragEnd > 160) this.onToggleRail();
        })
        .gesture(PanGesture({ direction: PanDirection.Vertical, distance: 4 })
          .onActionStart(() => {
            this.dragStart = this.edgePos;
            this.dragRatio = this.edgePos;
          })
          .onActionUpdate((event: GestureEvent) => {
            this.dragRatio = clamp(this.dragStart + event.offsetY / Math.max(1, this.viewportHeight), 0.08, 0.92);
          })
          .onActionEnd(() => {
            this.lastDragEnd = Date.now();
            if (this.dragRatio >= 0) this.onEdgePosChange(this.dragRatio);
            this.dragRatio = -1;
          })
          .onActionCancel(() => { this.dragRatio = -1; }))
    }
    .position({ right: 0, top: this.top() })
    .onAreaChange((_old: Area, next: Area) => {
      const height = Number(next.height);
      if (height > 0 && height !== this.railHeight) this.railHeight = height;
    })
  }
}
