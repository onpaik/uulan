import {
  AppearanceId, CodecPrefId, defaultMobilePrefs, FPS_CHOICES, MobileControlPrefs, QUALITY_CHOICES, QualityId,
  ResolutionOption, StreamSettings
} from '../model/Models';
import { LIGHT_THEME, ThemePalette } from '../model/Theme';

const RESOLUTION_OPTIONS: SelectOption[] = ResolutionOption.ALL.map(
  (item: ResolutionOption): SelectOption => ({ value: item.label }));
const FPS_OPTIONS: SelectOption[] = FPS_CHOICES.map((fps: number): SelectOption => ({ value: fps + ' fps' }));
const QUALITY_OPTIONS: SelectOption[] = [
  { value: '流畅' }, { value: '高清' }, { value: '超清' }, { value: '原画' }, { value: '自定义' }
];
const CODEC_OPTIONS: SelectOption[] = [{ value: '自动' }, { value: 'H.264' }, { value: 'HEVC' }];
const CODECS: CodecPrefId[] = [CodecPrefId.Auto, CodecPrefId.H264, CodecPrefId.Hevc];

@Component
struct SettingsSelectRow {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop caption: string = '';
  @Prop choices: SelectOption[] = [];
  @Prop selectedIndex: number = 0;
  change: (index: number) => void = () => {};

  build() {
    Row({ space: 8 }) {
      Text(this.caption).layoutWeight(1).fontSize(14).fontColor(this.theme.textPrimary)
      Select(this.choices).selected(this.selectedIndex).value(this.choices[this.selectedIndex]?.value ?? '请选择')
        .width(174).fontColor(this.theme.textPrimary).backgroundColor(this.theme.inputBg)
        .menuBackgroundColor(this.theme.card).optionBgColor(this.theme.card).optionFontColor(this.theme.textPrimary)
        .selectedOptionFontColor(this.theme.accentText).selectedOptionBgColor(this.theme.accentSoft)
        .onSelect((index: number) => this.change(index))
    }
    .width('100%')
  }
}

@Component
struct SettingsToggleRow {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop caption: string = '';
  @Prop checked: boolean = false;
  @Prop available: boolean = true;
  change: (enabled: boolean) => void = () => {};

  build() {
    Row({ space: 8 }) {
      Text(this.caption).layoutWeight(1).fontSize(14).fontColor(this.available ?
        this.theme.textPrimary : this.theme.textSecondary)
      Toggle({ type: ToggleType.Switch, isOn: this.checked })
        .selectedColor(this.theme.accent)
        .switchPointColor(this.checked ? (this.theme.isDark ? this.theme.bg : this.theme.card) : this.theme.textSecondary)
        .switchStyle({ unselectedColor: this.theme.inputBg })
        .enabled(this.available).accessibilityText(this.caption)
        .onChange((enabled: boolean) => this.change(enabled))
    }
    .width('100%').height(36)
  }
}

@Component
struct SettingsSegment {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop caption: string = '';
  @Prop highlighted: boolean = false;
  action: () => void = () => {};

  build() {
    Button(this.caption)
      .layoutWeight(1).height(36).borderRadius(8).fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor(this.highlighted ? this.theme.accentText : this.theme.textPrimary)
      .backgroundColor(this.highlighted ? this.theme.accentSoft : this.theme.inputBg)
      .border({ width: '1px', color: this.highlighted ? this.theme.accent : this.theme.border })
      .onClick(() => this.action())
  }
}

@Component
export struct SettingsView {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop settings: StreamSettings = new StreamSettings();
  @Prop prefs: MobileControlPrefs = defaultMobilePrefs();
  @Prop appearance: AppearanceId = AppearanceId.System;
  @Prop hevcAvailable: boolean = false;
  @Prop hevc444Available: boolean = false;
  @Prop hasPrivacyImage: boolean = false;
  @Prop notice: string = '';
  onSettings: (update: (settings: StreamSettings) => void) => void = () => {};
  onPrefs: (prefs: MobileControlPrefs) => void = () => {};
  onAppearance: (appearance: AppearanceId) => void = () => {};
  onPickPrivacyImage: () => void = () => {};
  onClearPrivacyImage: () => void = () => {};
  @State private mbpsPreview: number = 0;
  @State private sensitivityPreview: number = 0;

  private editPrefs(update: (value: MobileControlPrefs) => void): void {
    const next: MobileControlPrefs = {
      touchMode: this.prefs.touchMode, sensitivity: this.prefs.sensitivity, naturalScroll: this.prefs.naturalScroll,
      haptic: this.prefs.haptic, keepScreenOn: this.prefs.keepScreenOn
    };
    update(next);
    this.onPrefs(next);
  }

  @Builder
  private sectionTitle(label: string) {
    Text(label).width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.theme.textPrimary)
  }

  @Builder
  private videoSettings() {
    Column({ space: 9 }) {
      this.sectionTitle('画质与编码')
      SettingsSelectRow({ theme: this.theme, caption: '默认分辨率', choices: RESOLUTION_OPTIONS,
        selectedIndex: ResolutionOption.ALL.findIndex((item: ResolutionOption) => item.id === this.settings.resolution.id),
        change: (index: number) => this.onSettings(value => { value.resolution = ResolutionOption.ALL[index]; }) })
      SettingsSelectRow({ theme: this.theme, caption: '目标帧率', choices: FPS_OPTIONS,
        selectedIndex: FPS_CHOICES.indexOf(this.settings.fps),
        change: (index: number) => this.onSettings(value => { value.fps = FPS_CHOICES[index]; }) })
      SettingsSelectRow({ theme: this.theme, caption: '画质档位', choices: QUALITY_OPTIONS,
        selectedIndex: QUALITY_CHOICES.indexOf(this.settings.quality),
        change: (index: number) => this.onSettings(value => { value.quality = QUALITY_CHOICES[index]; }) })
      if (this.settings.quality === QualityId.Custom) {
        Column() {
          Text('目标码率 · ' + (this.mbpsPreview || this.settings.customMbps) + ' Mbps')
            .width('100%').fontSize(13).fontColor(this.theme.textPrimary)
          Slider({ value: this.settings.customMbps, min: 2, max: 400, step: 1 })
            .width('100%').blockColor(this.theme.accent).selectedColor(this.theme.accent).trackColor(this.theme.accentSoft)
            .accessibilityText('目标码率')
            .onChange((value: number, mode: SliderChangeMode) => {
              this.mbpsPreview = value;
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.onSettings(settings => { settings.customMbps = value; });
                this.mbpsPreview = 0;
              }
            })
        }
        .width('100%')
      }
      SettingsSelectRow({ theme: this.theme, caption: '视频编码',
        choices: this.hevcAvailable ? CODEC_OPTIONS : CODEC_OPTIONS.slice(0, 2),
        selectedIndex: CODECS.indexOf(this.settings.codec),
        change: (index: number) => this.onSettings(value => { value.codec = CODECS[index]; }) })
      SettingsToggleRow({ theme: this.theme, caption: '4:4:4 清晰文字', checked: this.settings.chroma444,
        available: this.hevc444Available && this.settings.codec !== CodecPrefId.H264,
        change: (enabled: boolean) => this.onSettings(value => { value.chroma444 = enabled; }) })
      if (!this.hevcAvailable || !this.hevc444Available || this.settings.codec === CodecPrefId.H264) {
        Text(!this.hevcAvailable ? '本机未检测到 HEVC 硬解' :
          (!this.hevc444Available ? '本机未通过 HEVC 4:4:4 试解码' : '选择自动或 HEVC 后可开启 4:4:4'))
          .fontSize(12).fontColor(this.theme.textSecondary).width('100%')
      }
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private audioSettings() {
    Column({ space: 4 }) {
      this.sectionTitle('声音与剪贴板')
      SettingsToggleRow({ theme: this.theme, caption: '传输系统声音', checked: this.settings.audio,
        change: (enabled: boolean) => this.onSettings(value => { value.audio = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: '剪贴板同步', checked: this.settings.clipboard,
        change: (enabled: boolean) => this.onSettings(value => { value.clipboard = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: '光标画进视频', checked: this.settings.cursorInVideo,
        change: (enabled: boolean) => this.onSettings(value => { value.cursorInVideo = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: 'Ctrl 与 Command 互换', checked: this.settings.swapCtrlCmd,
        change: (enabled: boolean) => this.onSettings(value => { value.swapCtrlCmd = enabled; }) })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private controlSettings() {
    Column({ space: 6 }) {
      this.sectionTitle('触控与操控')
      Row({ space: 8 }) {
        SettingsSegment({ theme: this.theme, caption: '触控板', highlighted: this.prefs.touchMode === 'trackpad',
          action: () => this.editPrefs(value => { value.touchMode = 'trackpad'; }) })
        SettingsSegment({ theme: this.theme, caption: '直触', highlighted: this.prefs.touchMode === 'direct',
          action: () => this.editPrefs(value => { value.touchMode = 'direct'; }) })
      }
      .width('100%')
      Text('指针灵敏度 · ' + (this.sensitivityPreview || this.prefs.sensitivity).toFixed(1) + 'x')
        .width('100%').fontSize(13).fontColor(this.theme.textPrimary)
      Slider({ value: this.prefs.sensitivity, min: 0.4, max: 2.5, step: 0.1 })
        .blockColor(this.theme.accent).selectedColor(this.theme.accent).trackColor(this.theme.accentSoft)
        .width('100%').accessibilityText('指针灵敏度')
        .onChange((value: number, mode: SliderChangeMode) => {
          this.sensitivityPreview = value;
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.editPrefs(prefs => { prefs.sensitivity = value; });
            this.sensitivityPreview = 0;
          }
        })
      SettingsToggleRow({ theme: this.theme, caption: '自然滚轮', checked: this.prefs.naturalScroll,
        change: (enabled: boolean) => this.editPrefs(value => { value.naturalScroll = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: '触觉反馈', checked: this.prefs.haptic,
        change: (enabled: boolean) => this.editPrefs(value => { value.haptic = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: '会话屏幕常亮', checked: this.prefs.keepScreenOn,
        change: (enabled: boolean) => this.editPrefs(value => { value.keepScreenOn = enabled; }) })
      SettingsToggleRow({ theme: this.theme, caption: '显示统计浮窗', checked: this.settings.showStats,
        change: (enabled: boolean) => this.onSettings(value => { value.showStats = enabled; }) })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private appearanceSettings() {
    Column({ space: 10 }) {
      this.sectionTitle('外观与隐私屏')
      Row({ space: 8 }) {
        SettingsSegment({ theme: this.theme, caption: '跟随系统', highlighted: this.appearance === AppearanceId.System,
          action: () => this.onAppearance(AppearanceId.System) })
        SettingsSegment({ theme: this.theme, caption: '浅色', highlighted: this.appearance === AppearanceId.Light,
          action: () => this.onAppearance(AppearanceId.Light) })
        SettingsSegment({ theme: this.theme, caption: '深色', highlighted: this.appearance === AppearanceId.Dark,
          action: () => this.onAppearance(AppearanceId.Dark) })
      }
      .width('100%')
      Divider().color(this.theme.divider)
      Text('自定义隐私屏图片').width('100%').fontSize(14).fontColor(this.theme.textPrimary)
      Text(this.hasPrivacyImage ? '当前使用自定义图片' : '当前使用黑屏')
        .width('100%').fontSize(12).fontColor(this.theme.textSecondary)
      Row({ space: 8 }) {
        SettingsSegment({ theme: this.theme, caption: '选择图片', action: () => this.onPickPrivacyImage() })
        if (this.hasPrivacyImage) {
          SettingsSegment({ theme: this.theme, caption: '恢复黑屏', action: () => this.onClearPrivacyImage() })
        }
      }
      .width('100%')
      if (this.notice) {
        Text(this.notice).width('100%').fontSize(12).fontColor(this.theme.textPrimary)
      }
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text('设置').width('100%').fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.theme.textPrimary)
        this.videoSettings()
        this.audioSettings()
        this.controlSettings()
        this.appearanceSettings()
      }
      .width('100%').constraintSize({ maxWidth: 660 }).padding({ left: 14, right: 14, top: 12, bottom: 16 })
    }
    .width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto).backgroundColor(this.theme.bg)
  }
}
