import { TransferDirection, TransferItem } from '../model/Models';

@Component
export struct TransferBar {
  @Prop items: TransferItem[] = [];
  @Prop viewportWidth: number = 0;
  onCancel: (dir: TransferDirection) => void = () => {};

  private barWidth(): number {
    return Math.min(420, this.viewportWidth * 0.54);
  }

  build() {
    Column({ space: 6 }) {
      ForEach(this.items, (item: TransferItem) => {
        Row({ space: 8 }) {
          Text(item.dir === 'send' ? '上传' : '下载')
            .fontSize(11).fontColor('#93C5FD')
          Column({ space: 3 }) {
            Text(item.title).fontSize(12).fontColor('#E5E9F2')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (item.detail) {
              Text(item.detail).fontSize(10).fontColor('#9AA3B5')
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (item.fraction !== null) {
              Progress({ value: item.fraction * 100, total: 100, type: ProgressType.Linear })
                .width('100%').color('#3B82F6').backgroundColor('#27314A').style({ strokeWidth: 3 })
            }
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(item.cancelling ? '取消中' : '取消')
            .height(26).fontSize(11).fontColor('#E5E9F2').backgroundColor('#27314A')
            .focusable(false).enabled(!item.cancelling)
            .onClick(() => this.onCancel(item.dir))
        }
        .width('100%')
      }, (item: TransferItem) => item.dir + '|' + item.title + '|' + item.detail + '|' + item.fraction + '|' + item.cancelling)
    }
    .width(this.barWidth())
    .padding({ left: 10, right: 8, top: 6, bottom: 6 })
    .backgroundColor('#E6141824').border({ width: '1px', color: '#33FFFFFF' }).borderRadius(14)
    .position({ x: (this.viewportWidth - this.barWidth()) / 2, y: 8 })
  }
}
