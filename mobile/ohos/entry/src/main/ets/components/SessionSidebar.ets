import { ActiveSessionState, CodecPrefId, defaultMobilePrefs, DeviceCodecSummary, DisplayInfo, FPS_CHOICES,
  MobileControlPrefs, QUALITY_CHOICES, QualityId, ResolutionOption, StreamSettings } from '../model/Models';

const ACCENT: string = '#3B82F6';
const CARD: string = '#1B2233';
const TEXT: string = '#E5E9F2';
const MUTED: string = '#9AA3B5';
const QUALITY_LABELS: string[] = ['流畅', '高清', '超清', '原画', '自定义'];
const CODECS: CodecPrefId[] = [CodecPrefId.Auto, CodecPrefId.H264, CodecPrefId.Hevc];

@Component
struct SidebarSwitchRow {
  @Prop caption: string = '';
  @Prop checked: boolean = false;
  @Prop available: boolean = true;
  change: (on: boolean) => void = () => {};

  build() {
    Row({ space: 8 }) {
      Text(this.caption).fontSize(12).fontColor(this.available ? TEXT : MUTED).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.checked })
        .selectedColor(ACCENT)
        .enabled(this.available)
        .onChange((on: boolean) => this.change(on))
    }
    .width('100%')
    .height(32)
  }
}

@Component
struct SidebarActionButton {
  @Prop caption: string = '';
  action: () => void = () => {};

  build() {
    Button(this.caption)
      .height(32)
      .fontSize(12)
      .fontColor(TEXT)
      .backgroundColor('#27314A')
      .borderRadius(8)
      .focusable(false)
      .onClick(() => this.action())
  }
}

@Component
export struct SessionSidebar {
  @Prop session: ActiveSessionState | null = null;
  @Prop @Watch('replaceDraft') settings: StreamSettings = new StreamSettings();
  @Prop prefs: MobileControlPrefs = defaultMobilePrefs();
  @Prop codecs: DeviceCodecSummary = {
    h264Decoder: null, h264LowLatency: false, h264MaxRealTime: '', hevcDecoder: null, hevcLowLatency: false,
    hevcMaxRealTime: '', hevcAvailable: false, hevc444Available: false
  };
  @Prop imageAvailable: boolean = false;
  onClose: () => void = () => {};
  onFiles: () => void = () => {};
  onPrefs: (prefs: MobileControlPrefs) => void = () => {};
  onGameMode: () => void = () => {};
  onSwitchDisplay: (id: number) => void = () => {};
  onPaste: (result: PasteButtonOnClickResult) => void = () => {};
  onPrivacy: () => void = () => {};
  onDisplaysOff: () => void = () => {};
  onPickImage: () => void = () => {};
  onClearImage: () => void = () => {};
  onApply: (settings: StreamSettings) => void = () => {};
  onToggleStats: () => void = () => {};
  onRefresh: () => void = () => {};
  onDisconnect: () => void = () => {};

  @State private draft: StreamSettings = new StreamSettings();
  @State private dirty: boolean = false;
  private currentParameters: string = '';

  aboutToAppear(): void {
    this.replaceDraft();
  }

  private streamKey(settings: StreamSettings): string {
    return [settings.resolution.id, settings.fps.toString(), settings.quality, settings.customMbps.toString(),
      settings.codec, settings.chroma444.toString(), settings.audio.toString(), settings.clipboard.toString(),
      settings.cursorInVideo.toString(), settings.swapCtrlCmd.toString()].join('|');
  }

  private replaceDraft(): void {
    const parameters = this.streamKey(this.settings);
    if (parameters !== this.currentParameters) {
      this.currentParameters = parameters;
      this.draft = this.settings.copy();
      this.dirty = false;
    }
  }

  private updateDraft(update: (draft: StreamSettings) => void): void {
    const next = this.draft.copy();
    update(next);
    if (next.codec === CodecPrefId.H264) next.chroma444 = false;
    this.draft = next;
    this.dirty = this.streamKey(next) !== this.currentParameters;
  }

  private updatePrefs(update: (prefs: MobileControlPrefs) => void): void {
    const next: MobileControlPrefs = {
      touchMode: this.prefs.touchMode, sensitivity: this.prefs.sensitivity, naturalScroll: this.prefs.naturalScroll,
      haptic: this.prefs.haptic, keepScreenOn: this.prefs.keepScreenOn
    };
    update(next);
    this.onPrefs(next);
  }

  private resolutionOptions(): SelectOption[] {
    return ResolutionOption.ALL.map((item: ResolutionOption): SelectOption => { return { value: item.label }; });
  }

  private fpsOptions(): SelectOption[] {
    return FPS_CHOICES.map((fps: number): SelectOption => { return { value: fps + ' fps' }; });
  }

  private qualityOptions(): SelectOption[] {
    return QUALITY_LABELS.map((value: string): SelectOption => { return { value }; });
  }

  private codecOptions(): SelectOption[] {
    const result: SelectOption[] = [{ value: '自动' }, { value: 'H.264' }];
    if (this.codecs.hevcAvailable) result.push({ value: 'HEVC (H.265)' });
    return result;
  }

  @Builder
  private sectionTitle(label: string) {
    Text(label).fontSize(14).fontWeight(FontWeight.Medium).fontColor(TEXT).width('100%')
  }

  @Builder
  private pointerCard() {
    Column({ space: 7 }) {
      this.sectionTitle('操控与指针')
      Row({ space: 6 }) {
        Button('触控板')
          .layoutWeight(1).height(32).fontSize(12).fontColor(TEXT)
          .backgroundColor(this.prefs.touchMode === 'trackpad' ? ACCENT : '#27314A')
          .focusable(false)
          .onClick(() => this.updatePrefs(value => { value.touchMode = 'trackpad'; }))
        Button('直触')
          .layoutWeight(1).height(32).fontSize(12).fontColor(TEXT)
          .backgroundColor(this.prefs.touchMode === 'direct' ? ACCENT : '#27314A')
          .focusable(false)
          .onClick(() => this.updatePrefs(value => { value.touchMode = 'direct'; }))
      }
      .width('100%')
      Text('指针灵敏度  ' + this.prefs.sensitivity.toFixed(1) + '×').width('100%').fontSize(12).fontColor(TEXT)
      Slider({ min: 0.4, max: 2.5, step: 0.1, value: this.prefs.sensitivity })
        .selectedColor(ACCENT)
        .onChange((value: number, mode: SliderChangeMode) => {
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.updatePrefs(prefs => { prefs.sensitivity = value; });
          }
        })
      SidebarSwitchRow({ caption: '自然滚轮', checked: this.prefs.naturalScroll,
        change: (on: boolean) => this.updatePrefs(prefs => { prefs.naturalScroll = on; }) })
      SidebarSwitchRow({ caption: '触觉反馈', checked: this.prefs.haptic,
        change: (on: boolean) => this.updatePrefs(prefs => { prefs.haptic = on; }) })
      SidebarSwitchRow({ caption: '屏幕常亮', checked: this.prefs.keepScreenOn,
        change: (on: boolean) => this.updatePrefs(prefs => { prefs.keepScreenOn = on; }) })
      SidebarSwitchRow({ caption: '游戏模式', checked: this.session?.gameMode ?? false, available: this.session !== null,
        change: () => this.onGameMode() })
    }
    .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private displaysCard() {
    Column({ space: 7 }) {
      this.sectionTitle('多显示器')
      ForEach(this.session?.info.displays ?? [], (item: DisplayInfo, index: number) => {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(item.name || ('显示器 ' + (index + 1))).fontSize(12).fontColor(TEXT).maxLines(1)
            Text((item.main ? '主屏 · ' : '') + item.width + '×' + item.height).fontSize(11).fontColor(MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          if (item.id === this.session?.info.displayId) Text('当前').fontSize(11).fontColor('#93C5FD')
        }
        .width('100%').padding(8).backgroundColor('#27314A').borderRadius(8)
        .onClick(() => {
          if (item.id !== this.session?.info.displayId) this.onSwitchDisplay(item.id);
        })
      }, (item: DisplayInfo) => item.id.toString())
    }
    .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private pasteCard() {
    Column({ space: 8 }) {
      this.sectionTitle('剪贴板')
      Row({ space: 8 }) {
        Text('发送手机剪贴板到电脑').fontSize(12).fontColor(MUTED).layoutWeight(1)
        PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE })
          .backgroundColor('#27314A')
          .iconColor('#FFFFFF')
          .fontColor('#FFFFFF')
          .padding(8)
          .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
            if (result === PasteButtonOnClickResult.SUCCESS) this.onPaste(result);
          })
      }
      .width('100%')
    }
    .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private privacyCard() {
    Column({ space: 7 }) {
      this.sectionTitle('隐私屏与熄屏')
      SidebarSwitchRow({ caption: '隐私屏', checked: this.session?.privacyOn === true && this.session?.displaysOff !== true,
        available: this.session?.privacySupported === true, change: () => this.onPrivacy() })
      SidebarSwitchRow({ caption: '熄屏', checked: this.session?.displaysOff === true,
        available: this.session?.privacySupported === true, change: () => this.onDisplaysOff() })
      Row({ space: 6 }) {
        SidebarActionButton({ caption: '选择图片', action: () => this.onPickImage() })
        if (this.imageAvailable) SidebarActionButton({ caption: '恢复黑屏', action: () => this.onClearImage() })
      }
      .width('100%')
      Text(this.imageAvailable ? '已设置自定义图片' : '当前使用黑屏')
        .width('100%').fontSize(11).fontColor(MUTED)
    }
    .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private streamCard() {
    Column({ space: 7 }) {
      this.sectionTitle('画质与编码')
      this.settingLabel('分辨率')
      Select(this.resolutionOptions())
        .selected(ResolutionOption.ALL.findIndex((value: ResolutionOption) => value.id === this.draft.resolution.id))
        .value(this.draft.resolution.label).fontColor(TEXT).backgroundColor('#27314A')
        .optionFontColor(TEXT).menuBackgroundColor(CARD).width('100%')
        .onSelect((index: number) => this.updateDraft(settings => { settings.resolution = ResolutionOption.ALL[index]; }))
      this.settingLabel('帧率')
      Select(this.fpsOptions()).selected(FPS_CHOICES.indexOf(this.draft.fps)).value(this.draft.fps + ' fps')
        .fontColor(TEXT).backgroundColor('#27314A').optionFontColor(TEXT).menuBackgroundColor(CARD).width('100%')
        .onSelect((index: number) => this.updateDraft(settings => { settings.fps = FPS_CHOICES[index]; }))
      this.settingLabel('画质')
      Select(this.qualityOptions()).selected(QUALITY_CHOICES.indexOf(this.draft.quality))
        .value(QUALITY_LABELS[QUALITY_CHOICES.indexOf(this.draft.quality)])
        .fontColor(TEXT).backgroundColor('#27314A').optionFontColor(TEXT).menuBackgroundColor(CARD).width('100%')
        .onSelect((index: number) => this.updateDraft(settings => { settings.quality = QUALITY_CHOICES[index]; }))
      if (this.draft.quality === QualityId.Custom) {
        Text('目标码率  ' + this.draft.customMbps + ' Mbps').width('100%').fontSize(12).fontColor(MUTED)
        Slider({ min: 2, max: 400, step: 1, value: this.draft.customMbps })
          .selectedColor(ACCENT)
          .onChange((value: number) => this.updateDraft(settings => { settings.customMbps = value; }))
      }
      this.settingLabel('编码器')
      Select(this.codecOptions()).selected(CODECS.indexOf(this.draft.codec))
        .value(this.draft.codec === CodecPrefId.Hevc ? 'HEVC (H.265)' :
          (this.draft.codec === CodecPrefId.H264 ? 'H.264' : '自动'))
        .fontColor(TEXT).backgroundColor('#27314A').optionFontColor(TEXT).menuBackgroundColor(CARD).width('100%')
        .onSelect((index: number) => this.updateDraft(settings => { settings.codec = CODECS[index]; }))
      SidebarSwitchRow({ caption: 'HEVC 4:4:4', checked: this.draft.chroma444,
        available: this.codecs.hevc444Available && this.draft.codec !== CodecPrefId.H264,
        change: (on: boolean) => this.updateDraft(settings => { settings.chroma444 = on; }) })
      SidebarSwitchRow({ caption: '声音', checked: this.draft.audio,
        change: (on: boolean) => this.updateDraft(settings => { settings.audio = on; }) })
      SidebarSwitchRow({ caption: '剪贴板同步', checked: this.draft.clipboard,
        change: (on: boolean) => this.updateDraft(settings => { settings.clipboard = on; }) })
      SidebarSwitchRow({ caption: '光标画进视频', checked: this.draft.cursorInVideo,
        change: (on: boolean) => this.updateDraft(settings => { settings.cursorInVideo = on; }) })
      if (this.session?.info.hostOs === 0) {
        SidebarSwitchRow({ caption: 'Ctrl / Command 互换', checked: this.draft.swapCtrlCmd,
          change: (on: boolean) => this.updateDraft(settings => { settings.swapCtrlCmd = on; }) })
      }
      if (this.dirty) {
        Button('应用设置并重连')
          .width('100%').height(38).fontSize(13).fontColor('#FFFFFF').backgroundColor(ACCENT).borderRadius(8)
          .focusable(false)
          .onClick(() => this.onApply(this.draft.copy()))
      }
    }
    .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private settingLabel(label: string) {
    Text(label).width('100%').fontSize(12).fontColor(MUTED)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Column({ space: 4 }) {
          Text(this.session?.info.hostName || '会话控制').fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor(TEXT).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.session?.stats.formatLine() ?? '').fontSize(10).fontColor(MUTED).maxLines(2)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        SidebarActionButton({ caption: '文件', action: () => this.onFiles() })
        SidebarActionButton({ caption: '关闭', action: () => this.onClose() })
      }
      .width('100%')
      .padding({ top: 10, left: 10, right: 10 })

      if (this.session?.info.clipboard === true) {
        Column() {
          this.pasteCard()
        }
        .width('100%')
        .padding({ left: 10, right: 10 })
      }

      Scroll() {
        Column({ space: 8 }) {
          this.pointerCard()
          if ((this.session?.info.displays.length ?? 0) > 1) this.displaysCard()
          this.privacyCard()
          this.streamCard()
          Column({ space: 7 }) {
            SidebarSwitchRow({ caption: '统计浮窗', checked: this.settings.showStats, change: () => this.onToggleStats() })
            Row({ space: 8 }) {
              SidebarActionButton({ caption: '刷新画面', action: () => this.onRefresh() })
              Button('断开连接').height(32).fontSize(12).fontColor('#FFFFFF').backgroundColor('#CCDC2626')
                .borderRadius(8).focusable(false).onClick(() => this.onDisconnect())
            }
            .width('100%')
          }
          .width('100%').padding(11).backgroundColor(CARD).borderRadius(12)
        }
        .width('100%').padding({ left: 10, right: 10, bottom: 10 })
      }
      .width('100%').layoutWeight(1).scrollBar(BarState.Auto)
    }
    .width(300)
    .height('100%')
    .backgroundColor('#EE141824')
    .borderWidth({ left: '1px' })
    .borderColor('#22FFFFFF')
    .position({ top: 0, right: 0 })
  }
}
