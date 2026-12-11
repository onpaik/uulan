import { bundleManager, common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import uulan from 'libuulan_ohos.so';

const RELEASES_URL: string = 'https://api.github.com/repos/onpaik/uulan/releases?per_page=40';
const INTERVAL_MS: number = 12 * 3600 * 1000;
const RETRY_MS: number = 30 * 60 * 1000;

interface ReleaseInfo {
  version: string;
  nightly: boolean;
  url: string;
  date: string;
  notes: string[];
}

interface UpdateResult {
  update?: ReleaseInfo | null;
  error?: string;
}

interface GitHubHeaders {
  Accept: string;
  'User-Agent': string;
}

export interface AppVersion {
  versionName: string;
  versionCode: number;
}

export class AppUpdateInfo {
  readonly version: string;
  readonly nightly: boolean;
  readonly url: string;
  readonly date: string;
  readonly notes: string[];

  constructor(release: ReleaseInfo) {
    this.version = release.version;
    this.nightly = release.nightly;
    this.url = release.url;
    this.date = release.date;
    this.notes = release.notes;
  }

  get label(): string {
    return this.nightly ? '测试版 ' + this.version : 'v' + this.version;
  }
}

export class UpdateUiState {
  readonly checking: boolean;
  readonly found: AppUpdateInfo | null;
  readonly error: string;
  readonly checkedAt: number;
  readonly skipped: string;
  readonly dismissed: string;

  constructor(checking: boolean = false, found: AppUpdateInfo | null = null, error: string = '',
    checkedAt: number = 0, skipped: string = '', dismissed: string = '') {
    this.checking = checking;
    this.found = found;
    this.error = error;
    this.checkedAt = checkedAt;
    this.skipped = skipped;
    this.dismissed = dismissed;
  }

  get offer(): AppUpdateInfo | null {
    return this.found && this.found.version !== this.skipped ? this.found : null;
  }

  get banner(): AppUpdateInfo | null {
    const offer = this.offer;
    return offer && offer.version !== this.dismissed ? offer : null;
  }
}

export class UpdateChecker {
  readonly version: AppVersion;
  private store?: preferences.Preferences;
  private state: UpdateUiState = new UpdateUiState();
  private lastFailure: number = 0;
  private readonly onUpdate: (state: UpdateUiState) => void;

  constructor(context: common.UIAbilityContext, onUpdate: (state: UpdateUiState) => void) {
    this.onUpdate = onUpdate;
    this.version = UpdateChecker.readVersion();
    try {
      this.store = preferences.getPreferencesSync(context, { name: 'uulan_update' });
      this.state = this.loadState(this.store);
    } catch (error) {
      this.logFailure(error as Error);
    }
  }

  get snapshot(): UpdateUiState { return this.state; }

  private get checkedVersion(): string { return this.version.versionName + ':' + this.version.versionCode; }

  private static readVersion(): AppVersion {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return { versionName: info.versionName, versionCode: info.versionCode };
    } catch (error) {
      hilog.warn(0x3200, 'UulanUpdate', '读取应用版本失败 %{public}s', (error as Error).message);
      return { versionName: '', versionCode: 0 };
    }
  }

  private loadState(store: preferences.Preferences): UpdateUiState {
    const skipped = store.getSync('skipped', '') as string;
    if (store.getSync('checked_version', '') !== this.checkedVersion) return new UpdateUiState(false, null, '', 0, skipped);
    const raw = store.getSync('found', '') as string;
    const found = raw ? new AppUpdateInfo(JSON.parse(raw) as ReleaseInfo) : null;
    return new UpdateUiState(false, found, '', store.getSync('checked_at', 0) as number, skipped);
  }

  private setState(next: UpdateUiState): void {
    this.state = next;
    this.onUpdate(next);
  }

  async check(force: boolean = false): Promise<void> {
    const current = this.state;
    if (current.checking) return;
    const now = Date.now();
    if (!force) {
      if (current.checkedAt > 0 && now >= current.checkedAt && now - current.checkedAt < INTERVAL_MS) return;
      if (this.lastFailure > 0 && now >= this.lastFailure && now - this.lastFailure < RETRY_MS) return;
    }
    this.setState(new UpdateUiState(true, current.found, '', current.checkedAt, current.skipped, current.dismissed));
    try {
      if (!this.version.versionName) throw new Error('无法读取当前应用版本');
      const release = await this.fetchUpdate();
      const checkedAt = Date.now();
      this.lastFailure = 0;
      this.saveResult(release, checkedAt);
      this.setState(new UpdateUiState(false, release ? new AppUpdateInfo(release) : null, '', checkedAt,
        this.state.skipped, this.state.dismissed));
    } catch (error) {
      this.lastFailure = Date.now();
      this.setState(new UpdateUiState(false, current.found, (error as Error).message || '检查更新失败',
        current.checkedAt, this.state.skipped, this.state.dismissed));
    }
  }

  private async fetchUpdate(): Promise<ReleaseInfo | null> {
    const request = http.createHttp();
    const header: GitHubHeaders = { Accept: 'application/vnd.github+json', 'User-Agent': 'uulan-update-check' };
    try {
      const response = await request.request(RELEASES_URL, {
        method: http.RequestMethod.GET, header, expectDataType: http.HttpDataType.STRING,
        usingCache: false, connectTimeout: 10000, readTimeout: 20000
      });
      const body = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
      const result = JSON.parse(uulan.updateCheck(body || 'HTTP ' + response.responseCode,
        'ohos', this.version.versionName)) as UpdateResult;
      if (result.error) throw new Error(result.error);
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error('GitHub 返回 HTTP ' + response.responseCode);
      }
      return result.update ?? null;
    } finally {
      request.destroy();
    }
  }

  private saveResult(found: ReleaseInfo | null, checkedAt: number): void {
    const store = this.store;
    if (!store) return;
    try {
      store.putSync('checked_version', this.checkedVersion);
      store.putSync('checked_at', checkedAt);
      store.putSync('found', found ? JSON.stringify(found) : '');
      store.flush().catch((error: Error) => this.logFailure(error));
    } catch (error) {
      this.logFailure(error as Error);
    }
  }

  skip(): void {
    const current = this.state;
    const offer = current.offer;
    if (!offer) return;
    const store = this.store;
    if (store) {
      try {
        store.putSync('skipped', offer.version);
        store.flush().catch((error: Error) => this.logFailure(error));
      } catch (error) {
        this.logFailure(error as Error);
      }
    }
    this.setState(new UpdateUiState(current.checking, current.found, current.error,
      current.checkedAt, offer.version, current.dismissed));
  }

  dismiss(): void {
    const current = this.state;
    const banner = current.banner;
    if (banner) this.setState(new UpdateUiState(current.checking, current.found, current.error, current.checkedAt,
      current.skipped, banner.version));
  }

  private logFailure(error: Error): void {
    hilog.warn(0x3200, 'UulanUpdate', '保存或读取更新缓存失败 %{public}s', error.message);
  }

  static async openReleasePage(context: common.UIAbilityContext, url: string): Promise<void> {
    await context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: url });
  }
}
