import {
  AddressParser, CodecPrefId, ConnectionPreset, DEFAULT_PORT, DiscoveredHost, DisplayInfo, SavedHostItem, StreamSettings
} from '../model/Models';
import { accentForeground, LIGHT_THEME, ThemePalette } from '../model/Theme';
import { UpdateUiState } from '../model/UpdateChecker';

export interface DeviceConnectRequest {
  address: string;
  password: string;
  remember: boolean;
  name: string;
  displayId?: number;
  nativeWidth?: number;
  nativeHeight?: number;
}

function addressLabel(addr: string, port: number): string {
  return addr + ':' + port;
}

@Component
struct DeviceActionButton {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop caption: string = '';
  @Prop primary: boolean = false;
  @Prop available: boolean = true;
  action: () => void = () => {};

  build() {
    Button(this.caption)
      .height(34).padding({ left: 12, right: 12 }).borderRadius(8)
      .fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor(this.primary ? accentForeground() : this.theme.accentText)
      .backgroundColor(this.primary ? this.theme.accent : this.theme.accentSoft)
      .enabled(this.available).onClick(() => this.action())
  }
}

@Component
struct DeviceInput {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop value: string = '';
  @Prop hint: string = '';
  @Prop inputType: InputType = InputType.Normal;
  change: (value: string) => void = () => {};
  submit: () => void = () => {};

  build() {
    TextInput({ text: this.value, placeholder: this.hint })
      .type(this.inputType).width('100%').height(44).borderRadius(8)
      .backgroundColor(this.theme.inputBg).fontColor(this.theme.textPrimary)
      .placeholderColor(this.theme.textPrimary).caretColor(this.theme.accent)
      .border({ width: '1px', color: this.theme.border })
      .onChange((value: string) => this.change(value)).onSubmit(() => this.submit())
  }
}

@Component
struct DeviceSummary {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop name: string = '';
  @Prop address: string = '';
  @Prop platform: string = '';
  @Prop details: string = '';

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(this.name || this.address).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme.textPrimary)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '76%' })
        if (this.platform) {
          Text(this.platform).fontSize(11).fontColor(this.theme.accentText)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 }).backgroundColor(this.theme.accentSoft).borderRadius(4)
        }
      }
      .width('100%')
      Text(this.address).fontSize(12).fontColor(this.theme.textSecondary).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.details) Text(this.details).fontSize(12).fontColor(this.theme.textSecondary)
    }
    .alignItems(HorizontalAlign.Start).width('100%')
  }
}

@Component
export struct DevicesView {
  @Prop theme: ThemePalette = LIGHT_THEME;
  @Prop settings: StreamSettings = new StreamSettings();
  @Prop hevcAvailable: boolean = false;
  @Prop hevc444Available: boolean = false;
  @Prop update: UpdateUiState = new UpdateUiState();
  @Prop connecting: boolean = false;
  @Prop scanning: boolean = false;
  @Prop connectError: string = '';
  @Prop scanError: string = '';
  @Prop discovered: DiscoveredHost[] = [];
  @Prop savedHosts: SavedHostItem[] = [];
  onConnect: (request: DeviceConnectRequest) => void = () => {};
  onCancelConnecting: () => void = () => {};
  onRefresh: () => void = () => {};
  onConnectError: (message: string) => void = () => {};
  onPreset: (preset: ConnectionPreset) => void = () => {};
  onOpenRelease: (url: string) => void = () => {};
  onDismissUpdate: () => void = () => {};
  onSkipUpdate: () => void = () => {};
  onEditHost: (addr: string, port: number, updated: SavedHostItem) => void = () => {};
  onDeleteHost: (addr: string, port: number) => void = () => {};

  @State private address: string = '';
  @State private password: string = '';
  @State private remember: boolean = false;
  @State private editing: SavedHostItem | null = null;
  @State private editName: string = '';
  @State private editAddr: string = '';
  @State private editPort: string = '';
  @State private editPassword: string = '';
  @State private editError: string = '';

  private matchingHost(addr: string, port: number): SavedHostItem | undefined {
    return this.savedHosts.find((host: SavedHostItem) => host.addr.toLowerCase() === addr.toLowerCase() && host.port === port);
  }

  private findDiscovered(addr: string, port: number): DiscoveredHost | undefined {
    return this.discovered.find((host: DiscoveredHost) => host.addr === addr && host.port === port);
  }

  private primaryDisplay(host: DiscoveredHost | undefined, id?: number): DisplayInfo | undefined {
    const displays = host?.displays ?? [];
    return displays.find((item: DisplayInfo) => item.id === id) ??
      displays.find((item: DisplayInfo) => item.main) ?? displays[0];
  }

  private fillHost(addr: string, port: number, saved?: SavedHostItem): void {
    this.address = addressLabel(addr, port);
    this.password = saved?.password ?? '';
    this.remember = this.password.length > 0;
    this.onConnectError('');
  }

  private connectManual(): void {
    if (this.connecting) return;
    try {
      const endpoint = AddressParser.parseHostPort(this.address);
      const saved = this.matchingHost(endpoint.host, endpoint.port);
      const discovered = this.findDiscovered(endpoint.host, endpoint.port);
      this.connectTo(endpoint.host, endpoint.port, this.password, this.remember, saved, discovered);
    } catch (error) {
      this.onConnectError((error as Error).message);
    }
  }

  private connectTo(addr: string, port: number, password: string, remember: boolean,
    saved?: SavedHostItem, discovered?: DiscoveredHost): void {
    if (this.connecting) return;
    const target = this.primaryDisplay(discovered, saved?.display_id);
    this.onConnect({
      address: addressLabel(addr, port), password, remember, name: saved?.name || discovered?.name || '',
      displayId: target?.id ?? saved?.display_id, nativeWidth: target?.width, nativeHeight: target?.height
    });
  }

  private connectDiscovered(host: DiscoveredHost): void {
    const saved = this.matchingHost(host.addr, host.port);
    const filled = this.address.trim() === addressLabel(host.addr, host.port);
    const password = filled ? this.password : (saved?.password ?? '');
    this.connectTo(host.addr, host.port, password, filled ? this.remember : password.length > 0, saved, host);
  }

  private connectSaved(record: SavedHostItem): void {
    const host = this.matchingHost(record.addr, record.port);
    if (!host) return;
    this.connectTo(host.addr, host.port, host.password, !!host.password, host,
      this.findDiscovered(host.addr, host.port));
  }

  private beginEdit(record: SavedHostItem): void {
    const host = this.matchingHost(record.addr, record.port);
    if (!host) return;
    this.editName = host.name;
    this.editAddr = host.addr;
    this.editPort = host.port.toString();
    this.editPassword = host.password;
    this.editError = '';
    this.editing = host;
  }

  private saveEdit(): void {
    const original = this.editing;
    if (!original) return;
    try {
      const endpoint = AddressParser.parseHostPort(this.editAddr.trim() + ':' + this.editPort.trim());
      const edited: SavedHostItem = {
        addr: endpoint.host, port: endpoint.port, name: this.editName.trim(), password: this.editPassword,
        display_id: original.display_id, last_used: original.last_used, os: original.os
      };
      this.onEditHost(original.addr, original.port, edited);
      if (this.address === addressLabel(original.addr, original.port)) this.fillHost(edited.addr, edited.port, edited);
      this.editing = null;
    } catch (error) {
      this.editError = (error as Error).message;
    }
  }

  private presetAvailable(preset: ConnectionPreset): boolean {
    return (!preset.chroma444 || this.hevc444Available) && (preset.codec !== CodecPrefId.Hevc || this.hevcAvailable);
  }

  private selectedPreset(preset: ConnectionPreset): boolean {
    return this.presetAvailable(preset) && ConnectionPreset.matching(this.settings, this.hevc444Available)?.id === preset.id;
  }

  private hostPlatform(os: number | undefined): string {
    if (os === 0) return 'Mac';
    if (os === 1) return 'Windows';
    return '';
  }

  private displayDetails(host: DiscoveredHost): string {
    const display = this.primaryDisplay(host);
    return display ? (host.displays?.length ?? 0) + ' 台显示器 · 主屏 ' + display.width + '×' + display.height : '';
  }

  @Builder
  private title(label: string) {
    Text(label).width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.theme.textPrimary)
  }

  @Builder
  private updateBanner() {
    Column({ space: 8 }) {
      Text('新版本 ' + this.update.banner?.label).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.theme.accentText)
      if (this.update.banner && this.update.banner.notes.length > 0) {
        Text(this.update.banner.notes.slice(0, 3).join('\n')).fontSize(13).fontColor(this.theme.textPrimary)
          .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
      } else if (this.update.banner?.date) {
        Text('发布于 ' + this.update.banner.date).fontSize(13).fontColor(this.theme.textPrimary)
      }
      Row({ space: 6 }) {
        DeviceActionButton({ theme: this.theme, caption: '前往下载', primary: true, action: () => {
          const update = this.update.banner;
          if (update) this.onOpenRelease(update.url);
        } })
        DeviceActionButton({ theme: this.theme, caption: '稍后', action: () => this.onDismissUpdate() })
        DeviceActionButton({ theme: this.theme, caption: '跳过此版本', action: () => this.onSkipUpdate() })
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start).width('100%').padding(12)
    .borderRadius(12).backgroundColor(this.theme.accentSoft)
  }

  @Builder
  private presetList() {
    Column({ space: 8 }) {
      this.title('画质预设')
      Scroll() {
        Row({ space: 8 }) {
          ForEach(ConnectionPreset.ALL, (preset: ConnectionPreset) => {
            Column({ space: 4 }) {
              Text(preset.name).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(this.selectedPreset(preset) ? this.theme.accentText :
                  (this.presetAvailable(preset) ? this.theme.textPrimary : this.theme.textSecondary))
              Text(this.presetAvailable(preset) ? preset.summary : '本机硬解不支持')
                .fontSize(11).fontColor(this.selectedPreset(preset) ? this.theme.accentText : this.theme.textSecondary)
            }
            .alignItems(HorizontalAlign.Start).padding(9).borderRadius(8)
            .backgroundColor(this.selectedPreset(preset) ? this.theme.accentSoft : this.theme.card)
            .border({ width: '1px', color: this.selectedPreset(preset) ? this.theme.accent : this.theme.border })
            .onClick(() => {
              if (this.presetAvailable(preset)) this.onPreset(preset);
            })
          }, (preset: ConnectionPreset) => preset.id)
        }
        .padding({ bottom: 2 })
      }
      .width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private manualConnection() {
    Column({ space: 10 }) {
      this.title('连接电脑')
      DeviceInput({ theme: this.theme, value: this.address, hint: 'IPv4、域名或主机:端口',
        change: (value: string) => this.address = value, submit: () => this.connectManual() })
      DeviceInput({ theme: this.theme, value: this.password, hint: '连接密码', inputType: InputType.Password,
        change: (value: string) => this.password = value, submit: () => this.connectManual() })
      Row() {
        Text('记住密码').fontSize(14).fontColor(this.theme.textPrimary).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.remember })
          .selectedColor(this.theme.accent)
          .switchPointColor(this.remember ?
            (this.theme.isDark ? this.theme.bg : this.theme.card) : this.theme.textSecondary)
          .switchStyle({ unselectedColor: this.theme.inputBg })
          .accessibilityText('记住密码')
          .onChange((remember: boolean) => this.remember = remember)
      }
      .width('100%')
      Button(this.connecting ? '取消连接' : '连接')
        .width('100%').height(42).borderRadius(8).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(this.connecting ? this.theme.dangerText : accentForeground())
        .backgroundColor(this.connecting ? this.theme.dangerBg : this.theme.accent)
        .onClick(() => {
          if (this.connecting) this.onCancelConnecting();
          else this.connectManual();
        })
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private discoveredDevices() {
    Column({ space: 10 }) {
      this.title('局域网发现')
      if (this.scanError) {
        Text(this.scanError).width('100%').fontSize(13).fontColor(this.theme.dangerText)
          .backgroundColor(this.theme.dangerBg).padding(8).borderRadius(8)
      } else if (this.discovered.length === 0 && !this.scanning) {
        Text('未发现设备，可手动输入地址连接。').width('100%').fontSize(13).fontColor(this.theme.textSecondary)
      }
      ForEach(this.discovered, (host: DiscoveredHost) => {
        Column({ space: 7 }) {
          DeviceSummary({ theme: this.theme, name: host.name, address: addressLabel(host.addr, host.port),
            platform: this.hostPlatform(host.os), details: this.displayDetails(host) })
          Row({ space: 6 }) {
            DeviceActionButton({ theme: this.theme, caption: '填入', available: !this.connecting,
              action: () => this.fillHost(host.addr, host.port, this.matchingHost(host.addr, host.port)) })
            DeviceActionButton({ theme: this.theme, caption: '连接', available: !this.connecting,
              action: () => this.connectDiscovered(host) })
          }
          .width('100%').justifyContent(FlexAlign.End)
          Divider().color(this.theme.divider)
        }
        .width('100%')
      }, (host: DiscoveredHost) => addressLabel(host.addr, host.port) + '|' + JSON.stringify(host))
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private recentDevices() {
    Column({ space: 10 }) {
      this.title('最近连接')
      if (this.savedHosts.length === 0) {
        Text('暂无连接记录').width('100%').fontSize(13).fontColor(this.theme.textSecondary)
      }
      ForEach(this.savedHosts, (host: SavedHostItem) => {
        Column({ space: 7 }) {
          DeviceSummary({ theme: this.theme, name: host.name, address: addressLabel(host.addr, host.port),
            platform: this.hostPlatform(host.os) })
          Row({ space: 6 }) {
            DeviceActionButton({ theme: this.theme, caption: '填入', available: !this.connecting,
              action: () => this.fillHost(host.addr, host.port, this.matchingHost(host.addr, host.port)) })
            DeviceActionButton({ theme: this.theme, caption: '直连', available: !this.connecting,
              action: () => this.connectSaved(host) })
            DeviceActionButton({ theme: this.theme, caption: '编辑', available: !this.connecting,
              action: () => this.beginEdit(host) })
            Button('删除').height(34).fontSize(13).borderRadius(8).fontColor(this.theme.dangerText)
              .backgroundColor(this.theme.dangerBg).enabled(!this.connecting)
              .onClick(() => this.onDeleteHost(host.addr, host.port))
          }
          .width('100%').justifyContent(FlexAlign.End)
          Divider().color(this.theme.divider)
        }
        .width('100%')
      }, (host: SavedHostItem) => addressLabel(host.addr, host.port) + '|' + host.name + '|' + host.last_used)
    }
    .width('100%').padding(12).backgroundColor(this.theme.card).borderRadius(12)
  }

  @Builder
  private editDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column().width('100%').height('100%').backgroundColor(this.theme.divider).onClick(() => this.editing = null)
      Column({ space: 10 }) {
        this.title('编辑最近连接')
        DeviceInput({ theme: this.theme, value: this.editName, hint: '别名',
          change: (value: string) => this.editName = value, submit: () => this.saveEdit() })
        DeviceInput({ theme: this.theme, value: this.editAddr, hint: 'IPv4 或域名',
          change: (value: string) => this.editAddr = value, submit: () => this.saveEdit() })
        DeviceInput({ theme: this.theme, value: this.editPort, hint: '端口（默认 ' + DEFAULT_PORT + '）',
          inputType: InputType.Number, change: (value: string) => this.editPort = value, submit: () => this.saveEdit() })
        DeviceInput({ theme: this.theme, value: this.editPassword, hint: '连接密码', inputType: InputType.Password,
          change: (value: string) => this.editPassword = value, submit: () => this.saveEdit() })
        if (this.editError) {
          Text(this.editError).fontSize(12).fontColor(this.theme.dangerText).width('100%')
            .backgroundColor(this.theme.dangerBg).padding(8).borderRadius(8)
        }
        Row({ space: 8 }) {
          DeviceActionButton({ theme: this.theme, caption: '取消', action: () => this.editing = null })
          DeviceActionButton({ theme: this.theme, caption: '保存', primary: true, action: () => this.saveEdit() })
        }
        .width('100%').justifyContent(FlexAlign.End)
      }
      .width('90%').constraintSize({ maxWidth: 400 }).padding(16)
      .backgroundColor(this.theme.card).borderRadius(14).border({ width: '1px', color: this.theme.border })
    }
    .width('100%').height('100%')
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Text('uulan 远程桌面').fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.theme.textPrimary).layoutWeight(1)
          DeviceActionButton({ theme: this.theme, caption: this.scanning ? '扫描中…' : '刷新',
            available: !this.scanning, action: () => this.onRefresh() })
        }
        .width('100%')

        if (this.update.banner) this.updateBanner()
        if (this.connectError) {
          Row({ space: 8 }) {
            Text(this.connectError).fontSize(13).fontColor(this.theme.dangerText).layoutWeight(1)
            Button('关闭').height(32).fontSize(12).fontColor(this.theme.dangerText)
              .backgroundColor(this.theme.dangerBg).onClick(() => this.onConnectError(''))
          }
          .width('100%').padding(8).borderRadius(8).backgroundColor(this.theme.dangerBg)
        }

        this.presetList()
        this.manualConnection()
        this.discoveredDevices()
        this.recentDevices()
      }
      .width('100%').constraintSize({ maxWidth: 660 }).padding({ left: 14, right: 14, top: 12, bottom: 16 })
    }
    .width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto).backgroundColor(this.theme.bg)
    .bindContentCover(this.editing !== null, this.editDialog(), {
      modalTransition: ModalTransition.NONE, backgroundColor: Color.Transparent,
      onWillDismiss: (action: DismissContentCoverAction) => {
        this.editing = null;
        action.dismiss();
      }
    })
  }
}
