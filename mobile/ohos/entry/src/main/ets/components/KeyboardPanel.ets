import { Keys } from '../model/Keys';
import { RemoteComboItem } from '../model/UulanClient';

interface PanelKey {
  label: string;
  code: number;
}

const MODIFIER_CODES: number[] = [Keys.CTRL, Keys.ALT, Keys.SHIFT, Keys.WIN];
const EDIT_KEYS: PanelKey[] = [
  { label: 'Esc', code: Keys.ESC }, { label: 'Tab', code: Keys.TAB },
  { label: '⌫', code: Keys.BACKSPACE }, { label: 'Del', code: Keys.DELETE },
  { label: '↩', code: Keys.ENTER }, { label: '←', code: Keys.LEFT },
  { label: '↑', code: Keys.UP }, { label: '↓', code: Keys.DOWN },
  { label: '→', code: Keys.RIGHT }, { label: 'Home', code: Keys.HOME },
  { label: 'End', code: Keys.END }, { label: 'PgUp', code: Keys.PAGE_UP },
  { label: 'PgDn', code: Keys.PAGE_DOWN }
];

@Component
export struct KeyboardPanel {
  @Prop hostOs: number = 0;
  @Prop combos: RemoteComboItem[] = [];
  @Link modifiers: number;
  onModifier: (code: number, down: boolean) => void = () => {};
  onCombo: (codes: number[]) => void = () => {};
  onText: (text: string) => void = () => {};
  onPhysicalKey: (event: KeyEvent) => boolean = () => false;
  @State private showFunctions: boolean = false;
  @State private showShortcuts: boolean = true;
  @State private instantMode: boolean = true;
  @State private draft: string = '';
  @State private previewActive: boolean = false;
  private clearingDraft: boolean = false;

  aboutToDisappear(): void {
    for (let index = 0; index < MODIFIER_CODES.length; ++index) {
      if ((this.modifiers & (1 << index)) !== 0) this.onModifier(MODIFIER_CODES[index], false);
    }
    this.modifiers = 0;
  }

  private dispatchCommitted(raw: string): void {
    const normalized = raw.replace(/\r\n?/g, '\n');
    if (normalized.length === 0) return;
    const lines = normalized.split('\n');
    for (let i = 0; i < lines.length; ++i) {
      if (lines[i].length > 0) this.onText(lines[i]);
      if (i < lines.length - 1) this.onCombo([Keys.ENTER]);
    }
  }

  private clearDraft(): void {
    if (this.draft.length === 0) return;
    this.clearingDraft = true;
    this.draft = '';
    this.previewActive = false;
  }

  private submit(event?: SubmitEvent): void {
    if (this.instantMode) {
      event?.keepEditableState();
      if (this.draft.length > 0) {
        const text = this.draft;
        this.clearDraft();
        this.dispatchCommitted(text);
      }
      this.onCombo([Keys.ENTER]);
      return;
    }
    if (this.draft.length === 0) return;
    const text = this.draft;
    this.clearDraft();
    this.dispatchCommitted(text);
  }

  private toggleInstantMode(): void {
    this.instantMode = !this.instantMode;
    if (this.instantMode && this.draft.length > 0 && !this.previewActive) {
      const text = this.draft;
      this.clearDraft();
      this.dispatchCommitted(text);
    }
  }

  private toggleModifier(index: number): void {
    const mask = 1 << index;
    const down = (this.modifiers & mask) === 0;
    this.modifiers ^= mask;
    this.onModifier(MODIFIER_CODES[index], down);
  }

  @Builder
  private modifier(label: string, index: number) {
    Button(label)
      .height(30)
      .fontSize(12)
      .fontColor('#E5E9F2')
      .padding({ left: 9, right: 9 })
      .backgroundColor((this.modifiers & (1 << index)) !== 0 ? '#3B82F6' : '#27314A')
      .borderRadius(8)
      .focusable(false)
      .onClick(() => this.toggleModifier(index))
  }

  @Builder
  private shortcut(label: string, codes: number[]) {
    Button(label)
      .height(30)
      .fontSize(12)
      .fontColor('#E5E9F2')
      .padding({ left: 9, right: 9 })
      .backgroundColor('#27314A')
      .borderRadius(8)
      .focusable(false)
      .onClick(() => this.onCombo(codes))
  }

  build() {
    Column({ space: 6 }) {
      Scroll() {
        Row({ space: 6 }) {
          this.modifier('Ctrl', 0)
          this.modifier('Alt', 1)
          this.modifier('Shift', 2)
          this.modifier(this.hostOs === 0 ? '⌘' : 'Win', 3)
          ForEach(EDIT_KEYS, (item: PanelKey) => {
            this.shortcut(item.label, [item.code])
          }, (item: PanelKey) => item.label)
        }
      }
      .width('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)

      Row({ space: 6 }) {
        Button('Fn')
          .height(30)
          .fontSize(12)
          .fontColor('#E5E9F2')
          .backgroundColor(this.showFunctions ? '#3B82F6' : '#27314A')
          .borderRadius(8)
          .focusable(false)
          .onClick(() => {
            this.showFunctions = !this.showFunctions;
            this.showShortcuts = true;
          })
        Button(this.showShortcuts ? '收起' : '快捷键')
          .height(30)
          .fontSize(12)
          .fontColor('#E5E9F2')
          .backgroundColor('#27314A')
          .borderRadius(8)
          .focusable(false)
          .onClick(() => this.showShortcuts = !this.showShortcuts)

        if (this.showShortcuts) {
          Scroll() {
            Row({ space: 6 }) {
              if (this.showFunctions) {
                ForEach(Keys.FUNCTION_KEYS, (code: number, index: number) => {
                  this.shortcut('F' + (index + 1), [code])
                }, (code: number) => code.toString())
              } else {
                ForEach(this.combos, (item: RemoteComboItem) => {
                  this.shortcut(item.keys.length > 0 ? item.label + ' ' + item.keys : item.label, item.scancodes)
                }, (item: RemoteComboItem) => item.index.toString())
              }
            }
          }
          .layoutWeight(1)
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')

      Row({ space: 6 }) {
        Button(this.instantMode ? '直输' : '草稿')
          .height(36)
          .fontSize(12)
          .fontColor('#FFFFFF')
          .padding({ left: 9, right: 9 })
          .backgroundColor(this.instantMode ? '#2563EB' : '#27314A')
          .borderRadius(8)
          .focusable(false)
          .onClick(() => this.toggleInstantMode())

        TextInput({
          text: this.draft,
          placeholder: this.instantMode ? '直输中：打字即传 · 回车发 Enter' : '输入文字后发送'
        })
          .layoutWeight(1)
          .height(36)
          .backgroundColor('#141824')
          .fontColor('#F3F5FA')
          .placeholderColor('#667085')
          .borderRadius(8)
          .enableAutoFill(false)
          .enterKeyType(this.instantMode ? EnterKeyType.NEW_LINE : EnterKeyType.Send)
          .onWillInsert((value: InsertValue): boolean => {
            if (!this.instantMode || this.draft.length > 0 || this.previewActive || value.insertValue.length === 0) {
              return true;
            }
            this.dispatchCommitted(value.insertValue);
            return false;
          })
          .onChange((value: string, preview?: PreviewText) => {
            const hasPreview = preview !== undefined && preview.value.length > 0;
            this.previewActive = hasPreview;
            if (this.clearingDraft) {
              this.clearingDraft = false;
              if (value.length === 0) {
                this.draft = '';
                return;
              }
            }
            if (this.instantMode && !hasPreview && value.length > 0) {
              this.draft = value;
              this.dispatchCommitted(value);
              Promise.resolve().then(() => {
                if (this.instantMode && !this.previewActive && this.draft === value) {
                  this.clearingDraft = true;
                  this.draft = '';
                }
              });
              return;
            }
            this.draft = value;
          })
          .onSubmit((_enterKey: EnterKeyType, event: SubmitEvent) => this.submit(event))
          .onWillDelete((value: DeleteValue): boolean => {
            if (this.draft.length !== 0 || this.previewActive || value.direction !== TextDeleteDirection.BACKWARD) {
              return true;
            }
            this.onCombo([Keys.BACKSPACE]);
            return false;
          })
          .onKeyPreIme((event: KeyEvent): boolean => {
            if (event.keySource === KeySource.Keyboard && event.deviceId >= 0) return this.onPhysicalKey(event);
            if (event.type === KeyType.Down && Keys.forOhosKeyCode(event.keyCode) === Keys.BACKSPACE &&
              this.draft.length === 0 && !this.previewActive) {
              this.onCombo([Keys.BACKSPACE]);
              return true;
            }
            return false;
          })

        if (this.draft.length === 0 && !this.previewActive) {
          this.shortcut('⌫', [Keys.BACKSPACE])
        }
        if (!this.instantMode || this.draft.length > 0) {
          Button('发送')
            .height(36)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor('#3B82F6')
            .borderRadius(8)
            .focusable(false)
            .enabled(this.draft.length > 0)
            .onClick(() => {
              if (this.draft.length === 0) return;
              const text = this.draft;
              this.clearDraft();
              this.dispatchCommitted(text);
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(8)
    .backgroundColor('#EC141824')
    .borderWidth({ top: '1px' })
    .borderColor('#26FFFFFF')
  }
}
