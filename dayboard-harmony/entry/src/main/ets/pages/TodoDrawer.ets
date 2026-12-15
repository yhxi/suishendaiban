@Component
export struct TodoDrawer {
  @Prop selected: string = '全部';
  @Prop allCount: number = 0;
  @Prop todayCount: number = 0;
  @Prop overdueCount: number = 0;
  @Prop importantCount: number = 0;
  onSelect: (value: string) => void = (_: string) => {};
  onClose: () => void = () => {};

  @Builder
  private category(label: string, symbol: string, count: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Text(symbol).fontSize(18).fontColor(this.selected === label ? '#22614E' : '#526F60')
          .width(24).textAlign(TextAlign.Center)
        Text(label).fontSize(16).fontColor('#17392D')
          .fontWeight(this.selected === label ? FontWeight.Medium : FontWeight.Regular)
          .layoutWeight(1)
        Text(count.toString()).fontSize(13).fontColor('#365549')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(20).backgroundColor(this.selected === label ? '#F7FAF3' : '#EAF1E9')
      }.width('100%').padding({ left: 11, right: 11, top: 9, bottom: 9 })
    }.width('100%').constraintSize({ minHeight: 52 })
      .borderRadius(12).backgroundColor(this.selected === label ? '#DBEDDF' : '#F8FAF4')
      .accessibilityText(label + '，' + count.toString() + ' 项未完成' + (this.selected === label ? '，已选中' : ''))
      .onClick(() => this.onSelect(label))
  }

  build() {
    Scroll() {
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text('待办单').fontSize(24).fontColor('#17392D').layoutWeight(1)
          Button('×', { type: ButtonType.Circle }).width(48).height(48).fontSize(23)
            .backgroundColor('#EAF1E9').fontColor('#21614E')
            .accessibilityText('关闭待办单').onClick(() => this.onClose())
        }.width('100%').margin({ bottom: 14 })
        this.category('全部', '≡', this.allCount)
        this.category('今天', '◷', this.todayCount)
        this.category('逾期', '!', this.overdueCount)
        this.category('重要', '☆', this.importantCount)
      }.width('100%').padding({ left: 16, right: 16, top: 18, bottom: 24 })
    }.width('100%').height('100%').align(Alignment.TopStart)
      .backgroundColor('#F8FAF4').borderRadius({ topRight: 22, bottomRight: 22 }).clip(true)
      .scrollBar(BarState.Auto)
  }
}
