import { common } from '@kit.AbilityKit';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';
import { pointer } from '@kit.InputKit';
import { inputMethod } from '@kit.IMEKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { vibrator } from '@kit.SensorServiceKit';
import { KeyboardPanel } from '../components/KeyboardPanel';
import { QuickRail } from '../components/QuickRail';
import { RemoteFilesSheet } from '../components/RemoteFilesSheet';
import { SessionSidebar } from '../components/SessionSidebar';
import { TransferBar } from '../components/TransferBar';
import { VirtualMouse } from '../components/VirtualMouse';
import { PictureLayout, PicturePoint } from '../input/PictureLayout';
import { TouchInputSink } from '../input/TouchGestureMachine';
import { Keys } from '../model/Keys';
import { ActiveSessionState, defaultMobilePrefs, DeviceCodecSummary, MobileControlPrefs,
  StreamSettings, TouchMode, TransferDirection, TransferItem } from '../model/Models';
import { SessionEngine, SessionSnapshot } from '../model/SessionEngine';
import { UulanClient } from '../model/UulanClient';

const INPUT_LAYER: string = 'uulan_input_layer';

@Entry
@Component
struct SessionPage {
  @State private showKeyboard: boolean = false;
  @State private showVirtualMouse: boolean = false;
  @State private showSidebar: boolean = false;
  @State private showFiles: boolean = false;
  @State private canResetZoom: boolean = false;
  @State private containerW: number = 0;
  @State private containerH: number = 0;
  @State private keyboardHeightVp: number = 0;
  @State private modifiers: number = 0;
  @State private session: ActiveSessionState | null = null;
  @State private prefs: MobileControlPrefs = defaultMobilePrefs();
  @State private codecs: DeviceCodecSummary = {
    h264Decoder: null, h264LowLatency: false, h264MaxRealTime: '', hevcDecoder: null, hevcLowLatency: false,
    hevcMaxRealTime: '', hevcAvailable: false, hevc444Available: false
  };
  @State private imageAvailable: boolean = false;
  @State private toastText: string = '';

  private layout: PictureLayout = new PictureLayout();
  private touchMachine: SessionTouchGesture = new SessionTouchGesture(this.layout, new TouchInputSink(
    (x: number, y: number) => this.moveRemotePointer(x, y, true),
    (dx: number, dy: number) => UulanClient.sendMouseRelative(dx, dy),
    (button: number, down: boolean, x: number, y: number, here: boolean) =>
      this.updateButton(this.touchButtons, button, down, x, y, here),
    (dx: number, dy: number) => UulanClient.sendScroll(dx, dy, true),
    () => this.syncLayout()
  ));
  private mainWindow?: window.Window;
  private abilityContext?: common.UIAbilityContext;
  private engine?: SessionEngine;
  private unsubscribe?: () => void;
  private ready: boolean = false;
  private leaving: boolean = false;
  private hadSession: boolean = false;
  private noticeId: number = 0;
  private mouseInUse: boolean = false;
  private pointerHidden: boolean = false;
  private inputFocused: boolean = false;
  private mouseX: number = 0;
  private mouseY: number = 0;
  private mouseAt: number = 0;
  private heldKeys: Set<number> = new Set<number>();
  private panelKeys: Set<number> = new Set<number>();
  private mouseButtons: Set<number> = new Set<number>();
  private touchButtons: Set<number> = new Set<number>();
  private virtualButtons: Set<number> = new Set<number>();
  private lastMouseButtonAt: number = 0;
  private currentZoom: number = 1;
  private pointerPositioned: boolean = false;
  private axisRestX: number = 0;
  private axisRestY: number = 0;
  private virtualWheelRest: number = 0;
  private keyboardPanelHeightVp: number = 0;
  @State private panelContentHeight: number = 0;
  @State private cutoutTopVp: number = 0;
  @State private cutoutLeftVp: number = 0;
  private toastTimer: number = -1;

  private keyboardHeightChanged = (heightPx: number): void => {
    this.keyboardHeightVp = Math.max(0, this.getUIContext().px2vp(heightPx));
    this.updatePointerVisibility();
    this.updateOcclusion();
  };

  private avoidAreaChanged = (data: window.AvoidAreaOptions): void => {
    if (data.type === window.AvoidAreaType.TYPE_CUTOUT) {
      this.applyCutoutArea(data.area);
    }
  };

  private applyCutoutArea(area: window.AvoidArea): void {
    const ui = this.getUIContext();
    this.cutoutTopVp = area.topRect.height > 0 ? Math.max(0, ui.px2vp(area.topRect.top + area.topRect.height)) : 0;
    this.cutoutLeftVp = area.leftRect.width > 0 ? Math.max(0, ui.px2vp(area.leftRect.left + area.leftRect.width)) : 0;
  }

  private refreshCutoutArea(): void {
    if (!this.mainWindow) return;
    try {
      this.applyCutoutArea(this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT));
    } catch (_error) {}
  }

  private windowEvent = (event: window.WindowEventType): void => {
    if (!this.ready || this.leaving) return;
    if (event === window.WindowEventType.WINDOW_HIDDEN) this.onPageHide();
    if (event === window.WindowEventType.WINDOW_SHOWN) this.onPageShow();
  };

  private enterImmersive(allowAutoRotate: boolean = false): void {
    if (!this.mainWindow) return;
    this.mainWindow.setWindowLayoutFullScreen(true).catch(() => {});
    this.mainWindow.setWindowSystemBarEnable([]).catch(() => {});
    if (allowAutoRotate) {
      this.mainWindow.setPreferredOrientation(window.Orientation.AUTO_ROTATION_UNSPECIFIED).catch(() => {
        this.mainWindow?.setPreferredOrientation(window.Orientation.AUTO_ROTATION_RESTRICTED).catch(() => {});
      });
    }
  }

  private toggleOrientation(): void {
    if (!this.mainWindow) return;
    const landscape = this.containerW > this.containerH;
    const target = landscape ? window.Orientation.USER_ROTATION_PORTRAIT : window.Orientation.USER_ROTATION_LANDSCAPE;
    const fallback = landscape ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE;
    this.mainWindow.setPreferredOrientation(target).catch(() => {
      this.mainWindow?.setPreferredOrientation(fallback).catch(() => {});
    });
  }

  aboutToAppear(): void {
    this.ready = true;
    this.abilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    this.engine = SessionEngine.get(this.abilityContext);
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
    this.mainWindow = AppStorage.get<window.Window>('mainWindow');
    if (this.mainWindow) {
      this.mainWindow.on('keyboardHeightChange', this.keyboardHeightChanged);
      this.mainWindow.on('avoidAreaChange', this.avoidAreaChanged);
      this.mainWindow.on('windowEvent', this.windowEvent);
      this.enterImmersive(true);
      this.refreshCutoutArea();
    }
    this.unsubscribe = this.engine.subscribe((state: SessionSnapshot) => this.updateSession(state));
  }

  aboutToDisappear(): void {
    this.ready = false;
    if (this.unsubscribe) this.unsubscribe();
    this.unsubscribe = undefined;
    if (this.toastTimer !== -1) clearTimeout(this.toastTimer);
    this.releaseInput();
    UulanClient.setCursorState(this.touchMachine.pointerX, this.touchMachine.pointerY, false);
    pointer.setPointerVisible(true).catch(() => {});
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.OFFSET);
    if (this.mainWindow) {
      this.mainWindow.off('keyboardHeightChange', this.keyboardHeightChanged);
      this.mainWindow.off('avoidAreaChange', this.avoidAreaChanged);
      this.mainWindow.off('windowEvent', this.windowEvent);
      this.mainWindow.setWindowLayoutFullScreen(false).catch(() => {});
      this.mainWindow.setPreferredOrientation(window.Orientation.PORTRAIT).catch(() => {});
      this.mainWindow.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
      this.mainWindow.setWindowKeepScreenOn(false).catch(() => {});
    }
    if (!this.leaving) this.engine?.disconnect();
  }

  onPageShow(): void {
    this.enterImmersive(false);
    this.refreshCutoutArea();
    this.engine?.onAppForeground(true);
  }

  onPageHide(): void {
    if (!this.ready || this.leaving) return;
    this.releaseInput();
    this.setMouseInUse(false);
    this.engine?.onAppForeground(false);
  }

  onBackPress(): boolean {
    if (Date.now() - this.lastMouseButtonAt < 250) return true;
    if (this.showFiles) this.setFiles(false);
    else if (this.showKeyboard) this.setKeyboard(false);
    else if (this.showSidebar) this.setSidebar(false);
    else if (this.showVirtualMouse) this.setVirtualMouse(false);
    else this.leaveSession();
    return true;
  }

  private updateSession(state: SessionSnapshot): void {
    if (!this.ready || this.leaving) return;
    const previous = this.session;
    const hadSession = this.hadSession;
    const keepScreenChanged = previous === null || this.prefs.keepScreenOn !== state.prefs.keepScreenOn;
    this.session = state.session;
    this.prefs = state.prefs;
    this.codecs = state.codecs;
    this.imageAvailable = state.hasPrivacyImage;
    if (!state.session) {
      if (hadSession || state.closeReason) this.leaveSession(state.closeReason, false);
      return;
    }
    this.hadSession = true;
    if (this.touchMachine.mode !== state.prefs.touchMode || this.touchMachine.relativeMode !== state.session.gameMode) {
      this.touchMachine.cancel();
      this.mouseAt = 0;
    }
    this.touchMachine.mode = state.prefs.touchMode;
    this.touchMachine.naturalScroll = state.prefs.naturalScroll;
    this.touchMachine.sensitivity = state.prefs.sensitivity;
    this.touchMachine.hapticEnabled = state.prefs.haptic;
    this.touchMachine.relativeMode = state.session.gameMode;
    if (keepScreenChanged) this.mainWindow?.setWindowKeepScreenOn(state.prefs.keepScreenOn).catch(() => {});
    if (!previous?.reconnecting && state.session.reconnecting) {
      this.releaseInput();
      this.setMouseInUse(false);
      this.hideSoftKeyboard();
      this.panelContentHeight = 0;
      this.showKeyboard = false;
      this.updateOcclusion();
    } else if (previous?.reconnecting && !state.session.reconnecting && !this.showSidebar) {
      this.focusInput();
    }
    if (previous?.info !== state.session.info || previous?.streamWidth !== state.session.streamWidth ||
      previous?.streamHeight !== state.session.streamHeight || previous?.reconnecting !== state.session.reconnecting) {
      this.setPictureSize(state.session.streamWidth, state.session.streamHeight);
      this.syncCursor();
    }
    if (state.noticeId !== this.noticeId) {
      this.noticeId = state.noticeId;
      if (state.notice) this.showToast(state.notice);
    }
  }

  private setPictureSize(width: number, height: number): void {
    if (width <= 0 || height <= 0) return;
    this.layout.pictureWidth = width;
    this.layout.pictureHeight = height;
    this.layout.clampPan();
    this.syncLayout();
  }

  private syncLayout(): void {
    if (this.layout.viewWidth <= 0 || this.layout.viewHeight <= 0) return;
    const rect = this.layout.placement();
    UulanClient.setPlacement(rect.left, rect.top, rect.width, rect.height);
    this.currentZoom = this.layout.zoom;
    const resettable = this.currentZoom > 1.02;
    if (this.canResetZoom !== resettable) {
      this.canResetZoom = resettable;
    }
    this.syncCursor();
  }

  private updateArea(area: Area): void {
    const w = Number(area.width);
    const h = Number(area.height);
    if (w <= 0 || h <= 0 || (w === this.containerW && h === this.containerH)) return;
    const centre = this.layout.centre();
    this.containerW = this.layout.viewWidth = w;
    this.containerH = this.layout.viewHeight = h;
    this.layout.zoomAt(this.currentZoom, centre.x, centre.y);
    this.engine?.setViewport(this.getUIContext().vp2px(w), this.getUIContext().vp2px(h));
    this.updateOcclusion();
  }

  private updateOcclusion(): void {
    this.keyboardPanelHeightVp = this.showKeyboard ? this.panelContentHeight + this.keyboardHeightVp : 0;
    const oldCover = this.layout.coveredBottom;
    this.layout.coveredRight = this.showSidebar ? 300 : 0;
    this.layout.coveredBottom = Math.max(this.keyboardHeightVp, this.keyboardPanelHeightVp);
    if (this.layout.coveredBottom > oldCover && (this.pointerPositioned || this.currentZoom <= 1.02)) {
      this.layout.bringIntoSight(this.touchMachine.pointerY, 20);
    } else {
      this.layout.clampPan();
    }
    this.syncLayout();
  }

  private setKeyboard(visible: boolean): void {
    if (visible && this.showSidebar) this.setSidebar(false);
    this.showKeyboard = visible;
    this.updatePointerVisibility();
    if (!visible) {
      this.panelContentHeight = 0;
      this.releasePanelKeys();
      this.hideSoftKeyboard();
      this.focusInput();
    }
    this.updateOcclusion();
  }

  private setVirtualMouse(visible: boolean): void {
    this.showVirtualMouse = visible;
    if (!visible) this.releaseButtons(this.virtualButtons);
    this.syncCursor();
  }

  private setSidebar(visible: boolean): void {
    this.showSidebar = visible;
    if (visible) {
      if (this.showKeyboard) this.setKeyboard(false);
      this.setVirtualMouse(false);
      this.releaseInput();
    }
    this.updatePointerVisibility();
    this.updateOcclusion();
    if (!visible) this.focusInput();
  }

  private setFiles(visible: boolean): void {
    this.showFiles = visible;
    if (visible) {
      if (this.showSidebar) this.setSidebar(false);
      if (this.showKeyboard) this.setKeyboard(false);
      this.setVirtualMouse(false);
      this.releaseInput();
    } else {
      this.hideSoftKeyboard(true);
      this.focusInput();
    }
    this.updatePointerVisibility();
    this.syncCursor();
  }

  private syncCursor(): void {
    const session = this.session;
    const visible = this.ready && !this.leaving && !!session && !session.reconnecting &&
      !this.showFiles && !session.info.cursorInVideo && !session.gameMode &&
      (this.prefs.touchMode === 'trackpad' || this.mouseInUse || this.showVirtualMouse);
    UulanClient.setCursorState(this.touchMachine.pointerX, this.touchMachine.pointerY, visible);
  }

  private updatePointerVisibility(): void {
    const hidden = this.mouseInUse && !this.showSidebar && !this.showFiles && !this.showKeyboard &&
      this.keyboardHeightVp <= 0;
    if (this.pointerHidden !== hidden) {
      this.pointerHidden = hidden;
      pointer.setPointerVisible(!hidden).catch(() => {});
    }
  }

  private setMouseInUse(active: boolean): void {
    if (this.mouseInUse === active) return;
    this.mouseInUse = active;
    if (!active) this.mouseAt = 0;
    this.updatePointerVisibility();
    this.syncCursor();
  }

  private canInput(): boolean {
    return this.ready && !this.leaving && this.session !== null && !this.session.reconnecting && !this.showFiles;
  }

  private moveRemotePointer(x: number, y: number, follow: boolean): void {
    if (!this.canInput()) return;
    this.pointerPositioned = true;
    this.touchMachine.pointerX = x;
    this.touchMachine.pointerY = y;
    UulanClient.sendMouseMove(PictureLayout.normalizedToU16(x), PictureLayout.normalizedToU16(y));
    if (follow && (this.prefs.touchMode === 'trackpad' || this.showVirtualMouse) && this.layout.followPointer(x, y, 20)) {
      this.syncLayout();
    } else {
      this.syncCursor();
    }
  }

  private handleTouch(event: TouchEvent): void {
    if (event.source === SourceType.Mouse || !this.canInput()) return;
    if (event.type === TouchType.Down) {
      this.setMouseInUse(false);
    }
    this.touchMachine.handleTouch(event);
  }

  private handleMouse(event: MouseEvent): void {
    if (!this.canInput()) return;
    this.setMouseInUse(true);
    if (this.touchMachine.relativeMode) {
      const now = Date.now();
      if (this.mouseAt > 0 && event.action === MouseAction.Move) {
        this.touchMachine.nudgeRelativeOrPointer(event.x - this.mouseX, event.y - this.mouseY, now - this.mouseAt);
      }
      this.mouseX = event.x;
      this.mouseY = event.y;
      this.mouseAt = now;
    } else {
      const remote = this.layout.toRemote(event.x, event.y);
      this.moveRemotePointer(remote.x, remote.y, false);
    }
    if (event.action !== MouseAction.Press && event.action !== MouseAction.Release) return;
    const button = this.remoteMouseButton(event.button);
    if (button === -1) return;
    if (button === 1 || button === 3 || button === 4) this.lastMouseButtonAt = Date.now();
    if (event.action === MouseAction.Press) this.focusInput();
    this.updateButton(this.mouseButtons, button, event.action === MouseAction.Press,
      this.touchMachine.pointerX, this.touchMachine.pointerY, this.touchMachine.relativeMode);
    event.stopPropagation();
  }

  private remoteMouseButton(button: MouseButton): number {
    switch (button) {
      case MouseButton.Left: return 0;
      case MouseButton.Right: return 1;
      case MouseButton.Middle: return 2;
      case MouseButton.Back: return 3;
      case MouseButton.Forward: return 4;
      default: return -1;
    }
  }

  private handleAxis(event: AxisEvent): void {
    if (!this.canInput() || event.action === AxisAction.CANCEL) return;
    const horizontal = event.getHorizontalAxisValue();
    const vertical = event.getVerticalAxisValue();
    if (!horizontal && !vertical) return;
    this.setMouseInUse(true);
    if (!this.touchMachine.relativeMode) {
      const remote = this.layout.toRemote(event.x, event.y);
      this.moveRemotePointer(remote.x, remote.y, false);
    }
    const direction = this.touchMachine.naturalScroll ? -4 : 4;
    this.axisRestX += direction * horizontal;
    this.axisRestY += direction * vertical;
    const dx = Math.trunc(this.axisRestX);
    const dy = Math.trunc(this.axisRestY);
    this.axisRestX -= dx;
    this.axisRestY -= dy;
    if (dx || dy) UulanClient.sendScroll(dx, dy, event.sourceTool === SourceTool.TOUCHPAD);
  }

  private handleVirtualWheel(dyVp: number): void {
    this.virtualWheelRest += dyVp * (this.touchMachine.naturalScroll ? 4 : -4);
    const dy = Math.trunc(this.virtualWheelRest);
    this.virtualWheelRest -= dy;
    if (dy !== 0) UulanClient.sendScroll(0, dy, true);
  }

  private updateButton(source: Set<number>, button: number, down: boolean, x: number, y: number, here: boolean): void {
    const wasDown = this.isButtonDown(button);
    if (down) source.add(button);
    else source.delete(button);
    const isDown = this.isButtonDown(button);
    if (wasDown !== isDown) {
      const ux = PictureLayout.normalizedToU16(x);
      const uy = PictureLayout.normalizedToU16(y);
      if (isDown) this.pointerPositioned = true;
      hilog.info(0x3200, 'UulanPage', 'mouseBtn: btn=%{public}d down=%{public}s u16=(%{public}d,%{public}d) here=%{public}s zoom=%{public}s',
        button, isDown ? '1' : '0', ux, uy, here ? '1' : '0', this.currentZoom.toFixed(2));
      UulanClient.sendMouseButton(button, isDown, ux, uy, here);
      if (!isDown) this.engine?.noteUserInputActivity();
    }
  }

  private isButtonDown(button: number): boolean {
    return this.mouseButtons.has(button) || this.touchButtons.has(button) || this.virtualButtons.has(button);
  }

  private releaseButtons(source: Set<number>): void {
    source.forEach((button: number) => this.updateButton(source, button, false,
      this.touchMachine.pointerX, this.touchMachine.pointerY, this.touchMachine.relativeMode));
  }

  private focusInput(): void {
    if (!this.inputFocused && this.canInput() && !this.showSidebar) focusControl.requestFocus(INPUT_LAYER);
  }

  private hideSoftKeyboard(force: boolean = false): void {
    if (!force && this.keyboardHeightVp <= 0) return;
    Promise.resolve().then(() => inputMethod.getController().stopInputSession()).catch(() => false);
  }

  private handleKey(event: KeyEvent): boolean {
    if (event.keySource !== KeySource.Keyboard || !this.canInput() || this.showSidebar) return false;
    const code = Keys.forOhosKeyCode(event.keyCode);
    if (code === null) return false;
    if (event.type === KeyType.Down) {
      const repeat = this.heldKeys.has(code);
      this.heldKeys.add(code);
      if (!this.panelKeys.has(code) && (!repeat || !Keys.isModifierKeyCode(event.keyCode))) {
        UulanClient.sendKey(code, true);
      }
    } else if (this.heldKeys.delete(code) && !this.panelKeys.has(code)) {
      UulanClient.sendKey(code, false);
    }
    return true;
  }

  private handleKeyInPanel(event: KeyEvent): boolean {
    const handled = this.handleKey(event);
    if (handled && event.type === KeyType.Down) {
      this.hideSoftKeyboard(true);
      this.focusInput();
    }
    return handled;
  }

  private setPanelModifier(code: number, down: boolean): void {
    code = UulanClient.shortcutScancode(code);
    const changed = down ? !this.panelKeys.has(code) : this.panelKeys.has(code);
    if (down) this.panelKeys.add(code);
    else this.panelKeys.delete(code);
    if (changed && !this.heldKeys.has(code)) UulanClient.sendKey(code, down);
  }

  private releasePanelKeys(): void {
    this.panelKeys.forEach((code: number) => {
      if (!this.heldKeys.has(code)) UulanClient.sendKey(code, false);
    });
    this.panelKeys.clear();
    this.modifiers = 0;
  }

  private sendCombo(codes: number[]): void {
    const held: number[] = [];
    this.heldKeys.forEach((code: number) => held.push(code));
    this.panelKeys.forEach((code: number) => {
      if (!this.heldKeys.has(code)) held.push(code);
    });
    UulanClient.sendComboQueued(codes, held);
    this.engine?.noteUserInputActivity();
  }

  private sendText(text: string): void {
    const modifiers = [Keys.CTRL, Keys.CTRL_RIGHT, Keys.ALT, Keys.ALT_RIGHT,
      Keys.SHIFT, Keys.SHIFT_RIGHT, Keys.WIN, Keys.WIN_RIGHT];
    const held = modifiers.filter((code: number) => this.heldKeys.has(code) || this.panelKeys.has(code));
    const error = UulanClient.sendText(text, held);
    if (error) this.showToast(error);
    else this.engine?.noteUserInputActivity();
  }

  private releaseInput(): void {
    UulanClient.cancelPendingText();
    this.touchMachine.cancel();
    this.releaseButtons(this.touchButtons);
    this.releaseButtons(this.mouseButtons);
    this.releaseButtons(this.virtualButtons);
    this.releasePanelKeys();
    this.heldKeys.forEach((code: number) => UulanClient.sendKey(code, false));
    this.heldKeys.clear();
    this.axisRestX = this.axisRestY = this.virtualWheelRest = 0;
    UulanClient.releaseAll();
  }

  private showToast(message: string): void {
    this.toastText = message;
    if (this.toastTimer !== -1) clearTimeout(this.toastTimer);
    const duration = message.length > 18 ? 4500 : 2400;
    this.toastTimer = setTimeout(() => {
      this.toastText = '';
      this.toastTimer = -1;
    }, duration);
  }

  private leaveSession(error: string = '', disconnect: boolean = true): void {
    if (this.leaving) return;
    this.leaving = true;
    if (this.toastTimer !== -1) clearTimeout(this.toastTimer);
    this.releaseInput();
    this.setMouseInUse(false);
    this.syncCursor();
    this.hideSoftKeyboard();
    if (disconnect) this.engine?.disconnect();
    const router = this.getUIContext().getRouter();
    if (error.length > 0) {
      router.replaceUrl({ url: 'pages/Index', params: { error } }).catch(() => router.back());
    } else {
      router.back();
    }
  }

  private toggleTouchMode(): void {
    const nextMode: TouchMode = this.prefs.touchMode === 'trackpad' ? 'direct' : 'trackpad';
    const next: MobileControlPrefs = {
      touchMode: nextMode,
      sensitivity: this.prefs.sensitivity, naturalScroll: this.prefs.naturalScroll,
      haptic: this.prefs.haptic, keepScreenOn: this.prefs.keepScreenOn
    };
    this.engine?.updateMobilePrefs(next);
    this.syncCursor();
    this.showToast(nextMode === 'trackpad'
      ? '触控板模式：单指移光标 · 双指滚动/缩放'
      : '直触模式：点哪按哪 · 双指滚动/缩放 · 放大后单指拖画面');
  }

  private cycleDisplay(): void {
    const info = this.session?.info;
    if (!info || info.displays.length < 2) return;
    const index = info.displays.findIndex(item => item.id === info.displayId);
    this.engine?.reconnectWith({ displayId: info.displays[(index + 1) % info.displays.length].id });
  }

  private applySettings(settings: StreamSettings): void {
    const active = this.session?.settings;
    if (active) {
      settings.showStats = active.showStats;
      settings.showToolbar = active.showToolbar;
      settings.edgePos = active.edgePos;
    }
    this.engine?.reconnectWith({ settings });
  }

  private receivingFiles(): boolean {
    return this.session?.transfers.some((item: TransferItem) => item.dir === 'recv') ?? false;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({ id: 'uulan_surface', type: XComponentType.SURFACE, libraryname: 'uulan_ohos' })
        .width('100%')
        .height('100%')
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
        .hitTestBehavior(HitTestMode.None)

      Stack() {}
      .id(INPUT_LAYER)
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .backgroundColor('#01000000')
      .focusable(true)
      .defaultFocus(true)
      .onFocus(() => this.inputFocused = true)
      .onBlur(() => {
        this.inputFocused = false;
        this.releaseButtons(this.mouseButtons);
        this.heldKeys.forEach((code: number) => UulanClient.sendKey(code, false));
        this.heldKeys.clear();
        this.setMouseInUse(false);
      })
      .onTouch((event: TouchEvent) => this.handleTouch(event))
      .onMouse((event: MouseEvent) => this.handleMouse(event))
      .onHover((hover: boolean) => {
        if (!hover) {
          this.releaseButtons(this.mouseButtons);
          this.setMouseInUse(false);
        }
      })
      .onAxisEvent((event: AxisEvent) => this.handleAxis(event))
      .onKeyEvent((event: KeyEvent): boolean => this.handleKey(event))

      if (this.session && (this.session.settings.showStats || this.session.reconnecting)) {
        Text(this.session.stats.formatLine())
          .fontColor('#CBD5E1').fontSize(11)
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .backgroundColor('#BB1B2030').borderRadius(12)
          .position({
            left: Math.max(10, this.cutoutLeftVp + 8),
            top: Math.max(10, this.cutoutTopVp + 6) + (this.session.transfers.length > 0 ? 8 + this.session.transfers.length * 48 : 0)
          })
          .hitTestBehavior(HitTestMode.None)
      }

      if (!this.session?.reconnecting && !this.showFiles && this.toastText.length > 0) {
        Text(this.toastText)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .backgroundColor('#CC111827')
          .borderRadius(16)
          .constraintSize({ maxWidth: Math.max(200, this.containerW - 32) })
          .position({ x: '50%', y: Math.max(48, this.cutoutTopVp + 42) })
          .markAnchor({ x: '50%', y: 0 })
          .hitTestBehavior(HitTestMode.None)
      }

      if (this.showVirtualMouse && !this.session?.reconnecting && !this.showSidebar) {
        VirtualMouse({
          containerWidth: this.containerW,
          containerHeight: this.containerH,
          onClose: () => this.setVirtualMouse(false),
          onMove: (dx: number, dy: number, dt: number) => this.touchMachine.nudgeRelativeOrPointer(dx, dy, dt),
          onWheel: (dy: number) => this.handleVirtualWheel(dy),
          onButton: (button: number, down: boolean) => this.updateButton(this.virtualButtons, button, down,
            this.touchMachine.pointerX, this.touchMachine.pointerY, this.touchMachine.relativeMode)
        })
      }

      if (this.session && !this.session.reconnecting && !this.showSidebar && !this.showFiles && this.keyboardHeightVp === 0) {
        QuickRail({
          viewportHeight: Math.max(0, this.containerH - (this.showKeyboard ? this.panelContentHeight : 0)),
          viewportWidth: this.containerW,
          edgePos: this.session.settings.edgePos,
          expanded: this.session.settings.showToolbar,
          trackpad: this.prefs.touchMode === 'trackpad',
          virtualMouse: this.showVirtualMouse,
          keyboard: this.showKeyboard,
          canSwitchDisplay: this.session.info.displays.length > 1,
          canPaste: this.session.info.clipboard,
          canResetZoom: this.canResetZoom,
          isLandscape: this.containerW > this.containerH,
          onToggleRail: () => this.engine?.updateSettings(settings => { settings.showToolbar = !settings.showToolbar; }),
          onEdgePosChange: (ratio: number) => this.engine?.updateEdgePos(ratio),
          onMode: () => this.toggleTouchMode(),
          onRotate: () => this.toggleOrientation(),
          onVirtualMouse: () => this.setVirtualMouse(!this.showVirtualMouse),
          onKeyboard: () => this.setKeyboard(!this.showKeyboard),
          onNextDisplay: () => this.cycleDisplay(),
          onResetZoom: () => {
            this.layout.resetZoom();
            this.updateOcclusion();
          },
          onPaste: (result: PasteButtonOnClickResult) => { this.engine?.pasteFromButton(result); },
          onFiles: () => this.setFiles(true),
          onMore: () => this.setSidebar(true),
          onDisconnect: () => this.leaveSession()
        })
      }

      if (this.showKeyboard) {
        KeyboardPanel({
          hostOs: this.session?.info.hostOs ?? 0,
          combos: this.session?.combos ?? [],
          modifiers: this.$modifiers,
          onModifier: (code: number, down: boolean) => this.setPanelModifier(code, down),
          onCombo: (codes: number[]) => this.sendCombo(codes),
          onText: (text: string) => this.sendText(text),
          onPhysicalKey: (event: KeyEvent): boolean => this.handleKeyInPanel(event)
        })
        .position({ left: 0, bottom: this.keyboardHeightVp })
        .onAreaChange((_previous: Area, area: Area) => {
          const height = Number(area.height);
          if (height !== this.panelContentHeight) {
            this.panelContentHeight = height;
            this.updateOcclusion();
          }
        })
      }

      if (this.showSidebar && this.session && !this.session.reconnecting) {
        SessionSidebar({
          session: this.session,
          settings: this.session.settings,
          prefs: this.prefs,
          codecs: this.codecs,
          imageAvailable: this.imageAvailable,
          onClose: () => this.setSidebar(false),
          onFiles: () => this.setFiles(true),
          onPrefs: (prefs: MobileControlPrefs) => this.engine?.updateMobilePrefs(prefs),
          onGameMode: () => this.engine?.toggleGameMode(),
          onSwitchDisplay: (id: number) => { this.engine?.reconnectWith({ displayId: id }); },
          onPaste: (result: PasteButtonOnClickResult) => { this.engine?.pasteFromButton(result); },
          onPrivacy: () => this.engine?.togglePrivacy(),
          onDisplaysOff: () => this.engine?.toggleDisplaysOff(),
          onPickImage: () => {
            if (this.abilityContext) this.engine?.pickAndSetPrivacyImage(this.abilityContext);
          },
          onClearImage: () => this.engine?.clearPrivacyImage(),
          onApply: (settings: StreamSettings) => this.applySettings(settings),
          onToggleStats: () => this.engine?.toggleShowStats(),
          onRefresh: () => UulanClient.requestKeyframe(),
          onDisconnect: () => this.leaveSession()
        })
      }

      if (this.session && this.session.transfers.length > 0) {
        TransferBar({
          items: this.session.transfers,
          viewportWidth: this.containerW,
          onCancel: (dir: TransferDirection) => { this.engine?.cancelTransfer(dir); }
        })
      }

      if (this.showFiles && this.session && !this.session.reconnecting && this.engine) {
        RemoteFilesSheet({
          info: this.session.info,
          startPath: this.session.remoteFilesPath,
          notice: this.toastText,
          viewportHeight: this.containerH,
          keyboardInset: this.keyboardHeightVp,
          receiving: this.receivingFiles(),
          engine: this.engine,
          context: this.abilityContext,
          onClose: () => this.setFiles(false)
        })
      }

      if (this.session?.reconnecting) {
        Stack() {
          Text('正在重新连接…').fontColor('#F3F5FA').fontSize(15)
            .padding({ left: 18, right: 18, top: 11, bottom: 11 })
            .backgroundColor('#E6141824').borderRadius(14)
        }
        .width('100%').height('100%').backgroundColor('#44000000')
        .hitTestBehavior(HitTestMode.Block)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
    .onAreaChange((_old: Area, area: Area) => this.updateArea(area))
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
const CLICK_DWELL_MS: number = 35;

class SessionTouchGesture {
  mode: TouchMode = 'trackpad';
  naturalScroll: boolean = true;
  relativeMode: boolean = false;
  hapticEnabled: boolean = true;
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
  private pendingClickTimer: number = -1;
  private pendingClickButton: number = -1;
  private pendingClickX: number = 0.5;
  private pendingClickY: number = 0.5;
  private pendingClickHere: boolean = false;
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
      if (touches.length === 1) {
        if (this.fingers !== 0) this.cancel();
        this.start(touches[0].x, touches[0].y, now);
      } else if (touches.length >= 2) {
        this.startMultiple(touches, now);
      }
      return;
    }
    if (event.type === TouchType.Move) {
      if (touches.length === 1) {
        if (this.fingers === 0) this.start(touches[0].x, touches[0].y, now);
        else if (this.fingers === 1) this.moveSingle(touches[0].x, touches[0].y, now);
      } else if (touches.length === 2) {
        if (this.fingers !== 2) this.startMultiple(touches, now);
        if (this.maxFingers <= 2) this.moveTwo(touches[0], touches[1], now);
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
    this.flushPendingClick();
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
    this.flushPendingClick();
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
    this.flushPendingClick();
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
    if (this.hapticEnabled) {
      const effect: vibrator.VibratePreset = { type: 'preset', effectId: 'haptic.effect.soft', count: 1 };
      const attribute: vibrator.VibrateAttribute = { usage: 'touch' };
      Promise.resolve().then(() => vibrator.startVibration(effect, attribute)).catch(() => {});
    }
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
    this.flushPendingClick();
    const x = this.pointerX;
    const y = this.pointerY;
    const here = this.relativeMode;
    this.sink.mouseButton(button, true, x, y, here);
    this.pendingClickButton = button;
    this.pendingClickX = x;
    this.pendingClickY = y;
    this.pendingClickHere = here;
    this.pendingClickTimer = setTimeout(() => {
      this.pendingClickTimer = -1;
      const btn = this.pendingClickButton;
      this.pendingClickButton = -1;
      if (btn >= 0) this.sink.mouseButton(btn, false, this.pendingClickX, this.pendingClickY, this.pendingClickHere);
    }, CLICK_DWELL_MS);
  }

  private flushPendingClick(): void {
    if (this.pendingClickTimer !== -1) {
      clearTimeout(this.pendingClickTimer);
      this.pendingClickTimer = -1;
    }
    if (this.pendingClickButton >= 0) {
      const btn = this.pendingClickButton;
      this.pendingClickButton = -1;
      this.sink.mouseButton(btn, false, this.pendingClickX, this.pendingClickY, this.pendingClickHere);
    }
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
