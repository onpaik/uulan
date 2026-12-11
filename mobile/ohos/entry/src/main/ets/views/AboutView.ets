import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { DEFAULT_PORT, DeviceCodecSummary } from '../model/Models';
import { accentForeground, LIGHT_THEME, ThemePalette } from '../model/Theme';
import { AppVersion, UpdateChecker, UpdateUiState } from '../model/UpdateChecker';

@Component
struct AboutInfoRow {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop caption: string = '';
  @Prop value: string = '';

  build() {
    Column({ space: 3 }) {
      Text(this.caption).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme.textPrimary)
      Text(this.value).fontSize(13).fontColor(this.theme.textSecondary)
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct AboutView {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop version: AppVersion = { versionName: '', versionCode: 0 };
  @Prop update: UpdateUiState = new UpdateUiState();
  @Prop downloadDir: string = '';
  @Prop codecs: DeviceCodecSummary = {
    h264Decoder: null, h264LowLatency: false, h264MaxRealTime: '', hevcDecoder: null,
    hevcLowLatency: false, hevcMaxRealTime: '', hevcAvailable: false, hevc444Available: false
  };
  abilityContext?: common.UIAbilityContext;
  onCheckUpdate: () => void = () => {};
  @State private openError: string = '';

  private async openRelease(url: string): Promise<void> {
    if (!this.abilityContext) return;
    this.openError = '';
    try {
      await UpdateChecker.openReleasePage(this.abilityContext, url);
    } catch (error) {
      this.openError = '无法打开下载页 · ' + ((error as Error).message || '未找到浏览器');
    }
  }

  private updateStatus(): string {
    if (this.update.checking) return '正在检查更新…';
    if (this.update.error) return this.update.error;
    if (this.update.offer) return '发现新版本 ' + this.update.offer.label;
    if (this.update.found) return '已跳过 ' + this.update.found.label;
    return this.update.checkedAt > 0 ? '当前已是最新版本' : '尚未检查更新';
  }

  private codecDetails(name: string | null, lowLatency: boolean, maxRealTime: string): string {
    if (!name) return '未检测到硬解码器';
    return name + '\n低延迟模式：' + (lowLatency ? '支持' : '未报告支持') +
      '\n实时解码上限：' + (maxRealTime || '未确认');
  }

  @Builder
  private sectionTitle(label: string) {
    Text(label).width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.theme.textPrimary)
  }

  @Builder
  private appInfo() {
    Column({ space: 10 }) {
      this.sectionTitle('应用信息')
      AboutInfoRow({ theme: this.theme, caption: 'uulan 远程桌面', value: this.version.versionName ?
        'v' + this.version.versionName + ' (' + this.version.versionCode + ') · 协议 v2' : '无法读取应用版本' })
      AboutInfoRow({ theme: this.theme, caption: '定位与特性',
        value: '连接 Mac 和 Windows。支持硬件解码、触控板和外接键鼠、多显示器、剪贴板及文件互传。' })
      AboutInfoRow({ theme: this.theme, caption: '文件保存位置', value: this.downloadDir || '下载目录尚未初始化' })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private offerDetails() {
    if (this.update.offer?.date) {
      Text('发布于 ' + this.update.offer.date).width('100%').fontSize(12).fontColor(this.theme.textSecondary)
    }
    ForEach(this.update.offer?.notes ?? [], (item: string, index: number) => {
      Text('• ' + item).width('100%').fontSize(13).fontColor(this.theme.textPrimary)
    }, (item: string, index: number) => index + ':' + item)
    Button('前往下载').height(35).fontSize(13).fontWeight(FontWeight.Medium).borderRadius(8)
      .fontColor(accentForeground()).backgroundColor(this.theme.accent)
      .onClick(() => {
        const offer = this.update.offer;
        if (offer) this.openRelease(offer.url);
      })
  }

  @Builder
  private updateInfo() {
    Column({ space: 8 }) {
      this.sectionTitle('更新')
      Text(this.updateStatus()).width('100%').fontSize(13).fontColor(this.update.error ?
        this.theme.dangerText : this.theme.textPrimary).backgroundColor(this.update.error ? this.theme.dangerBg : this.theme.card)
        .padding(this.update.error ? 8 : 0).borderRadius(8)
      if (this.update.checkedAt > 0) {
        Text('上次成功检查 · ' + new Date(this.update.checkedAt).toLocaleString())
          .width('100%').fontSize(12).fontColor(this.theme.textSecondary)
      }
      Button(this.update.checking ? '检查中…' : '检查更新')
        .height(35).fontSize(13).fontWeight(FontWeight.Medium).borderRadius(8)
        .fontColor(this.theme.accentText).backgroundColor(this.theme.accentSoft)
        .enabled(!this.update.checking)
        .onClick(() => {
          this.openError = '';
          this.onCheckUpdate();
        })
      if (this.update.offer) this.offerDetails()
      if (this.openError) {
        Text(this.openError).width('100%').fontSize(12).fontColor(this.theme.dangerText)
          .backgroundColor(this.theme.dangerBg).borderRadius(8).padding(8)
      }
    }
    .alignItems(HorizontalAlign.Start).width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private networkInfo() {
    Column({ space: 8 }) {
      this.sectionTitle('网络与端口')
      AboutInfoRow({ theme: this.theme, caption: 'TCP 控制与文件', value: '默认端口 ' + DEFAULT_PORT })
      AboutInfoRow({ theme: this.theme, caption: 'UDP 音视频', value: '默认端口 ' + (DEFAULT_PORT + 1) })
      AboutInfoRow({ theme: this.theme, caption: 'UDP 局域网发现', value: '默认端口 ' + (DEFAULT_PORT + 2) })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private hardwareInfo() {
    Column({ space: 8 }) {
      this.sectionTitle('本机硬件解码能力')
      AboutInfoRow({ theme: this.theme, caption: deviceInfo.marketName || deviceInfo.productModel || '本机设备',
        value: deviceInfo.osFullName + ' · API ' + deviceInfo.sdkApiVersion })
      AboutInfoRow({ theme: this.theme, caption: 'H.264',
        value: this.codecDetails(this.codecs.h264Decoder, this.codecs.h264LowLatency, this.codecs.h264MaxRealTime) })
      AboutInfoRow({ theme: this.theme, caption: 'HEVC',
        value: this.codecDetails(this.codecs.hevcDecoder, this.codecs.hevcLowLatency, this.codecs.hevcMaxRealTime) })
      AboutInfoRow({ theme: this.theme, caption: 'HEVC 4:4:4', value: this.codecs.hevc444Available ? '128×128 试解码通过' :
        (this.codecs.hevcAvailable ? '未通过试解码' : '本机未检测到 HEVC 硬解') })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text('关于').width('100%').fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.theme.textPrimary)
        this.appInfo()
        this.updateInfo()
        this.networkInfo()
        this.hardwareInfo()
      }
      .width('100%').constraintSize({ maxWidth: 660 }).padding({ left: 14, right: 14, top: 12, bottom: 16 })
    }
    .width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto).backgroundColor(this.theme.bg)
  }
}
