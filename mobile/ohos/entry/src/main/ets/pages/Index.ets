import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppearanceId, ConnectionPreset, DiscoveredHost, MobileControlPrefs, SavedHostItem, StreamSettings,
  UiConfig } from '../model/Models';
import { SessionEngine, SessionSnapshot } from '../model/SessionEngine';
import { LIGHT_THEME, resolveTheme, ThemePalette } from '../model/Theme';
import { UpdateChecker } from '../model/UpdateChecker';
import { AboutView } from '../views/AboutView';
import { DeviceConnectRequest, DevicesView } from '../views/DevicesView';
import { SettingsView } from '../views/SettingsView';

interface SessionReturnParams {
  error?: string;
}

@Entry
@Component
struct Index {
  @StorageProp('systemColorMode') @Watch('refreshTheme')
  private systemColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State private theme: ThemePalette = LIGHT_THEME;
  @State private state: SessionSnapshot | null = null;
  @State private tab: number = 0;
  @State private connectError: string = '';
  @State private scanning: boolean = false;
  @State private scanError: string = '';
  @State private discovered: DiscoveredHost[] = [];
  @State private settingsNotice: string = '';
  private engine?: SessionEngine;
  private abilityContext?: common.UIAbilityContext;
  private unsubscribe?: () => void;
  private active: boolean = false;
  private shown: boolean = false;
  private connectRequest: number = 0;
  private navigating: boolean = false;
  private noticeId: number = 0;
  private consumedRouteError: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.abilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.engine = SessionEngine.get(this.abilityContext);
    this.unsubscribe = this.engine.subscribe((state: SessionSnapshot) => {
      if (!this.shown && this.state !== null) return;
      this.state = state;
      this.refreshTheme();
      if (this.noticeId !== state.noticeId) {
        if (this.shown && !state.session) this.settingsNotice = state.notice;
        this.noticeId = state.noticeId;
      }
    });
    this.scanLan();
    this.engine.checkUpdates();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.shown = false;
    this.unsubscribe?.();
    if (this.state?.connecting) this.cancelConnecting();
  }

  onPageShow(): void {
    this.shown = true;
    if (this.engine) {
      this.state = this.engine.snapshot();
      this.refreshTheme();
    }
    const win = AppStorage.get<window.Window>('mainWindow');
    if (win) {
      win.setPreferredOrientation(window.Orientation.PORTRAIT).catch(() => {});
      win.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
      win.setWindowKeepScreenOn(false).catch(() => {});
      this.styleSystemBars();
    }
    const params = this.getUIContext().getRouter().getParams() as SessionReturnParams | undefined;
    if (!this.consumedRouteError && params?.error) {
      this.consumedRouteError = true;
      this.connectError = params.error;
      this.tab = 0;
    }
  }

  onPageHide(): void {
    this.shown = false;
  }

  private refreshTheme(): void {
    const palette = resolveTheme(this.state?.appearance ?? AppearanceId.System, this.systemColorMode);
    if (palette.isDark !== this.theme.isDark) {
      this.theme = palette;
      if (this.shown) this.styleSystemBars();
    }
  }

  private styleSystemBars(): void {
    const win = AppStorage.get<window.Window>('mainWindow');
    win?.setWindowSystemBarProperties({
      statusBarColor: this.theme.bg, navigationBarColor: this.theme.tabBg,
      statusBarContentColor: this.theme.textPrimary, navigationBarContentColor: this.theme.textPrimary
    }).catch(() => {});
  }

  private async scanLan(): Promise<void> {
    const engine = this.engine;
    if (!engine || this.scanning) return;
    this.scanning = true;
    this.scanError = '';
    try {
      const discovered = await engine.discover(this.state?.savedHosts ?? []);
      if (this.active) this.discovered = discovered;
    } catch (error) {
      if (this.active) this.scanError = (error as Error).message || '无法扫描局域网';
    } finally {
      this.scanning = false;
    }
  }

  private applyPreset(preset: ConnectionPreset): void {
    this.engine?.updateSettings((value: StreamSettings) => {
      value.resolution = preset.resolution;
      value.fps = preset.fps;
      value.quality = preset.quality;
      value.codec = preset.codec;
      value.chroma444 = preset.chroma444;
    });
  }

  private cancelConnecting(): void {
    ++this.connectRequest;
    this.engine?.cancelConnecting();
  }

  private async connect(request: DeviceConnectRequest): Promise<void> {
    const engine = this.engine;
    if (!engine || this.state?.connecting || this.navigating) return;
    const serial = ++this.connectRequest;
    this.connectError = '';
    try {
      await engine.connectEndpoint(request.address, request.password, request.remember, request.name,
        request.displayId, request.nativeWidth, request.nativeHeight);
      if (!this.active || serial !== this.connectRequest) return;
      if (!this.state?.session) {
        this.connectError = this.state?.closeReason || '连接已断开';
        return;
      }
      this.navigating = true;
      try {
        await this.getUIContext().getRouter().pushUrl({ url: 'pages/SessionPage' });
      } catch (error) {
        engine.disconnect();
        this.connectError = '打开会话失败 · ' + (error as Error).message;
      } finally {
        this.navigating = false;
      }
    } catch (error) {
      if (this.active && serial === this.connectRequest) {
        this.connectError = (error as Error).message || '连接失败，请检查地址、密码和网络';
      }
    }
  }

  private async openRelease(url: string): Promise<void> {
    if (!this.abilityContext) return;
    try {
      await UpdateChecker.openReleasePage(this.abilityContext, url);
    } catch (error) {
      this.connectError = '无法打开下载页 · ' + ((error as Error).message || '未找到浏览器');
    }
  }

  @Builder
  private tabLabel(label: string, index: number) {
    Column() {
      Text(label)
        .height(36).width('84%').constraintSize({ maxWidth: 118 }).borderRadius(10).textAlign(TextAlign.Center)
        .fontSize(14).fontWeight(this.tab === index ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.tab === index ? this.theme.accentText : this.theme.textSecondary)
        .backgroundColor(this.tab === index ? this.theme.accentSoft : this.theme.tabBg)
    }
    .height('100%').width('100%').justifyContent(FlexAlign.Center)
  }

  build() {
    Column() {
      if (this.state && this.engine) {
        Tabs({ barPosition: BarPosition.End, index: this.tab }) {
          TabContent() {
            DevicesView({
              theme: this.theme, settings: this.state.settings, hevcAvailable: this.state.codecs.hevcAvailable,
              hevc444Available: this.state.codecs.hevc444Available, update: this.state.update,
              connecting: this.state.connecting, scanning: this.scanning, scanError: this.scanError,
              connectError: this.connectError, discovered: this.discovered, savedHosts: this.state.savedHosts,
              onConnect: (request: DeviceConnectRequest) => { this.connect(request); },
              onCancelConnecting: () => this.cancelConnecting(),
              onRefresh: () => { this.scanLan(); },
              onConnectError: (message: string) => this.connectError = message,
              onPreset: (preset: ConnectionPreset) => this.applyPreset(preset),
              onOpenRelease: (url: string) => { this.openRelease(url); },
              onDismissUpdate: () => this.engine?.dismissUpdate(),
              onSkipUpdate: () => this.engine?.skipUpdate(),
              onEditHost: (addr: string, port: number, updated: SavedHostItem) =>
                this.engine?.editSavedHost(addr, port, updated),
              onDeleteHost: (addr: string, port: number) => this.engine?.removeSavedHost(addr, port)
            })
          }
          .tabBar(this.tabLabel('设备', 0))

          TabContent() {
            SettingsView({
              theme: this.theme, settings: this.state.settings, prefs: this.state.prefs, appearance: this.state.appearance,
              hevcAvailable: this.state.codecs.hevcAvailable, hevc444Available: this.state.codecs.hevc444Available,
              hasPrivacyImage: this.state.hasPrivacyImage, notice: this.settingsNotice,
              onSettings: (update: (settings: StreamSettings) => void) => this.engine?.updateSettings(update),
              onPrefs: (prefs: MobileControlPrefs) => this.engine?.updateMobilePrefs(prefs),
              onAppearance: (appearance: AppearanceId) =>
                this.engine?.updateUiConfig((ui: UiConfig) => { ui.appearance = appearance; }),
              onPickPrivacyImage: () => {
                if (this.abilityContext) this.engine?.pickAndSetPrivacyImage(this.abilityContext);
              },
              onClearPrivacyImage: () => this.engine?.clearPrivacyImage()
            })
          }
          .tabBar(this.tabLabel('设置', 1))

          TabContent() {
            AboutView({
              theme: this.theme, version: this.engine.getAppVersionLabel(), update: this.state.update,
              downloadDir: this.engine.downloadDirPath(), codecs: this.state.codecs, abilityContext: this.abilityContext,
              onCheckUpdate: () => this.engine?.checkUpdates(true)
            })
          }
          .tabBar(this.tabLabel('关于', 2))
        }
        .width('100%').height('100%')
        .barMode(BarMode.Fixed).barHeight(54).barBackgroundColor(this.theme.tabBg)
        .divider({ strokeWidth: '1px', color: this.theme.divider })
        .onChange((index: number) => this.tab = index)
      }
    }
    .width('100%').height('100%').backgroundColor(this.theme.bg)
  }
}
