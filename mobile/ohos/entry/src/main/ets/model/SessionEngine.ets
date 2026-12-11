import { common } from '@kit.AbilityKit';
import { dataSharePredicates, preferences } from '@kit.ArkData';
import { display } from '@kit.ArkUI';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { taskpool } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import uulan from 'libuulan_ohos.so';
import { BackgroundKeeper } from './BackgroundKeeper';
import { ClipboardSync } from './ClipboardSync';
import { Keys } from './Keys';
import {
  ActiveSessionState, AddressParser, AppConfig, AppearanceId, clamp, CodecPrefId, defaultMobilePrefs, DeviceCodecSummary,
  DiscoveredHost, EV_CHROMA, EV_CLIPBOARD, EV_CLIPBOARD_FILES, EV_CLOSED, EV_NOTICE, EV_PRIVACY, EV_STREAM_SIZE,
  EV_TRANSFER, FrameSize, LocalDownloadItem, MobileControlPrefs, NativeEvent, parseRemoteDirListing, parseTransferList,
  RemoteComboItem, RemoteDirListing, ResolutionOption, SavedHostItem, SessionInfo, SessionRuntimeState, StatsSnapshot,
  StreamSettings, TransferDirection, TransferItem, UiConfig
} from './Models';
import { applyAppearance } from './Theme';
import { AppVersion, UpdateChecker, UpdateUiState } from './UpdateChecker';

const CLOSED_RETRY: number = 1;
const CLOSED_BY_HOST_BYE: number = 2;
const MAX_AUTO_ATTEMPTS: number = 3;
const AUTO_COOLDOWN_MS: number = 10000;
const FILE_LINK_CLOSED: string = '文件传输连接已断开';

interface ConnectParams {
  host: string;
  port: number;
  password: string;
  display_id: number;
  cursor_in_video: boolean;
  viewport_w: number;
  viewport_h: number;
  screen_w: number;
  screen_h: number;
  screen_scale: number;
}

interface DiscoveryProbe {
  addr: string;
  port: number;
}

export interface ReconnectOptions {
  settings?: StreamSettings;
  displayId?: number;
  gameMode?: boolean;
}

export interface SessionSnapshot {
  session: ActiveSessionState | null;
  connecting: boolean;
  prefs: MobileControlPrefs;
  codecs: DeviceCodecSummary;
  hasPrivacyImage: boolean;
  notice: string;
  noticeId: number;
  closeReason: string;
  settings: StreamSettings;
  appearance: AppearanceId;
  savedHosts: SavedHostItem[];
  update: UpdateUiState;
}

class ConnectionTarget {
  readonly host: string;
  readonly port: number;
  readonly password: string;
  readonly remember: boolean;
  readonly hostNameHint: string;
  readonly displayId: number;
  readonly nativeWidth: number;
  readonly nativeHeight: number;
  settings: StreamSettings;
  readonly gameMode: boolean;

  constructor(host: string, port: number, password: string, remember: boolean, hostNameHint: string,
    displayId: number, nativeWidth: number, nativeHeight: number, settings: StreamSettings, gameMode: boolean) {
    this.host = host;
    this.port = port;
    this.password = password;
    this.remember = remember;
    this.hostNameHint = hostNameHint;
    this.displayId = displayId;
    this.nativeWidth = nativeWidth;
    this.nativeHeight = nativeHeight;
    this.settings = settings;
    this.gameMode = gameMode;
  }
}

class OpenSession {
  readonly info: SessionInfo;
  readonly epoch: number;
  readonly events: NativeEvent[];

  constructor(info: SessionInfo, epoch: number, events: NativeEvent[]) {
    this.info = info;
    this.epoch = epoch;
    this.events = events;
  }
}

class AutoReconnect {
  attempts: number = 0;
  running: boolean = false;
  readonly generation: number;
  readonly target: ConnectionTarget;
  readonly privacyMode: number;
  readonly reason: string;

  constructor(generation: number, target: ConnectionTarget, privacyMode: number, reason: string) {
    this.generation = generation;
    this.target = target;
    this.privacyMode = privacyMode;
    this.reason = reason;
  }
}

class PhotoDataHandler implements photoAccessHelper.MediaAssetDataHandler<ArrayBuffer> {
  private readonly done: (data: ArrayBuffer) => void;

  constructor(done: (data: ArrayBuffer) => void) {
    this.done = done;
  }

  onDataPrepared(data: ArrayBuffer): void {
    this.done(data);
  }
}

class SendBatch {
  readonly dir: string;
  copying: boolean = false;
  submitted: boolean = false;
  sawSend: boolean = false;
  cancelWhenStarted: boolean = false;

  constructor(dir: string) {
    this.dir = dir;
  }
}

@Concurrent
function stageUploads(uris: string[], batchDir: string): string[] {
  const staged: string[] = [];
  for (let index = 0; index < uris.length; index++) {
    const uri = uris[index];
    const dir = batchDir + '/' + index;
    fileIo.mkdirSync(dir, true);
    const rawName = new fileUri.FileUri(uri).name;
    const name = rawName.replace(/[\\/:*?"<>|\x00-\x1f]/g, '_').trim();
    const path = dir + '/' + (!name || name === '.' || name === '..' ? 'file_' + index : name);
    const source = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.copyFileSync(source.fd, path);
    } finally {
      fileIo.closeSync(source);
    }
    staged.push(path);
  }
  return staged;
}

@Concurrent
function copyDownload(sourcePath: string, destUri: string): boolean {
  const source = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
  try {
    const dest = fileIo.openSync(destUri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.copyFileSync(source.fd, dest.fd);
      return true;
    } finally {
      fileIo.closeSync(dest);
    }
  } finally {
    fileIo.closeSync(source);
  }
}

export class SessionEngine {
  private static instance?: SessionEngine;
  private config: AppConfig;
  private session: ActiveSessionState | null = null;
  private mobilePrefs: MobileControlPrefs = defaultMobilePrefs();
  private codecSummary: DeviceCodecSummary;
  private context?: common.UIAbilityContext;
  private backgroundKeeper?: BackgroundKeeper;
  private activeViewerId: number = 0;
  private fileConnected: boolean = false;
  private fileConnection: Promise<boolean> | null = null;
  private sendBatch: SendBatch | null = null;
  private nextBatchId: number = 0;
  private prefsStore?: preferences.Preferences;
  private updateChecker?: UpdateChecker;
  updateState: UpdateUiState = new UpdateUiState();
  private imageAvailable: boolean;
  private selectingImage: boolean = false;
  private observerList: ((state: SessionSnapshot) => void)[] = [];
  private clipboard: ClipboardSync = new ClipboardSync();
  private target: ConnectionTarget | null = null;
  private generation: number = 0;
  private openingGeneration: number = 0;
  private activeEpoch: number = 0;
  private earlyEvents: NativeEvent[] = [];
  private connecting: boolean = false;
  private foreground: boolean = true;
  private pendingAutoReconnectReason: string = '';
  private lastAutoAt: number = 0;
  private autoReconnect: AutoReconnect | null = null;
  private autoTimer: number = -1;
  private privacyMode: number = 0;
  private notice: string = '';
  private noticeId: number = 0;
  private closeReason: string = '';
  private statsTimer: number = -1;
  private lastStatsAt: number = 0;
  private lastTrafficAt: number = 0;
  private lastBytes: number = 0;
  private lastDecoded: number = 0;
  private lastRendered: number = 0;
  private silenceProbeCount: number = 0;
  private awaitingFrameSince: number = 0;
  private awaitingFrameProbed: boolean = false;
  private lastInputProbeAt: number = 0;
  private viewportW: number = 0;
  private viewportH: number = 0;

  private constructor() {
    this.config = AppConfig.fromJsonString(uulan.configLoad());
    this.codecSummary = JSON.parse(uulan.queryCodecs()) as DeviceCodecSummary;
    this.imageAvailable = uulan.hasPrivacyImage();
    this.config.settings = this.sanitizeSettings(this.config.settings);
    uulan.setEventCallback((json: string) => this.onNative(JSON.parse(json) as NativeEvent));
  }

  static get(context?: common.UIAbilityContext): SessionEngine {
    if (!SessionEngine.instance) SessionEngine.instance = new SessionEngine();
    const engine = SessionEngine.instance;
    const ability = context ?? AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ability && !engine.context) engine.attachContext(ability);
    return engine;
  }

  private attachContext(context: common.UIAbilityContext): void {
    this.context = context;
    this.backgroundKeeper = new BackgroundKeeper(context);
    this.updateChecker = new UpdateChecker(context, (state: UpdateUiState) => {
      this.updateState = state;
      this.publish();
    });
    this.updateState = this.updateChecker.snapshot;
    try {
      const options: preferences.Options = { name: 'uulan_mobile_prefs' };
      const store = preferences.getPreferencesSync(context, options);
      this.prefsStore = store;
      const mode = store.getSync('touch_mode', this.mobilePrefs.touchMode) as string;
      const prefsVersion = store.getSync('prefs_version', 1) as number;
      let naturalScroll = store.getSync('natural_scroll', this.mobilePrefs.naturalScroll) as boolean;
      if (prefsVersion < 2) {
        naturalScroll = true;
        store.putSync('natural_scroll', true);
        store.putSync('prefs_version', 2);
        store.flush().catch(() => {});
      }
      this.mobilePrefs = {
        touchMode: mode === 'direct' ? 'direct' : 'trackpad',
        sensitivity: clamp(store.getSync('sensitivity', this.mobilePrefs.sensitivity) as number, 0.4, 2.5),
        naturalScroll,
        haptic: store.getSync('haptic', this.mobilePrefs.haptic) as boolean,
        keepScreenOn: store.getSync('keep_screen_on', this.mobilePrefs.keepScreenOn) as boolean
      };
    } catch (_error) {
      this.prefsStore = undefined;
    }
  }

  subscribe(fn: (state: SessionSnapshot) => void): () => void {
    this.observerList.push(fn);
    fn(this.snapshot());
    return () => {
      this.observerList = this.observerList.filter((observer: (state: SessionSnapshot) => void) => observer !== fn);
    };
  }

  snapshot(): SessionSnapshot {
    return {
      session: this.session?.copy() ?? null, connecting: this.connecting, prefs: this.mobilePrefs,
      codecs: this.codecSummary, hasPrivacyImage: this.imageAvailable, notice: this.notice,
      noticeId: this.noticeId, closeReason: this.closeReason, settings: this.config.settings,
      appearance: this.config.ui.appearance ?? AppearanceId.System, savedHosts: this.config.hosts, update: this.updateState
    };
  }

  private publish(): void {
    const state = this.snapshot();
    this.observerList.slice().forEach((observer: (state: SessionSnapshot) => void) => observer(state));
  }

  private showNotice(text: string): void {
    if (!text) return;
    this.notice = text;
    ++this.noticeId;
    if (this.session) this.session.notice = text;
    this.publish();
  }

  getActiveSessionInfo(): SessionInfo | null { return this.session?.info ?? null; }
  getConfig(): AppConfig { return this.config; }

  checkUpdates(force: boolean = false): void { this.updateChecker?.check(force); }
  skipUpdate(): void { this.updateChecker?.skip(); }
  dismissUpdate(): void { this.updateChecker?.dismiss(); }

  getAppVersionLabel(): AppVersion {
    return this.updateChecker?.version ?? { versionName: '', versionCode: 0 };
  }

  updateUiConfig(updater: (ui: UiConfig) => void): void {
    const before = this.config.ui.appearance;
    updater(this.config.ui);
    const appearance = this.config.ui.appearance ?? AppearanceId.System;
    this.saveConfig();
    if (this.context && before !== appearance) {
      try {
        applyAppearance(this.context, appearance);
      } catch (_error) {
        this.showNotice('无法应用系统栏外观');
        return;
      }
    }
    this.publish();
  }

  editSavedHost(oldAddr: string, oldPort: number, updated: SavedHostItem): void {
    const endpoint = AddressParser.parseHostPort(updated.addr + ':' + updated.port);
    const hosts = this.config.hosts;
    const index = hosts.findIndex((host: SavedHostItem) => host.addr === oldAddr && host.port === oldPort);
    if (index < 0) throw new Error('这条连接记录已删除');
    if (hosts.some((host: SavedHostItem, i: number) => i !== index &&
      host.addr.toLowerCase() === endpoint.host.toLowerCase() && host.port === endpoint.port)) {
      throw new Error('已有相同地址和端口的连接记录');
    }
    const edited: SavedHostItem = {
      addr: endpoint.host, port: endpoint.port, name: updated.name.trim() || endpoint.host, password: updated.password,
      display_id: updated.display_id, last_used: updated.last_used, os: updated.os
    };
    const next = hosts.slice();
    next[index] = edited;
    this.config.hosts = next;
    this.saveConfig();
    this.publish();
  }

  removeSavedHost(addr: string, port: number): void {
    this.config.hosts = this.config.hosts.filter((host: SavedHostItem) => host.addr !== addr || host.port !== port);
    this.saveConfig();
    this.publish();
  }

  private rememberHost(address: string, port: number, password: string, name: string, os: number, displayId: number = 0): void {
    const item: SavedHostItem = {
      addr: address, port, password, name: name || address, os, display_id: displayId,
      last_used: Math.floor(Date.now() / 1000)
    };
    this.config.hosts = this.config.hosts.filter((host: SavedHostItem) =>
      host.addr.toLowerCase() !== address.toLowerCase() || host.port !== port);
    this.config.hosts.unshift(item);
    this.config.hosts = this.config.hosts.slice(0, 20);
    this.saveConfig();
  }

  async discover(saved: SavedHostItem[]): Promise<DiscoveredHost[]> {
    const probes: DiscoveryProbe[] = saved.map((host: SavedHostItem): DiscoveryProbe => {
      return { addr: host.addr, port: host.port };
    });
    const response = JSON.parse(await uulan.discover(0, JSON.stringify(probes), 900)) as DiscoveredHost[];
    return Array.isArray(response) ? response : [];
  }

  nativeState(): SessionRuntimeState {
    return JSON.parse(uulan.getSessionState()) as SessionRuntimeState;
  }

  getCombos(hostOs: number): RemoteComboItem[] {
    const result = JSON.parse(uulan.combos(hostOs)) as RemoteComboItem[];
    if (Array.isArray(result) && result.length > 0) return result;
    const modifier = hostOs === 0 ? Keys.WIN : Keys.CTRL;
    const label = hostOs === 0 ? '⌘' : 'Ctrl+';
    return [
      { index: 0, label: '复制', keys: label + 'C', scancodes: [modifier, Keys.KEY_C] },
      { index: 1, label: '粘贴', keys: label + 'V', scancodes: [modifier, Keys.KEY_V] },
      { index: 2, label: '撤销', keys: label + 'Z', scancodes: [modifier, Keys.KEY_Z] }
    ];
  }

  private sanitizeSettings(value: StreamSettings): StreamSettings {
    const settings = value.copy();
    if (!this.codecSummary.hevcAvailable && settings.codec === CodecPrefId.Hevc) settings.codec = CodecPrefId.Auto;
    if (!this.codecSummary.hevc444Available || settings.codec === CodecPrefId.H264) settings.chroma444 = false;
    return settings;
  }

  private saveConfig(): void {
    if (!uulan.configSave(this.config.toJsonString())) this.showNotice('保存会话设置失败');
  }

  private resolveViewport(w: number, h: number, res: ResolutionOption): FrameSize {
    let longSide = Math.max(w, h);
    let shortSide = Math.min(w, h);
    try {
      const screen = display.getDefaultDisplaySync();
      longSide = Math.max(longSide, Math.max(screen.width, screen.height));
      shortSide = Math.max(shortSide, Math.min(screen.width, screen.height));
    } catch (_error) {}
    if (res.reqWidth === 0 || res.id === ResolutionOption.R2160.id) {
      return { width: 3840, height: 2160 };
    }
    return {
      width: Math.min(3840, Math.max(longSide, res.reqWidth)),
      height: Math.min(2160, Math.max(shortSide, res.reqHeight))
    };
  }

  setViewport(w: number, h: number): void {
    if (w < 1 || h < 1) return;
    const res = this.session?.settings.resolution ?? this.config.settings.resolution;
    const target = this.resolveViewport(w, h, res);
    if (this.viewportW === target.width && this.viewportH === target.height) return;
    this.viewportW = target.width;
    this.viewportH = target.height;
    hilog.info(0x3200, 'UulanEngine', 'setViewport: %{public}dx%{public}d (res=%{public}s)',
      target.width, target.height, res.id);
    uulan.setViewport(target.width, target.height);
  }

  noteUserInputActivity(): void {
    if (!this.session || this.session.reconnecting || !this.foreground) return;
    const now = Date.now();
    if (this.awaitingFrameSince === 0) {
      this.awaitingFrameSince = now;
      this.awaitingFrameProbed = false;
    }
  }

  private buildConnection(target: ConnectionTarget): string {
    const settings = target.settings;
    const payload = JSON.parse(uulan.buildParams(JSON.stringify(settings.toJson()), target.password, target.displayId,
      target.nativeWidth, target.nativeHeight, this.codecSummary.hevcAvailable)) as ConnectParams;
    const screen = display.getDefaultDisplaySync();
    payload.host = target.host;
    payload.port = target.port;
    payload.password = target.password;
    payload.display_id = target.displayId;
    payload.cursor_in_video = settings.cursorInVideo || target.gameMode;
    payload.screen_w = Math.max(screen.width, screen.height);
    payload.screen_h = Math.min(screen.width, screen.height);
    payload.screen_scale = Math.max(100, Math.round(screen.densityPixels * 100));
    const vp = this.resolveViewport(payload.screen_w, payload.screen_h, settings.resolution);
    payload.viewport_w = vp.width;
    payload.viewport_h = vp.height;
    return JSON.stringify(payload);
  }

  async connectEndpoint(rawAddr: string, password: string, rememberPassword: boolean, hostNameHint: string = '',
    displayId?: number, nativeWidth: number = 0, nativeHeight: number = 0,
    presetSettings?: StreamSettings): Promise<SessionInfo> {
    const endpoint = AddressParser.parseHostPort(rawAddr);
    const saved = this.config.hosts.find((host: SavedHostItem) =>
      host.addr.toLowerCase() === endpoint.host.toLowerCase() && host.port === endpoint.port);
    const target = new ConnectionTarget(endpoint.host, endpoint.port, password, rememberPassword, saved?.name || hostNameHint,
      displayId ?? saved?.display_id ?? 0, nativeWidth, nativeHeight,
      this.sanitizeSettings(presetSettings ?? this.config.settings), false);
    return this.connectNew(target);
  }

  private async connectNew(target: ConnectionTarget): Promise<SessionInfo> {
    if (this.connecting || this.session?.reconnecting) throw new Error('正在连接，请稍候');
    if (this.session) this.disconnect();
    const generation = ++this.generation;
    this.connecting = true;
    this.closeReason = this.notice = '';
    this.lastAutoAt = 0;
    this.publish();
    try {
      const opened = await this.open(target, generation);
      this.connecting = false;
      this.install(opened, target, 0);
      return opened.info;
    } finally {
      if (generation === this.generation && this.connecting) {
        this.connecting = false;
        this.publish();
      }
    }
  }

  cancelConnecting(): void {
    if (!this.connecting) return;
    ++this.generation;
    this.connecting = false;
    this.openingGeneration = 0;
    this.earlyEvents = [];
    uulan.cancelConnecting();
    this.publish();
  }

  private async open(target: ConnectionTarget, generation: number): Promise<OpenSession> {
    this.openingGeneration = generation;
    this.earlyEvents = [];
    try {
      const info = SessionInfo.fromJson(await uulan.connect(this.buildConnection(target)));
      if (generation !== this.generation) throw new Error('连接已取消');
      const epoch = this.nativeState().epoch ?? 0;
      return new OpenSession(info, epoch, this.earlyEvents);
    } finally {
      if (generation === this.openingGeneration) {
        this.openingGeneration = 0;
        this.earlyEvents = [];
      }
    }
  }

  private install(opened: OpenSession, target: ConnectionTarget, privacyMode: number): void {
    const info = opened.info;
    const selected = info.displays.find(item => item.id === info.displayId);
    const actual = new ConnectionTarget(target.host, target.port, target.password, target.remember,
      target.hostNameHint || info.hostName, info.displayId, selected?.width ?? target.nativeWidth,
      selected?.height ?? target.nativeHeight, target.settings, target.gameMode);
    this.target = actual;
    this.activeEpoch = opened.epoch;
    this.activeViewerId = info.token >>> 0;
    const previousPath = this.session?.remoteFilesPath ?? '';
    this.session = new ActiveSessionState(info, target.settings, this.getCombos(info.hostOs));
    this.session.remoteFilesPath = previousPath;
    this.backgroundKeeper?.setAudioSessionActive(info.audio && target.settings.audio);
    this.session.gameMode = target.gameMode;
    this.session.stats.width = info.width;
    this.session.stats.height = info.height;
    this.session.stats.codecLabel = info.codecLabel;
    this.session.stats.mbps = info.kbps / 1000;
    this.session.stats.fps = info.fps;
    this.session.stats.renderedFps = info.fps;
    this.privacyMode = privacyMode;
    this.clipboard.reset();
    this.resetStats();
    this.rememberHost(actual.host, actual.port, actual.remember ? actual.password : '', actual.hostNameHint,
      info.hostOs, info.displayId);
    uulan.setVisible(this.foreground);
    if (this.viewportW > 0 && this.viewportH > 0) uulan.setViewport(this.viewportW, this.viewportH);
    this.publish();
    for (const event of opened.events) this.onNative(event);
    if (this.activeEpoch === opened.epoch && privacyMode > 0) this.setPrivacyMode(privacyMode);
  }

  async reconnectWith(options: ReconnectOptions): Promise<boolean> {
    const old = this.target;
    const session = this.session;
    if (!old || !session || session.reconnecting) return false;
    const id = options.displayId ?? old.displayId;
    const selected = session.info.displays.find(item => item.id === id);
    const settings = this.sanitizeSettings(options.settings ?? old.settings);
    const requested = new ConnectionTarget(old.host, old.port, old.password, old.remember, old.hostNameHint,
      id, selected?.width ?? old.nativeWidth, selected?.height ?? old.nativeHeight, settings,
      options.gameMode ?? old.gameMode);
    const mode = this.privacyMode;
    const generation = ++this.generation;
    this.enterReconnect();
    try {
      const opened = await this.open(requested, generation);
      if (options.settings) {
        this.config.settings = settings.copy();
      }
      this.install(opened, requested, mode);
      return true;
    } catch (_error) {
      if (generation !== this.generation) return false;
      try {
        const restored = await this.open(old, generation);
        this.install(restored, old, mode);
        if (generation === this.generation) this.showNotice('新设置无法生效，已恢复原设置');
      } catch (rollbackError) {
        if (generation === this.generation) this.disconnect((rollbackError as Error).message || '恢复原设置失败');
      }
      return false;
    }
  }

  private enterReconnect(): void {
    if (!this.session) return;
    this.session.reconnecting = true;
    this.activeEpoch = 0;
    this.resetFileSession();
    this.stopStats();
    this.publish();
    uulan.releaseAll();
  }

  private onNative(event: NativeEvent): void {
    if (this.openingGeneration > 0) {
      this.earlyEvents.push(event);
      return;
    }
    const session = this.session;
    if (!session || this.activeEpoch === 0 || event.epoch !== this.activeEpoch) return;
    switch (event.kind) {
      case EV_CLIPBOARD:
        if (session.info.clipboard) this.clipboard.applyRemoteText(event.text);
        break;
      case EV_PRIVACY:
        session.privacyOn = event.a === 1 || event.a === 3;
        session.displaysOff = event.a === 3;
        session.privacySupported = event.a !== 2;
        this.privacyMode = session.displaysOff ? 2 : (session.privacyOn ? 1 : 0);
        if (event.text) this.showNotice(event.text);
        else this.publish();
        break;
      case EV_STREAM_SIZE:
        if (event.a > 0 && event.b > 0) {
          session.streamWidth = event.a;
          session.streamHeight = event.b;
          this.awaitingFrameSince = Date.now();
          this.awaitingFrameProbed = false;
          hilog.info(0x3200, 'UulanEngine', 'streamSize: %{public}dx%{public}d', event.a, event.b);
          this.publish();
        }
        break;
      case EV_CHROMA:
        session.info.chroma444 = event.a !== 0;
        if (!session.info.chroma444) this.showNotice('对方已从 4:4:4 降级为 4:2:0');
        else this.publish();
        break;
      case EV_NOTICE:
        this.showNotice(event.text);
        break;
      case EV_CLIPBOARD_FILES:
        this.showNotice('对方复制了文件');
        break;
      case EV_TRANSFER:
        this.updateTransfers(session, parseTransferList(event.text));
        break;
      case EV_CLOSED:
        this.handleClosed(event.a, event.text || '连接已断开');
        break;
    }
  }

  private fatalReconnect(error: string): boolean {
    return /密码|版本|协议不兼容|password|version|authentication/i.test(error);
  }

  private handleClosed(flags: number, reason: string): void {
    if ((flags & CLOSED_RETRY) !== 0 && (flags & CLOSED_BY_HOST_BYE) === 0 && !this.fatalReconnect(reason)) {
      this.startAutoReconnect(reason);
    } else {
      this.disconnect(reason);
    }
  }

  private startAutoReconnect(reason: string): void {
    if (!this.target || this.autoReconnect) return;
    if (this.foreground && Date.now() - this.lastAutoAt < AUTO_COOLDOWN_MS) {
      this.disconnect(reason);
      return;
    }
    const job = new AutoReconnect(++this.generation, this.target, this.privacyMode, reason);
    this.autoReconnect = job;
    this.enterReconnect();
    if (this.foreground) this.scheduleAutoReconnect(job, 0);
    else this.pendingAutoReconnectReason = reason;
  }

  private scheduleAutoReconnect(job: AutoReconnect, delay: number): void {
    if (this.autoTimer !== -1 || job.running || this.autoReconnect !== job) return;
    this.autoTimer = setTimeout(() => {
      this.autoTimer = -1;
      if (this.foreground && this.autoReconnect === job) this.tryAutoReconnect(job);
    }, delay);
  }

  private async tryAutoReconnect(job: AutoReconnect): Promise<void> {
    if (job.attempts === 0) {
      if (Date.now() - this.lastAutoAt < AUTO_COOLDOWN_MS) {
        this.disconnect(job.reason);
        return;
      }
      this.lastAutoAt = Date.now();
    }
    this.pendingAutoReconnectReason = '';
    ++job.attempts;
    job.running = true;
    try {
      const opened = await this.open(job.target, job.generation);
      this.autoReconnect = null;
      this.install(opened, job.target, job.privacyMode);
      if (this.activeEpoch === opened.epoch) this.showNotice('已重新连接');
    } catch (error) {
      if (this.autoReconnect !== job || job.generation !== this.generation) return;
      const reason = (error as Error).message || job.reason;
      job.running = false;
      if (this.fatalReconnect(reason) || job.attempts >= MAX_AUTO_ATTEMPTS) {
        this.disconnect(reason);
      } else if (this.foreground) {
        this.scheduleAutoReconnect(job, 1000);
      } else {
        this.pendingAutoReconnectReason = reason;
      }
    }
  }

  onAppForeground(fg: boolean): void {
    if (fg) this.checkUpdates();
    if (this.foreground === fg) return;
    this.foreground = fg;
    this.backgroundKeeper?.setForeground(fg);
    uulan.setVisible(fg);
    if (!fg) {
      const job = this.autoReconnect;
      if (this.autoTimer !== -1 && job) {
        clearTimeout(this.autoTimer);
        this.autoTimer = -1;
        this.pendingAutoReconnectReason = job.reason;
      }
      return;
    }
    const job = this.autoReconnect;
    if (job && this.pendingAutoReconnectReason) this.scheduleAutoReconnect(job, job.attempts > 0 ? 1000 : 0);
  }

  disconnect(errorReason: string = ''): void {
    ++this.generation;
    this.connecting = false;
    this.activeEpoch = this.openingGeneration = 0;
    this.resetFileSession();
    this.earlyEvents = [];
    this.autoReconnect = null;
    this.pendingAutoReconnectReason = '';
    if (this.autoTimer !== -1) clearTimeout(this.autoTimer);
    this.autoTimer = -1;
    this.stopStats();
    this.clipboard.reset();
    this.privacyMode = 0;
    this.session = null;
    this.target = null;
    this.closeReason = errorReason;
    this.notice = '';
    this.viewportW = this.viewportH = 0;
    uulan.releaseAll();
    uulan.disconnect();
    this.publish();
  }

  shutdown(): void {
    this.disconnect();
    this.backgroundKeeper?.stopAll();
    uulan.setEventCallback(null);
    SessionEngine.instance = undefined;
  }

  private resetFileSession(): void {
    this.activeViewerId = 0;
    this.fileConnected = false;
    this.fileConnection = null;
    if (this.sendBatch) this.finishSendBatch(this.sendBatch);
    if (this.session) this.session.transfers = [];
    this.backgroundKeeper?.setTransferActive(false);
    this.backgroundKeeper?.setAudioSessionActive(false);
  }

  async ensureFileConnection(): Promise<boolean> {
    const epoch = this.activeEpoch;
    const viewer = this.activeViewerId;
    const target = this.target;
    const info = this.session?.info;
    if (epoch === 0 || viewer === 0 || !target || !info) return false;
    if (this.fileConnected) return true;
    if (!this.fileConnection) {
      this.fileConnection = uulan.viewerFileConnect(viewer, info.peerIp || target.host, target.port, viewer, epoch)
        .then((error: string | null): boolean => {
          if (this.activeEpoch !== epoch) return false;
          if (error !== null) this.showNotice(error);
          this.fileConnected = error === null;
          return this.fileConnected;
        }).catch((error: Error): boolean => {
          if (this.activeEpoch === epoch) this.showNotice(error.message || '无法建立文件连接');
          return false;
        }).finally(() => {
          if (this.activeEpoch === epoch) this.fileConnection = null;
        });
    }
    return this.fileConnection;
  }

  async listRemoteDir(path: string, hidden: boolean): Promise<RemoteDirListing> {
    const epoch = this.activeEpoch;
    if (await this.ensureFileConnection() && epoch === this.activeEpoch) {
      const viewer = this.activeViewerId;
      let result = parseRemoteDirListing(await uulan.filesListDir(viewer, path, hidden));
      if (epoch === this.activeEpoch && result.error === FILE_LINK_CLOSED) {
        this.fileConnected = false;
        if (await this.ensureFileConnection() && epoch === this.activeEpoch) {
          result = parseRemoteDirListing(await uulan.filesListDir(viewer, path, hidden));
        }
      }
      if (epoch === this.activeEpoch) return result;
    }
    return { dir: '', parent: null, entries: [], error: epoch === this.activeEpoch ? '无法建立文件连接' : '会话已切换' };
  }

  setRemoteFilesPath(path: string): void {
    if (this.session) this.session.remoteFilesPath = path;
  }

  async downloadRemoteFiles(paths: string[]): Promise<boolean> {
    const epoch = this.activeEpoch;
    if (paths.length === 0 || !await this.ensureFileConnection() || epoch !== this.activeEpoch) return false;
    const queued = await uulan.filesDownload(this.activeViewerId, JSON.stringify(paths));
    if (epoch !== this.activeEpoch) return false;
    if (!queued) this.fileConnected = false;
    this.showNotice(queued ? '已开始下载' : '下载请求失败');
    return queued;
  }

  async pullRemoteClipboardFiles(): Promise<void> {
    const epoch = this.activeEpoch;
    if (!this.session?.info.fileClip || !await this.ensureFileConnection() || epoch !== this.activeEpoch) return;
    uulan.filePull();
    this.showNotice('正在接收对方复制的文件…');
  }

  sendClipboardText(text: string): void {
    if (this.activeEpoch === 0 || !this.session?.info.clipboard || text.length === 0) return;
    uulan.sendClipboard(text);
    this.showNotice('已发送剪贴板文本');
  }

  async cancelTransfer(dir: TransferDirection): Promise<void> {
    const epoch = this.activeEpoch;
    if (this.activeViewerId === 0) return;
    if (dir === 'send' && this.deferSendCancel()) return;
    try {
      const viewer = this.activeViewerId;
      const cancelled = dir === 'send' ? await uulan.filesCancelSend(viewer) : await uulan.filesCancelRecv(viewer);
      if (!cancelled && this.activeEpoch === epoch) this.showNotice('当前传输已结束或无法取消');
    } catch (error) {
      if (this.activeEpoch === epoch) this.showNotice((error as Error).message || '取消传输失败');
    }
  }

  async cancelAllTransfers(): Promise<void> {
    const epoch = this.activeEpoch;
    if (this.activeViewerId === 0) return;
    if (this.deferSendCancel()) {
      if (this.session?.transfers.some((item: TransferItem) => item.dir === 'recv')) await this.cancelTransfer('recv');
      return;
    }
    try {
      await uulan.filesCancelAll(this.activeViewerId);
    } catch (error) {
      if (this.activeEpoch === epoch) this.showNotice((error as Error).message || '取消传输失败');
    }
  }

  private deferSendCancel(): boolean {
    const batch = this.sendBatch;
    if (!batch || batch.sawSend) return false;
    if (batch.submitted) batch.cancelWhenStarted = true;
    else this.finishSendBatch(batch);
    return true;
  }

  private updateTransfers(session: ActiveSessionState, items: TransferItem[]): void {
    session.transfers = items;
    const batch = this.sendBatch;
    if (batch?.submitted) {
      if (items.some((item: TransferItem) => item.dir === 'send')) {
        batch.sawSend = true;
        if (batch.cancelWhenStarted) {
          batch.cancelWhenStarted = false;
          this.cancelTransfer('send');
        }
      } else if (batch.sawSend) {
        this.finishCompletedSend(batch);
      }
    }
    this.backgroundKeeper?.setTransferActive(items.length > 0);
    if (items.length > 0) {
      const current = items.find((item: TransferItem) => item.dir === 'recv') ?? items[0];
      this.backgroundKeeper?.updateTransferProgress(current.title, current.detail, current.fraction);
    }
    this.publish();
  }

  private async finishCompletedSend(batch: SendBatch): Promise<void> {
    try {
      const raw = await uulan.filesTransferStatus(this.activeViewerId);
      if (this.sendBatch === batch && !parseTransferList(raw).some((item: TransferItem) => item.dir === 'send')) {
        this.finishSendBatch(batch);
      }
    } catch (error) {
      hilog.warn(0x3200, 'UulanFiles', '查询上传状态失败 %{public}s', (error as Error).message);
    }
  }

  async sendLocalUris(uris: string[]): Promise<boolean> {
    if (uris.length === 0 || this.activeEpoch === 0) return false;
    if (this.sendBatch) {
      this.showNotice('已有文件正在发送，请等待当前批次完成');
      return false;
    }
    const cache = AppStorage.get<string>('cacheDir') ?? this.context?.cacheDir ?? '';
    if (!cache) return false;
    const epoch = this.activeEpoch;
    const batch = new SendBatch(cache + '/uulan-send/' + Date.now() + '-' + ++this.nextBatchId);
    this.sendBatch = batch;
    let queued = false;
    try {
      if (!await this.ensureFileConnection() || epoch !== this.activeEpoch || this.sendBatch !== batch) return false;
      batch.copying = true;
      const staged = await taskpool.execute(stageUploads, uris, batch.dir) as string[];
      batch.copying = false;
      if (epoch !== this.activeEpoch || this.sendBatch !== batch) return false;
      batch.submitted = true;
      queued = await uulan.filesSend(this.activeViewerId, JSON.stringify(staged));
      if (epoch !== this.activeEpoch) return false;
      if (!queued) this.fileConnected = false;
      this.showNotice(queued ? '已提交 ' + staged.length + ' 个文件' : '发送文件失败');
      return queued;
    } catch (error) {
      if (epoch === this.activeEpoch) this.showNotice((error as Error).message || '读取或发送文件失败');
      return false;
    } finally {
      batch.copying = false;
      if (!queued) this.finishSendBatch(batch);
    }
  }

  private finishSendBatch(batch: SendBatch): void {
    if (this.sendBatch === batch) this.sendBatch = null;
    if (batch.copying) return;
    try {
      if (fileIo.accessSync(batch.dir)) fileIo.rmdirSync(batch.dir);
    } catch (error) {
      hilog.warn(0x3200, 'UulanFiles', '清理上传暂存失败 %{public}s', (error as Error).message);
    }
  }

  downloadDirPath(): string {
    return AppStorage.get<string>('downloadDir') ?? (this.context ? this.context.filesDir + '/downloads' : '');
  }

  listLocalDownloads(): LocalDownloadItem[] {
    const root = this.downloadDirPath();
    const items: LocalDownloadItem[] = [];
    if (root && fileIo.accessSync(root)) this.collectLocalDownloads(root, '', items);
    return items.sort((a: LocalDownloadItem, b: LocalDownloadItem) => b.modifiedMs - a.modifiedMs);
  }

  private collectLocalDownloads(root: string, dir: string, items: LocalDownloadItem[]): void {
    const folder = dir ? root + '/' + dir : root;
    for (const name of fileIo.listFileSync(folder)) {
      if (name.endsWith('.uulanpart')) continue;
      const relPath = dir ? dir + '/' + name : name;
      const fullPath = root + '/' + relPath;
      const stat = fileIo.lstatSync(fullPath);
      if (stat.isDirectory()) this.collectLocalDownloads(root, relPath, items);
      else if (stat.isFile()) items.push({ name, relPath, fullPath, size: stat.size, modifiedMs: stat.mtime * 1000 });
    }
  }

  async exportLocalDownloads(context: common.UIAbilityContext, items: LocalDownloadItem[]): Promise<string> {
    if (items.length === 0) return '';
    const options = new picker.DocumentSaveOptions();
    const names = new Set<string>();
    options.newFileNames = items.map((item: LocalDownloadItem): string => {
      const dot = item.name.lastIndexOf('.');
      const base = dot > 0 ? item.name.slice(0, dot) : item.name;
      const ext = dot > 0 ? item.name.slice(dot) : '';
      let name = item.name;
      for (let index = 2; names.has(name.toLowerCase()); index++) name = base + ' (' + index + ')' + ext;
      names.add(name.toLowerCase());
      return name;
    });
    let copied = 0;
    try {
      const uris = await new picker.DocumentViewPicker(context).save(options);
      if (uris.length === 0) return '';
      for (let index = 0; index < Math.min(items.length, uris.length); index++) {
        await taskpool.execute(copyDownload, items[index].fullPath, uris[index]);
        copied++;
      }
      return copied === items.length ? '已导出 ' + copied + ' 个文件' : '已导出 ' + copied + ' / ' + items.length + ' 个文件';
    } catch (error) {
      const reason = (error as Error).message || '无法写入目标文件';
      return '已导出 ' + copied + ' / ' + items.length + ' 个文件 · ' + reason;
    }
  }

  deleteLocalDownload(item: LocalDownloadItem): boolean {
    try {
      fileIo.unlinkSync(item.fullPath);
      return true;
    } catch (_error) {
      return false;
    }
  }

  updateSettings(update: (settings: StreamSettings) => void): void {
    const settings = this.config.settings.copy();
    update(settings);
    this.config.settings = this.sanitizeSettings(settings);
    if (this.session && this.target) {
      const active = this.session.settings.copy();
      update(active);
      this.session.settings = this.sanitizeSettings(active);
      this.target.settings = this.session.settings;
      this.backgroundKeeper?.setAudioSessionActive(!this.session.reconnecting &&
        this.session.info.audio && this.session.settings.audio);
    }
    this.saveConfig();
    this.publish();
  }

  updateMobilePrefs(value: MobileControlPrefs): void {
    value.sensitivity = clamp(value.sensitivity, 0.4, 2.5);
    this.mobilePrefs = value;
    const store = this.prefsStore;
    if (store) {
      try {
        store.putSync('touch_mode', value.touchMode);
        store.putSync('sensitivity', value.sensitivity);
        store.putSync('natural_scroll', value.naturalScroll);
        store.putSync('haptic', value.haptic);
        store.putSync('keep_screen_on', value.keepScreenOn);
        store.flush().catch(() => this.showNotice('保存操控偏好失败'));
      } catch (_error) {
        this.showNotice('保存操控偏好失败');
        return;
      }
    }
    this.publish();
  }

  updateEdgePos(pos: number): void {
    this.updateSettings((settings: StreamSettings) => { settings.edgePos = clamp(pos, 0.08, 0.92); });
  }

  toggleShowStats(): void {
    const value = !(this.session?.settings.showStats ?? this.config.settings.showStats);
    this.updateSettings((settings: StreamSettings) => { settings.showStats = value; });
  }

  toggleGameMode(): void {
    if (this.session) this.reconnectWith({ gameMode: !this.session.gameMode });
  }

  toggleSwapCtrlCmd(): void {
    const settings = (this.session?.settings ?? this.config.settings).copy();
    settings.swapCtrlCmd = !settings.swapCtrlCmd;
    if (this.session) this.reconnectWith({ settings });
    else this.updateSettings(value => { value.swapCtrlCmd = settings.swapCtrlCmd; });
  }

  private setPrivacyMode(mode: number): void {
    if (!this.session || this.session.reconnecting || !this.session.privacySupported) return;
    this.privacyMode = mode;
    uulan.setPrivacyMode(mode);
  }

  togglePrivacy(): void {
    this.setPrivacyMode(this.privacyMode === 1 ? 0 : 1);
  }

  toggleDisplaysOff(): void {
    this.setPrivacyMode(this.privacyMode === 2 ? 0 : 2);
  }

  async pasteFromButton(result: PasteButtonOnClickResult): Promise<void> {
    const epoch = this.activeEpoch;
    if (epoch === 0 || !this.session?.info.clipboard) return;
    const text = await this.clipboard.readAfterPasteButton(result, true);
    if (this.activeEpoch !== epoch) return;
    if (text) uulan.sendClipboard(text);
    else if (result !== PasteButtonOnClickResult.SUCCESS) this.showNotice('未获剪贴板读取授权');
  }

  async pickAndSetPrivacyImage(context: common.UIAbilityContext): Promise<void> {
    if (this.selectingImage) return;
    this.selectingImage = true;
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const picked = await picker.select(options);
      if (picked.photoUris.length === 0) return;
      const bytes = await this.readPhoto(context, picked.photoUris[0]);
      const jpeg = await this.packPrivacyImage(bytes);
      this.savePrivacyImage(jpeg);
    } catch (error) {
      this.showNotice((error as Error).message || '读取隐私屏图片失败');
    } finally {
      this.selectingImage = false;
    }
  }

  private async readPhoto(context: common.UIAbilityContext, uri: string): Promise<ArrayBuffer> {
    const predicates = new dataSharePredicates.DataSharePredicates();
    predicates.equalTo(photoAccessHelper.PhotoKeys.URI, uri);
    const fetchOptions: photoAccessHelper.FetchOptions = { fetchColumns: [], predicates };
    const assets = await photoAccessHelper.getPhotoAccessHelper(context).getAssets(fetchOptions);
    try {
      if (assets.getCount() < 1) throw new Error('无法读取所选照片');
      const asset = await assets.getFirstObject();
      return await this.requestPhotoBytes(context, asset);
    } finally {
      assets.close();
    }
  }

  private requestPhotoBytes(context: common.UIAbilityContext, asset: photoAccessHelper.PhotoAsset): Promise<ArrayBuffer> {
    return new Promise<ArrayBuffer>((resolve, reject) => {
      let requestId: string = '';
      let expired = false;
      const timer = setTimeout(() => {
        expired = true;
        if (requestId) photoAccessHelper.MediaAssetManager.cancelRequest(context, requestId).catch(() => {});
        reject(new Error('读取照片超时'));
      }, 20000);
      const options: photoAccessHelper.RequestOptions = { deliveryMode: photoAccessHelper.DeliveryMode.HIGH_QUALITY_MODE };
      const handler = new PhotoDataHandler((data: ArrayBuffer) => {
        clearTimeout(timer);
        if (data && data.byteLength > 0) resolve(data);
        else reject(new Error('无法读取所选照片'));
      });
      photoAccessHelper.MediaAssetManager.requestImageData(context, asset, options, handler).then((id: string) => {
        requestId = id;
        if (expired) photoAccessHelper.MediaAssetManager.cancelRequest(context, id).catch(() => {});
      }).catch((error: Error) => {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  private async packPrivacyImage(bytes: ArrayBuffer): Promise<ArrayBuffer> {
    const source = image.createImageSource(bytes);
    try {
      const info = await source.getImageInfo();
      const longest = Math.max(info.size.width, info.size.height);
      const scale = Math.min(1, 3840 / longest);
      const size: image.Size = {
        width: Math.max(1, Math.round(info.size.width * scale)),
        height: Math.max(1, Math.round(info.size.height * scale))
      };
      const options: image.DecodingOptions = { desiredSize: size };
      const map = await source.createPixelMap(options);
      try {
        const packer = image.createImagePacker();
        try {
          const packing: image.PackingOption = { format: 'image/jpeg', quality: 90 };
          return await packer.packToData(map, packing);
        } finally {
          await packer.release();
        }
      } finally {
        await map.release();
      }
    } finally {
      await source.release();
    }
  }

  private savePrivacyImage(bytes: ArrayBuffer | null): void {
    const error = uulan.setPrivacyImage(bytes);
    if (error !== null) {
      this.showNotice(error);
      return;
    }
    this.imageAvailable = bytes !== null;
    if (this.activeEpoch > 0) uulan.syncPrivacyImage();
    this.showNotice(this.imageAvailable ? '已设置隐私屏图片' : '已恢复黑屏');
  }

  clearPrivacyImage(): void {
    this.savePrivacyImage(null);
  }

  private resetStats(): void {
    this.stopStats();
    this.lastStatsAt = this.lastTrafficAt = Date.now();
    this.lastBytes = this.lastDecoded = this.lastRendered = 0;
    this.silenceProbeCount = 0;
    this.awaitingFrameSince = 0;
    this.awaitingFrameProbed = false;
    this.lastInputProbeAt = 0;
    this.statsTimer = setInterval(() => this.pollStats(), 500);
  }

  private stopStats(): void {
    if (this.statsTimer !== -1) clearInterval(this.statsTimer);
    this.statsTimer = -1;
  }

  private pollStats(): void {
    const session = this.session;
    if (!session || session.reconnecting || !this.foreground) return;
    const runtime = this.nativeState();
    if (!runtime.connected) {
      this.handleClosed(runtime.closedFlags ?? 0, runtime.closedReason || '连接已断开');
      return;
    }
    const now = Date.now();
    const rendered = runtime.renderedFrames ?? runtime.decodedFrames;
    const frameProgressed = runtime.decodedFrames > this.lastDecoded || rendered > this.lastRendered;
    if (frameProgressed) {
      this.lastTrafficAt = now;
      this.silenceProbeCount = 0;
      this.awaitingFrameSince = 0;
      this.awaitingFrameProbed = false;
    } else {
      if (this.awaitingFrameSince > 0 && !this.awaitingFrameProbed &&
        now - this.awaitingFrameSince >= 1200 && now - this.lastInputProbeAt >= 1500) {
        this.awaitingFrameProbed = true;
        this.lastInputProbeAt = now;
        hilog.info(0x3200, 'UulanEngine', '帧刷新探活：输入或尺寸变更后 1.2s 无新帧，请求关键帧');
        uulan.requestKeyframe();
      } else {
        const thresholds: number[] = [3000, 8000, 15000];
        if (this.silenceProbeCount < thresholds.length &&
          now - this.lastTrafficAt >= thresholds[this.silenceProbeCount]) {
          this.silenceProbeCount++;
          hilog.info(0x3200, 'UulanEngine', '静默探活 #%{public}d：请求关键帧', this.silenceProbeCount);
          uulan.requestKeyframe();
        }
      }
    }
    const seconds = Math.max(0.1, (now - this.lastStatsAt) / 1000);
    const stats = new StatsSnapshot();
    stats.width = session.streamWidth;
    stats.height = session.streamHeight;
    stats.codecLabel = session.info.codecLabel;
    stats.fps = Math.round(Math.max(0, runtime.decodedFrames - this.lastDecoded) / seconds);
    stats.renderedFps = Math.round(Math.max(0, rendered - this.lastRendered) / seconds);
    stats.rttMs = Math.round(runtime.rttUs / 1000);
    stats.decodeMs = runtime.decodeMs ?? 0;
    stats.mbps = Math.max(0, runtime.bytes - this.lastBytes) * 8 / (seconds * 1000000);
    this.lastBytes = runtime.bytes;
    this.lastDecoded = runtime.decodedFrames;
    this.lastRendered = rendered;
    this.lastStatsAt = now;
    session.stats = stats;
    this.publish();
  }
}
