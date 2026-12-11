import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import uulan from 'libuulan_ohos.so';
import { SessionEngine } from '../model/SessionEngine';
import { AppearanceId } from '../model/Models';
import { applyAppearance } from '../model/Theme';

const DOMAIN = 0x3200;
const TAG = 'UulanAbility';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.onConfigurationUpdate(this.context.config);
    try {
      const filesDir = this.context.filesDir;
      const cacheDir = this.context.cacheDir;
      const downloadDir = filesDir + '/downloads';
      const stagingDir = cacheDir + '/uulan-send';
      if (!fileIo.accessSync(downloadDir)) fileIo.mkdirSync(downloadDir, true);
      uulan.init(filesDir, downloadDir);
      AppStorage.setOrCreate('abilityContext', this.context);
      AppStorage.setOrCreate('downloadDir', downloadDir);
      AppStorage.setOrCreate('cacheDir', cacheDir);
      if (fileIo.accessSync(stagingDir)) fileIo.rmdirSync(stagingDir);
      hilog.info(DOMAIN, TAG, 'uulan initialized, filesDir=%{public}s', filesDir);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'uulan init failed: %{public}s', JSON.stringify(err));
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    if (newConfig.colorMode !== undefined && newConfig.colorMode !== ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET) {
      AppStorage.setOrCreate('systemColorMode', newConfig.colorMode as number);
    }
  }

  onDestroy(): void {
    SessionEngine.get(this.context).shutdown();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      const win = windowStage.getMainWindowSync();
      AppStorage.setOrCreate<window.Window>('mainWindow', win);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'getMainWindowSync failed: %{public}s', JSON.stringify(err));
      windowStage.getMainWindow((cbErr, win) => {
        if ((!cbErr || cbErr.code === 0) && win) {
          AppStorage.setOrCreate<window.Window>('mainWindow', win);
        }
      });
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      const appearance = SessionEngine.get(this.context).getConfig().ui.appearance ?? AppearanceId.System;
      try {
        applyAppearance(this.context, appearance);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, '应用外观失败 %{public}s', (error as Error).message);
      }
    });
  }

  onForeground(): void {
    SessionEngine.get(this.context).onAppForeground(true);
  }

  onBackground(): void {
    SessionEngine.get(this.context).onAppForeground(false);
  }
}
