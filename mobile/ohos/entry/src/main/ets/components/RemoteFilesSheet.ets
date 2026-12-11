import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { LocalDownloadItem, RemoteDirListing, RemoteFileEntry, SessionInfo } from '../model/Models';
import { SessionEngine } from '../model/SessionEngine';

const TEXT: string = '#E5E9F2';
const MUTED: string = '#9AA3B5';
const ACCENT: string = '#3B82F6';
const CARD: string = '#1B2233';

enum FileSort {
  Name,
  Modified,
  Size
}

function formatSize(size: number): string {
  if (size < 1024) return size + ' B';
  if (size < 1024 * 1024) return (size / 1024).toFixed(1) + ' KB';
  if (size < 1024 * 1024 * 1024) return (size / (1024 * 1024)).toFixed(1) + ' MB';
  return (size / (1024 * 1024 * 1024)).toFixed(1) + ' GB';
}

function formatTime(time: number): string {
  return time > 0 ? new Date(time).toLocaleString() : '';
}

@Component
struct FileSheetButton {
  @Prop caption: string = '';
  @Prop available: boolean = true;
  @Prop highlighted: boolean = false;
  action: () => void = () => {};

  build() {
    Button(this.caption)
      .height(32).fontSize(12).fontColor(TEXT)
      .padding({ left: 10, right: 10 })
      .backgroundColor(this.highlighted ? ACCENT : '#27314A')
      .borderRadius(8).enabled(this.available).onClick(() => this.action())
  }
}

@Component
export struct RemoteFilesSheet {
  @Prop info: SessionInfo = new SessionInfo({});
  @Prop startPath: string = '';
  @Prop notice: string = '';
  @Prop viewportHeight: number = 0;
  @Prop keyboardInset: number = 0;
  @Prop @Watch('receivingChanged') receiving: boolean = false;
  engine: SessionEngine = SessionEngine.get();
  context?: common.UIAbilityContext;
  onClose: () => void = () => {};

  @State private localTab: boolean = false;
  @State private loading: boolean = false;
  @State private picking: boolean = false;
  @State private exporting: boolean = false;
  @State private path: string = '';
  @State private listing: RemoteDirListing = { dir: '', parent: null, entries: [], error: null };
  @State private remoteSelection: string[] = [];
  @State private localItems: LocalDownloadItem[] = [];
  @State private localSelection: string[] = [];
  @State private textDraft: string = '';
  @State private hidden: boolean = false;
  @State private sortMode: FileSort = FileSort.Name;
  @State private ascending: boolean = true;
  @State private status: string = '';
  private requestSerial: number = 0;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.refreshLocal();
    if (this.info.fileBrowse) this.loadRemote(this.startPath);
  }

  aboutToDisappear(): void {
    this.alive = false;
    ++this.requestSerial;
  }

  private async loadRemote(path: string): Promise<void> {
    const request = ++this.requestSerial;
    this.loading = true;
    this.status = '';
    try {
      const listing = await this.engine.listRemoteDir(path, this.hidden);
      if (request !== this.requestSerial) return;
      if (listing.error) {
        this.status = listing.error;
      } else {
        if (this.listing.dir !== listing.dir) this.remoteSelection = [];
        else this.remoteSelection = this.remoteSelection.filter((value: string) =>
          listing.entries.some((item: RemoteFileEntry) => item.path === value));
        this.path = listing.dir;
        this.listing = listing;
        this.engine.setRemoteFilesPath(listing.dir);
      }
    } catch (error) {
      if (request === this.requestSerial) this.status = (error as Error).message || '读取远端目录失败';
    } finally {
      if (request === this.requestSerial) this.loading = false;
    }
  }

  private refreshLocal(): void {
    try {
      this.localItems = this.engine.listLocalDownloads();
      this.localSelection = this.localSelection.filter((value: string) =>
        this.localItems.some((item: LocalDownloadItem) => item.relPath === value));
    } catch (error) {
      this.status = (error as Error).message || '无法读取下载目录';
    }
  }

  private receivingChanged(): void {
    if (!this.receiving && this.alive) this.refreshLocal();
  }

  private changeTab(local: boolean): void {
    this.localTab = local;
    this.status = '';
    if (local) this.refreshLocal();
  }

  private sortedEntries(): RemoteFileEntry[] {
    return this.listing.entries.slice().sort((a: RemoteFileEntry, b: RemoteFileEntry): number => {
      if (a.isNavigable !== b.isNavigable) return a.isNavigable ? -1 : 1;
      let compared = 0;
      if (this.sortMode === FileSort.Modified) compared = a.modifiedMs - b.modifiedMs;
      if (this.sortMode === FileSort.Size) compared = a.size - b.size;
      if (compared === 0) compared = a.name.localeCompare(b.name);
      return this.ascending ? compared : -compared;
    });
  }

  private selectPath(path: string, checked: boolean, local: boolean): void {
    const selection = (local ? this.localSelection : this.remoteSelection).filter((item: string) => item !== path);
    if (checked) selection.push(path);
    if (local) this.localSelection = selection;
    else this.remoteSelection = selection;
  }

  private async pickFiles(): Promise<void> {
    if (!this.context || this.picking) return;
    this.picking = true;
    this.status = '';
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 20;
      const uris = await new picker.DocumentViewPicker(this.context).select(options);
      if (this.alive && uris.length > 0) await this.engine.sendLocalUris(uris);
    } catch (error) {
      if (this.alive) this.status = (error as Error).message || '无法选择文件';
    } finally {
      this.picking = false;
    }
  }

  private async downloadSelected(): Promise<void> {
    try {
      if (await this.engine.downloadRemoteFiles(this.remoteSelection) && this.alive) this.remoteSelection = [];
    } catch (error) {
      if (this.alive) this.status = (error as Error).message || '下载请求失败';
    }
  }

  private async receiveClipboardFiles(): Promise<void> {
    try {
      await this.engine.pullRemoteClipboardFiles();
    } catch (error) {
      if (this.alive) this.status = (error as Error).message || '接收请求失败';
    }
  }

  private sendText(): void {
    if (!this.textDraft) return;
    this.engine.sendClipboardText(this.textDraft);
    this.textDraft = '';
  }

  private async exportSelected(): Promise<void> {
    if (!this.context || this.exporting) return;
    const items = this.localItems.filter((item: LocalDownloadItem) => this.localSelection.includes(item.relPath));
    this.exporting = true;
    this.status = '';
    try {
      const result = await this.engine.exportLocalDownloads(this.context, items);
      if (this.alive && result) this.status = result;
    } finally {
      this.exporting = false;
    }
  }

  private deleteLocal(item: LocalDownloadItem): void {
    if (this.engine.deleteLocalDownload(item)) {
      this.status = '已删除 ' + item.name;
      this.refreshLocal();
    } else {
      this.status = '删除文件失败';
    }
  }

  @Builder
  private quickActions() {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        FileSheetButton({ caption: '发送本机文件到被控端', available: !this.picking,
          action: () => { this.pickFiles(); } })
        FileSheetButton({ caption: '接收对方复制的文件', available: this.info.fileClip,
          action: () => { this.receiveClipboardFiles(); } })
      }
      .width('100%')
      if (this.info.clipboard) {
        Row({ space: 7 }) {
          TextInput({ text: this.textDraft, placeholder: '发送文本到远端剪贴板' })
            .layoutWeight(1).height(34).fontSize(12).fontColor(TEXT).backgroundColor('#141824')
            .onChange((text: string) => this.textDraft = text)
            .onSubmit(() => this.sendText())
          FileSheetButton({ caption: '发送', available: this.textDraft.length > 0, action: () => this.sendText() })
          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE })
            .backgroundColor('#27314A').fontColor('#FFFFFF').iconColor('#FFFFFF').fontSize(12)
            .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
              if (result === PasteButtonOnClickResult.SUCCESS) this.engine.pasteFromButton(result);
            })
        }
        .width('100%')
      }
    }
    .width('100%').padding(8).backgroundColor(CARD).borderRadius(12)
  }

  @Builder
  private directoryControls() {
    Row({ space: 6 }) {
      FileSheetButton({ caption: '上一级', available: this.listing.parent !== null,
        action: () => { this.loadRemote(this.listing.parent ?? ''); } })
      TextInput({ text: this.path, placeholder: '远端路径' })
        .height(32).layoutWeight(1).fontSize(12).fontColor(TEXT).backgroundColor(CARD)
        .onChange((path: string) => this.path = path)
        .onSubmit(() => { this.loadRemote(this.path); })
      FileSheetButton({ caption: '前往', action: () => { this.loadRemote(this.path); } })
    }
    .width('100%')

    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
      FileSheetButton({ caption: '名称', highlighted: this.sortMode === FileSort.Name,
        action: () => this.sortMode = FileSort.Name })
      FileSheetButton({ caption: '修改日期', highlighted: this.sortMode === FileSort.Modified,
        action: () => this.sortMode = FileSort.Modified })
      FileSheetButton({ caption: '大小', highlighted: this.sortMode === FileSort.Size,
        action: () => this.sortMode = FileSort.Size })
      FileSheetButton({ caption: this.ascending ? '升序' : '降序', action: () => this.ascending = !this.ascending })
      Row({ space: 4 }) {
        Text('隐藏文件').fontSize(11).fontColor(MUTED)
        Toggle({ type: ToggleType.Switch, isOn: this.hidden })
          .selectedColor(ACCENT)
          .onChange((on: boolean) => {
            this.hidden = on;
            this.loadRemote(this.listing.dir);
          })
      }
      .padding({ left: 6 })
    }
    .width('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%').height('100%').backgroundColor('#66000000')
        .onClick(() => this.onClose())

      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text('远程文件 · ' + (this.info.hostName || '被控端'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(TEXT).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          FileSheetButton({ caption: '刷新', action: () => {
            if (this.localTab) this.refreshLocal();
            else if (this.info.fileBrowse) this.loadRemote(this.listing.dir);
          } })
          FileSheetButton({ caption: '关闭', action: () => this.onClose() })
        }
        .width('100%')
        Row({ space: 8 }) {
          FileSheetButton({ caption: '远端文件', highlighted: !this.localTab, action: () => this.changeTab(false) })
          FileSheetButton({ caption: '本机已下载 (' + this.localItems.length + ')', highlighted: this.localTab,
            action: () => this.changeTab(true) })
        }
        .width('100%')

        if (this.status || this.notice || this.loading && !this.localTab) {
          Text(this.status || (this.loading && !this.localTab ? '正在读取目录…' : this.notice))
            .width('100%').fontSize(11).fontColor(MUTED)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Scroll() {
          Column({ space: 6 }) {
            if (this.localTab) {
              Text(this.engine.downloadDirPath()).width('100%').fontSize(11).fontColor(MUTED).copyOption(CopyOptions.LocalDevice)
              if (this.localItems.length === 0) Text('暂无已下载文件').fontSize(12).fontColor(MUTED)
              ForEach(this.localItems, (item: LocalDownloadItem) => {
                Row({ space: 7 }) {
                  Checkbox({ name: item.relPath, group: 'localFiles' })
                    .select(this.localSelection.includes(item.relPath)).selectedColor(ACCENT)
                    .onChange((checked: boolean) => this.selectPath(item.relPath, checked, true))
                  Column({ space: 3 }) {
                    Text(item.name).fontSize(13).fontColor(TEXT).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(item.relPath + ' · ' + formatSize(item.size) + ' · ' + formatTime(item.modifiedMs))
                      .fontSize(10).fontColor(MUTED).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Button('删除').height(30).fontSize(12).fontColor('#FCA5A5').backgroundColor('#27314A').borderRadius(8)
                    .enabled(!this.exporting).onClick(() => this.deleteLocal(item))
                }
                .width('100%').padding(7).backgroundColor(CARD).borderRadius(8)
              }, (item: LocalDownloadItem) => item.relPath + ':' + item.size + ':' + item.modifiedMs)
            } else {
              this.quickActions()
              if (this.info.fileBrowse) {
                this.directoryControls()
                if (!this.loading && this.listing.entries.length === 0 && !this.status) {
                  Text('此目录没有文件').fontSize(12).fontColor(MUTED)
                }
                ForEach(this.sortedEntries(), (item: RemoteFileEntry) => {
                  Row({ space: 8 }) {
                    Column({ space: 3 }) {
                      Text(item.name + (item.isNavigable ? ' ›' : '')).fontSize(13).fontColor(TEXT)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      if (item.kind === 'file' || item.modifiedMs > 0) {
                        Text((item.kind === 'file' ? formatSize(item.size) + '  ' : '') + formatTime(item.modifiedMs))
                          .fontSize(10).fontColor(MUTED)
                      }
                    }
                    .layoutWeight(1).alignItems(HorizontalAlign.Start)
                    .onClick(() => {
                      if (item.isNavigable) this.loadRemote(item.path);
                      else if (item.isDownloadable) this.selectPath(item.path, !this.remoteSelection.includes(item.path), false);
                    })
                    if (item.isDownloadable) {
                      Checkbox({ name: item.path, group: 'remoteFiles' })
                        .select(this.remoteSelection.includes(item.path)).selectedColor(ACCENT)
                        .onChange((checked: boolean) => this.selectPath(item.path, checked, false))
                    }
                  }
                  .height(46).width('100%').padding({ left: 8, right: 4 }).backgroundColor(CARD).borderRadius(8)
                }, (item: RemoteFileEntry) => item.kind + ':' + item.path + ':' + item.name + ':' + item.size + ':' + item.modifiedMs)
              } else {
                Text('此版本的被控端暂不支持目录浏览，可使用上方文件发送和接收功能。').fontSize(12).fontColor(MUTED)
              }
            }
          }
          .width('100%').alignItems(HorizontalAlign.Start)
        }
        .width('100%').layoutWeight(1).scrollBar(BarState.Auto)

        if (this.localTab && this.localSelection.length > 0) {
          FileSheetButton({ caption: '导出到文件管理 (' + this.localSelection.length + ')',
            available: !this.exporting, highlighted: true, action: () => { this.exportSelected(); } })
        } else if (!this.localTab && this.remoteSelection.length > 0) {
          FileSheetButton({ caption: '下载所选 (' + this.remoteSelection.length + ')',
            available: !this.loading, highlighted: true, action: () => { this.downloadSelected(); } })
        }
      }
      .width('92%').constraintSize({ maxWidth: 540 })
      .height(this.keyboardInset > 0 ? Math.max(140, (this.viewportHeight - this.keyboardInset) * 0.95) : '86%')
      .translate({ y: -this.keyboardInset / 2 }).padding(12)
      .backgroundColor('#F2141824').borderRadius(16).border({ width: '1px', color: '#26FFFFFF' })
      .hitTestBehavior(HitTestMode.Default)
    }
    .width('100%').height('100%')
  }
}
