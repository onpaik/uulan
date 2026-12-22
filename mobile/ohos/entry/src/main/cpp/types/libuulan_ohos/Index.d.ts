export const init: (dataDir: string, downloadDir: string) => void;
export const discover: (port: number, savedJson: string, timeoutMs: number) => Promise<string>;
export const configLoad: () => string;
export const configSave: (json: string) => boolean;
export const buildParams: (
  settingsJson: string,
  password: string,
  displayId: number,
  nativeW: number,
  nativeH: number,
  hevcAvailable: boolean
) => string;
export const connect: (paramsJson: string) => Promise<string>;
export const disconnect: () => void;
export const getSessionState: () => string;
export const sendMouseMove: (x: number, y: number) => void;
export const sendMouseButton: (button: number, down: boolean, x: number, y: number, here: boolean) => void;
export const sendScroll: (dx: number, dy: number, precise: boolean) => void;
export const sendKey: (scancode: number, down: boolean) => void;
export const sendClipboard: (text: string) => void;
export const releaseAll: () => void;
export const setVisible: (visible: boolean) => void;
export const setViewport: (w: number, h: number) => void;
export const requestKeyframe: () => void;
export const setEventCallback: (cb: ((eventJson: string) => void) | null) => void;
export const setPlacement: (left: number, top: number, width: number, height: number) => void;
export const setCursorState: (normX: number, normY: number, visible: boolean) => void;
export const queryCodecs: () => string;
export const combos: (hostOs: number) => string;
export const streamOptions: () => string;
export const updateCheck: (releasesJson: string, channel: string, current: string) => string;
export const sendMouseRelative: (dx: number, dy: number) => void;
export const cancelConnecting: () => void;
export const setPrivacyMode: (mode: number) => void;
export const setPrivacyImage: (bytes: ArrayBuffer | Uint8Array | null) => string | null;
export const hasPrivacyImage: () => boolean;
export const syncPrivacyImage: () => void;
export const isPaste: (scancode: number) => boolean;
export const viewerFileConnect: (
  viewerId: number, host: string, port: number, token: number, sessionEpoch: number
) => Promise<string | null>;
export const viewerFileClose: (viewerId: number) => Promise<void>;
export const filePull: () => void;
export const filesListDir: (viewerId: number, path: string, hidden: boolean) => Promise<string>;
export const filesDownload: (viewerId: number, pathsJson: string) => Promise<boolean>;
export const filesSend: (viewerId: number, pathsJson: string) => Promise<boolean>;
export const filesListClip: (viewerId: number, clipId: number) => Promise<string>;
export const filesCancelSend: (viewerId: number) => Promise<boolean>;
export const filesCancelRecv: (viewerId: number) => Promise<boolean>;
export const filesCancelAll: (viewerId: number) => Promise<boolean>;
export const filesTransferStatus: (viewerId: number) => Promise<string>;
