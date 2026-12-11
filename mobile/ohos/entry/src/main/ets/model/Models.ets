export interface FrameSize {
  width: number;
  height: number;
}

export class ResolutionOption {
  static readonly Native = new ResolutionOption('Native', '原生分辨率', 0, 0);
  static readonly R2160 = new ResolutionOption('R2160', '4K · 3840×2160', 3840, 2160);
  static readonly R1944 = new ResolutionOption('R1944', '1944p · 3456×1944', 3456, 1944);
  static readonly R1800 = new ResolutionOption('R1800', '1800p · 3200×1800', 3200, 1800);
  static readonly R1440 = new ResolutionOption('R1440', '2K · 2560×1440', 2560, 1440);
  static readonly R1080 = new ResolutionOption('R1080', '1080p · 1920×1080', 1920, 1080);
  static readonly R720 = new ResolutionOption('R720', '720p · 1280×720', 1280, 720);
  static readonly ALL: ResolutionOption[] = [
    ResolutionOption.Native, ResolutionOption.R2160, ResolutionOption.R1944, ResolutionOption.R1800,
    ResolutionOption.R1440, ResolutionOption.R1080, ResolutionOption.R720
  ];

  readonly id: string;
  readonly label: string;
  readonly reqWidth: number;
  readonly reqHeight: number;

  constructor(id: string, label: string, reqWidth: number, reqHeight: number) {
    this.id = id;
    this.label = label;
    this.reqWidth = reqWidth;
    this.reqHeight = reqHeight;
  }

  static fromId(id: string | undefined): ResolutionOption {
    return ResolutionOption.ALL.find((option: ResolutionOption) => option.id === id) ?? ResolutionOption.R1440;
  }

  estimate(nativeW: number, nativeH: number): FrameSize {
    const width = nativeW > 0 ? nativeW : 2560;
    const height = nativeH > 0 ? nativeH : 1440;
    const scale = this.reqWidth > 0 ? Math.min(1, this.reqWidth / width, this.reqHeight / height) : 1;
    return { width: Math.round(width * scale), height: Math.round(height * scale) };
  }
}

export enum QualityId {
  Smooth = 'Smooth',
  High = 'High',
  Ultra = 'Ultra',
  Original = 'Original',
  Custom = 'Custom'
}

export enum CodecPrefId {
  Auto = 'Auto',
  H264 = 'H264',
  Hevc = 'Hevc'
}

export enum AppearanceId {
  System = 'System',
  Light = 'Light',
  Dark = 'Dark'
}

export type TouchMode = 'trackpad' | 'direct';
export const FPS_CHOICES: number[] = [30, 60, 90, 120, 144];
export const QUALITY_CHOICES: QualityId[] = [
  QualityId.Smooth, QualityId.High, QualityId.Ultra, QualityId.Original, QualityId.Custom
];

export class ConnectionPreset {
  static readonly ALL: ConnectionPreset[] = [
    new ConnectionPreset('balanced_2k', '2K 超清 120fps', '兼顾清晰度与低延迟', ResolutionOption.R1440,
      120, QualityId.Ultra, CodecPrefId.Auto, false),
    new ConnectionPreset('hevc_hq', '2K 原画 HEVC', '使用 HEVC 硬件解码', ResolutionOption.R1440,
      60, QualityId.Original, CodecPrefId.Hevc, false),
    new ConnectionPreset('smooth_1080', '省流流畅 1080p', '适合弱网 Wi-Fi', ResolutionOption.R1080,
      60, QualityId.High, CodecPrefId.H264, false),
    new ConnectionPreset('gaming_144', '原生高帧率', '最高 144 fps 与原画码率', ResolutionOption.Native,
      144, QualityId.Original, CodecPrefId.Auto, false),
    new ConnectionPreset('crisp_444', '4:4:4 清晰文字', '2K · 90 fps · HEVC 4:4:4', ResolutionOption.R1440,
      90, QualityId.Original, CodecPrefId.Auto, true)
  ];

  readonly id: string;
  readonly name: string;
  readonly summary: string;
  readonly resolution: ResolutionOption;
  readonly fps: number;
  readonly quality: QualityId;
  readonly codec: CodecPrefId;
  readonly chroma444: boolean;

  constructor(id: string, name: string, summary: string, resolution: ResolutionOption,
    fps: number, quality: QualityId, codec: CodecPrefId, chroma444: boolean) {
    this.id = id;
    this.name = name;
    this.summary = summary;
    this.resolution = resolution;
    this.fps = fps;
    this.quality = quality;
    this.codec = codec;
    this.chroma444 = chroma444;
  }

  static matching(settings: StreamSettings, hevc444Available: boolean): ConnectionPreset | undefined {
    return ConnectionPreset.ALL.find((preset: ConnectionPreset) => preset.resolution.id === settings.resolution.id &&
      preset.fps === settings.fps && preset.quality === settings.quality && preset.codec === settings.codec &&
      (preset.chroma444 && hevc444Available) === settings.chroma444);
  }
}

export interface StreamSettingsJson {
  resolution?: string;
  fps?: number;
  quality?: QualityId;
  custom_mbps?: number;
  codec?: CodecPrefId;
  chroma_444?: boolean;
  audio?: boolean;
  clipboard?: boolean;
  cursor_in_video?: boolean;
  swap_ctrl_cmd?: boolean;
  fullscreen?: boolean;
  vsync?: boolean;
  show_stats?: boolean;
  show_toolbar?: boolean;
  edge_pos?: number;
  window_places?: Object[];
  local_shortcuts?: Object[];
}

export class StreamSettings {
  resolution: ResolutionOption = ResolutionOption.R1440;
  fps: number = 120;
  quality: QualityId = QualityId.Ultra;
  customMbps: number = 80;
  codec: CodecPrefId = CodecPrefId.Auto;
  chroma444: boolean = false;
  audio: boolean = true;
  clipboard: boolean = true;
  cursorInVideo: boolean = false;
  swapCtrlCmd: boolean = true;
  fullscreen: boolean = false;
  vsync: boolean = false;
  showStats: boolean = true;
  showToolbar: boolean = true;
  edgePos: number = 0.5;
  private windowPlaces?: Object[];
  private localShortcuts?: Object[];

  toJson(): StreamSettingsJson {
    return {
      resolution: this.resolution.id, fps: this.fps, quality: this.quality,
      custom_mbps: Math.round(clamp(this.customMbps, 2, 400)), codec: this.codec, chroma_444: this.chroma444,
      audio: this.audio, clipboard: this.clipboard, cursor_in_video: this.cursorInVideo,
      swap_ctrl_cmd: this.swapCtrlCmd, fullscreen: this.fullscreen, vsync: this.vsync,
      show_stats: this.showStats, show_toolbar: this.showToolbar, edge_pos: this.edgePos,
      window_places: this.windowPlaces, local_shortcuts: this.localShortcuts
    };
  }

  static fromJson(json?: StreamSettingsJson): StreamSettings {
    const result = new StreamSettings();
    if (!json) return result;
    result.resolution = ResolutionOption.fromId(json.resolution);
    if (json.fps !== undefined && FPS_CHOICES.includes(json.fps)) result.fps = json.fps;
    if (json.quality !== undefined && QUALITY_CHOICES.includes(json.quality)) result.quality = json.quality;
    result.customMbps = Math.round(clamp(json.custom_mbps ?? result.customMbps, 2, 400));
    if (json.codec === CodecPrefId.H264 || json.codec === CodecPrefId.Hevc) result.codec = json.codec;
    result.chroma444 = json.chroma_444 ?? result.chroma444;
    result.audio = json.audio ?? result.audio;
    result.clipboard = json.clipboard ?? result.clipboard;
    result.cursorInVideo = json.cursor_in_video ?? result.cursorInVideo;
    result.swapCtrlCmd = json.swap_ctrl_cmd ?? result.swapCtrlCmd;
    result.fullscreen = json.fullscreen ?? result.fullscreen;
    result.vsync = json.vsync ?? result.vsync;
    result.showStats = json.show_stats ?? result.showStats;
    result.showToolbar = json.show_toolbar ?? result.showToolbar;
    result.edgePos = clamp(json.edge_pos ?? result.edgePos, 0.08, 0.92);
    result.windowPlaces = json.window_places;
    result.localShortcuts = json.local_shortcuts;
    return result;
  }

  copy(): StreamSettings {
    return StreamSettings.fromJson(this.toJson());
  }
}

export function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

export const DEFAULT_PORT: number = 47800;

export interface SavedHostItem {
  addr: string;
  port: number;
  name: string;
  password: string;
  display_id: number;
  last_used: number;
  os?: number;
}

export interface UiConfig {
  close_to_tray?: boolean;
  hide_during_session?: boolean;
  appearance?: AppearanceId;
  skipped_update?: string;
}

interface AppConfigJson {
  settings?: StreamSettingsJson;
  hosts?: SavedHostItem[];
  host?: Object;
  ui?: UiConfig;
}

export class AppConfig {
  settings: StreamSettings = new StreamSettings();
  hosts: SavedHostItem[] = [];
  private host?: Object;
  ui: UiConfig = { close_to_tray: true, hide_during_session: true, appearance: AppearanceId.System };

  static fromJsonString(raw: string): AppConfig {
    const result = new AppConfig();
    try {
      const data = JSON.parse(raw) as AppConfigJson | null;
      if (!data) return result;
      result.settings = StreamSettings.fromJson(data.settings);
      result.hosts = Array.isArray(data.hosts) ? data.hosts.filter((host: SavedHostItem) => !!host?.addr) : [];
      result.host = data.host;
      if (data.ui) result.ui = data.ui;
    } catch (_error) {
      return result;
    }
    return result;
  }

  toJsonString(): string {
    const data: AppConfigJson = { settings: this.settings.toJson(), hosts: this.hosts, host: this.host, ui: this.ui };
    return JSON.stringify(data);
  }
}

export interface MobileControlPrefs {
  touchMode: TouchMode;
  sensitivity: number;
  naturalScroll: boolean;
  haptic: boolean;
  keepScreenOn: boolean;
}

export function defaultMobilePrefs(): MobileControlPrefs {
  return { touchMode: 'trackpad', sensitivity: 1, naturalScroll: true, haptic: true, keepScreenOn: true };
}

export interface DisplayInfo {
  id: number;
  width: number;
  height: number;
  main: boolean;
  name: string;
}

export interface DiscoveredHost {
  addr: string;
  port: number;
  name: string;
  os: number;
  version?: number;
  via?: string;
  mac_via?: string;
  displays?: DisplayInfo[];
}

interface SessionInfoJson {
  token?: number;
  udp_port?: number;
  width?: number;
  height?: number;
  fps?: number;
  kbps?: number;
  hevc?: boolean;
  chroma_444?: boolean;
  audio?: boolean;
  clipboard?: boolean;
  file_clip?: boolean;
  file_clip_bidir?: boolean;
  file_browse?: boolean;
  cursor_in_video?: boolean;
  telemetry?: boolean;
  display_id?: number;
  displays?: DisplayInfo[];
  host_name?: string;
  host_os?: number;
  peer_ip?: string;
}

export class SessionInfo {
  token: number;
  udpPort: number;
  width: number;
  height: number;
  fps: number;
  kbps: number;
  hevc: boolean;
  chroma444: boolean;
  audio: boolean;
  clipboard: boolean;
  fileClip: boolean;
  fileClipBidir: boolean;
  fileBrowse: boolean;
  cursorInVideo: boolean;
  telemetry: boolean;
  displayId: number;
  displays: DisplayInfo[];
  host_name: string;
  host_os: number;
  peerIp: string;

  constructor(data: SessionInfoJson) {
    this.token = data.token ?? 0;
    this.udpPort = data.udp_port ?? 0;
    this.width = data.width ?? 0;
    this.height = data.height ?? 0;
    this.fps = data.fps ?? 60;
    this.kbps = data.kbps ?? 0;
    this.hevc = data.hevc ?? false;
    this.chroma444 = data.chroma_444 ?? false;
    this.audio = data.audio ?? false;
    this.clipboard = data.clipboard ?? false;
    this.fileClip = data.file_clip ?? false;
    this.fileClipBidir = data.file_clip_bidir ?? false;
    this.fileBrowse = data.file_browse ?? false;
    this.cursorInVideo = data.cursor_in_video ?? false;
    this.telemetry = data.telemetry ?? false;
    this.displayId = data.display_id ?? 0;
    this.displays = Array.isArray(data.displays) ? data.displays : [];
    this.host_name = data.host_name ?? '';
    this.host_os = data.host_os ?? 0;
    this.peerIp = data.peer_ip ?? '';
  }

  get hostName(): string { return this.host_name; }
  get hostOs(): number { return this.host_os; }
  get cursor_in_video(): boolean { return this.cursorInVideo; }
  get chroma_444(): boolean { return this.chroma444; }
  get codecLabel(): string { return (this.hevc ? 'HEVC' : 'H.264') + (this.chroma444 ? ' 4:4:4' : ''); }

  static fromJson(raw: string): SessionInfo {
    return new SessionInfo(JSON.parse(raw) as SessionInfoJson);
  }
}

export interface RemoteComboItem {
  index: number;
  label: string;
  keys: string;
  scancodes: number[];
}

export interface NativeEvent {
  epoch: number;
  kind: number;
  a: number;
  b: number;
  c: number;
  d: number;
  e: number;
  text: string;
}

export const EV_CURSOR_SHAPE: number = 1;
export const EV_CURSOR_SET: number = 2;
export const EV_CLIPBOARD: number = 3;
export const EV_PRIVACY: number = 4;
export const EV_STREAM_SIZE: number = 5;
export const EV_CLOSED: number = 6;
export const EV_CLIPBOARD_FILES: number = 7;
export const EV_NOTICE: number = 8;
export const EV_TRANSFER: number = 9;
export const EV_CHROMA: number = 10;

export interface SessionRuntimeState {
  connected: boolean;
  streamW: number;
  streamH: number;
  frames: number;
  bytes: number;
  rttUs: number;
  decodedFrames: number;
  renderedFrames?: number;
  decodeMs?: number;
  epoch?: number;
  closedFlags?: number;
  closedReason: string;
  notice: string;
}

export interface DeviceCodecSummary {
  h264Decoder: string | null;
  h264LowLatency: boolean;
  h264MaxRealTime: string;
  hevcDecoder: string | null;
  hevcLowLatency: boolean;
  hevcMaxRealTime: string;
  hevcAvailable: boolean;
  hevc444Available: boolean;
}

export class StatsSnapshot {
  width: number = 0;
  height: number = 0;
  codecLabel: string = '';
  fps: number = 0;
  renderedFps: number = 0;
  rttMs: number = 0;
  mbps: number = 0;
  decodeMs: number = 0;

  formatLine(): string {
    const size = this.width > 0 && this.height > 0 ? this.width + '×' + this.height + ' · ' : '';
    const codec = this.codecLabel ? this.codecLabel + ' · ' : '';
    return size + codec + this.renderedFps + ' fps · RTT ' + this.rttMs + ' ms · ' + this.mbps.toFixed(1) + ' Mbps';
  }
}

export class ActiveSessionState {
  info: SessionInfo;
  settings: StreamSettings;
  readonly combos: RemoteComboItem[];
  reconnecting: boolean = false;
  privacyOn: boolean = false;
  displaysOff: boolean = false;
  privacySupported: boolean = true;
  gameMode: boolean = false;
  stats: StatsSnapshot = new StatsSnapshot();
  notice: string = '';
  streamWidth: number;
  streamHeight: number;
  transfers: TransferItem[] = [];
  remoteFilesPath: string = '';

  constructor(info: SessionInfo, settings: StreamSettings, combos: RemoteComboItem[]) {
    this.info = info;
    this.settings = settings;
    this.combos = combos;
    this.streamWidth = info.width;
    this.streamHeight = info.height;
  }

  copy(): ActiveSessionState {
    const result = new ActiveSessionState(this.info, this.settings, this.combos);
    result.reconnecting = this.reconnecting;
    result.privacyOn = this.privacyOn;
    result.displaysOff = this.displaysOff;
    result.privacySupported = this.privacySupported;
    result.gameMode = this.gameMode;
    result.stats = this.stats;
    result.notice = this.notice;
    result.streamWidth = this.streamWidth;
    result.streamHeight = this.streamHeight;
    result.transfers = this.transfers;
    result.remoteFilesPath = this.remoteFilesPath;
    return result;
  }
}

interface RemoteFileJson {
  name: string;
  path: string;
  kind: string;
  size: number;
  modified_ms: number;
}

interface RemoteDirJson {
  dir?: string;
  parent?: string | null;
  entries?: RemoteFileJson[];
  error?: string;
}

export class RemoteFileEntry {
  readonly name: string;
  readonly path: string;
  readonly kind: string;
  readonly size: number;
  readonly modifiedMs: number;

  constructor(data: RemoteFileJson) {
    this.name = data.name;
    this.path = data.path;
    this.kind = data.kind;
    this.size = data.size ?? 0;
    this.modifiedMs = data.modified_ms ?? 0;
  }

  get isNavigable(): boolean {
    return this.kind === 'folder' || this.kind === 'drive' || this.kind === 'place';
  }

  get isDownloadable(): boolean {
    return this.kind === 'file' || this.kind === 'folder';
  }
}

export interface RemoteDirListing {
  dir: string;
  parent: string | null;
  entries: RemoteFileEntry[];
  error: string | null;
}

export function parseRemoteDirListing(raw: string): RemoteDirListing {
  try {
    const data = JSON.parse(raw) as RemoteDirJson;
    return {
      dir: data.dir ?? '', parent: data.parent ?? null, error: data.error ?? null,
      entries: (data.entries ?? []).map((entry: RemoteFileJson) => new RemoteFileEntry(entry))
    };
  } catch (_error) {
    return { dir: '', parent: null, entries: [], error: '解析目录响应失败' };
  }
}

export type TransferDirection = 'send' | 'recv';

export interface TransferItem {
  dir: TransferDirection;
  title: string;
  detail: string;
  fraction: number | null;
  cancelling: boolean;
}

export function parseTransferList(raw: string): TransferItem[] {
  try {
    const data = JSON.parse(raw) as TransferItem[];
    return Array.isArray(data) ? data.filter((item: TransferItem) => item.dir === 'send' || item.dir === 'recv') : [];
  } catch (_error) {
    return [];
  }
}

export interface LocalDownloadItem {
  name: string;
  relPath: string;
  fullPath: string;
  size: number;
  modifiedMs: number;
}

export interface Endpoint {
  host: string;
  port: number;
}

export class AddressParser {
  static parseHostPort(input: string, defaultPort: number = DEFAULT_PORT): Endpoint {
    const raw = input.trim();
    const separator = raw.indexOf(':');
    if (raw.includes('[') || raw.includes(']') || separator !== raw.lastIndexOf(':')) {
      throw new Error('当前版本仅支持 IPv4 地址或域名');
    }
    const host = (separator < 0 ? raw : raw.slice(0, separator)).trim();
    const portText = separator < 0 ? defaultPort.toString() : raw.slice(separator + 1).trim();
    const port = Number(portText);
    if (!/^\d+$/.test(portText) || !Number.isInteger(port) || port < 1 || port > 65535) {
      throw new Error('端口必须为 1–65535');
    }
    const labels = host.endsWith('.') ? host.slice(0, -1).split('.') : host.split('.');
    if (host.length > 253 || !labels.every((label: string) => /^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/.test(label))) {
      throw new Error('请输入有效的 IPv4 地址或域名');
    }
    if (/^[\d.]+$/.test(host) && host.includes('.') &&
      (labels.length !== 4 || labels.some((part: string) => Number(part) > 255))) {
      throw new Error('请输入有效的 IPv4 地址');
    }
    return { host, port };
  }
}
