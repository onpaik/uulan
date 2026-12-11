import { pasteboard } from '@kit.BasicServicesKit';

export class ClipboardSync {
  private lastRemoteText: string = '';
  private pendingWrite: Promise<void> = Promise.resolve();
  private revision: number = 0;

  applyRemoteText(text: string): void {
    this.lastRemoteText = text;
    const revision = this.revision;
    this.pendingWrite = this.pendingWrite.then(() => {
      if (revision !== this.revision) return;
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      return pasteboard.getSystemPasteboard().setData(data);
    }).catch(() => {});
  }

  async readAfterPasteButton(result: PasteButtonOnClickResult, force: boolean = false): Promise<string | null> {
    if (result !== PasteButtonOnClickResult.SUCCESS) return null;
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText();
      return text && (force || text !== this.lastRemoteText) ? text : null;
    } catch (_error) {
      return null;
    }
  }

  reset(): void {
    this.lastRemoteText = '';
    ++this.revision;
  }
}
