interface LaunchParams {
  quickTodo: boolean;
  overdueTodo: boolean;
}
interface LaunchAction {
  action: string;
  abilityName: string;
  params: LaunchParams;
}
const storage = new LocalStorage();
const INK = '#152638';
const MUTED = '#506579';
const ACCENT = '#345A80';

@Entry(storage)
@Component
struct Today {
  @LocalStorageProp('lines') private lines: string = '';
  @LocalStorageProp('extra') private extra: number = 0;
  @LocalStorageProp('overdue') private overdue: number = 0;
  @LocalStorageProp('rows') private rows: number = 3;


  private launch(quick: boolean, overdue: boolean = false): void {
    const action: LaunchAction = {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { quickTodo: quick, overdueTodo: overdue }
    };
    postCardAction(this, action);
  }

  build() {
    Column({ space: this.rows === 4 ? 10 : 4 }) {
      Row() {
        Text('今日待办').fontSize(this.rows === 4 ? 22 : 17).fontWeight(FontWeight.Bold)
          .fontColor(INK).layoutWeight(1).maxLines(1).onClick(() => this.launch(false));
        Text('＋').fontSize(this.rows === 4 ? 24 : 20).fontWeight(FontWeight.Medium).fontColor(ACCENT)
          .width(this.rows === 4 ? 36 : 30).height(this.rows === 4 ? 36 : 28)
          .textAlign(TextAlign.Center).backgroundColor('#F4F9FD').borderRadius(10)
          .accessibilityText('新建待办').onClick(() => this.launch(true));
      }.width('100%')
      Divider().color('#CFDEEC').strokeWidth(1)
      Column({ space: this.rows === 4 ? 3 : 0 }) {
        if (this.lines) {
          ForEach(this.lines.split('\n'), (line: string) => {
            Row({ space: 7 }) {
              Text('•').fontSize(13).fontColor(ACCENT).width(8).textAlign(TextAlign.Center)
              Text(line.startsWith('• ') ? line.slice(2) : line).fontSize(this.rows === 4 ? 16 : 13)
                .fontColor(INK).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').height(this.rows === 4 ? 33 : this.rows === 3 ? 19 : 22)
              .onClick(() => this.launch(false));
          }, (line: string, index: number) => index.toString() + line)
        } else {
          Text('打开应用查看').fontSize(this.rows === 4 ? 15 : 13).fontColor(MUTED)
            .margin({ top: 3 }).maxLines(1).onClick(() => this.launch(false));
        }
      }.layoutWeight(1).width('100%').alignItems(HorizontalAlign.Start)
      if (this.overdue > 0 || this.extra > 0) {
        Row({ space: 8 }) {
          if (this.overdue > 0) {
            Text('逾期 ' + this.overdue.toString()).fontSize(11).fontColor('#8E4338').maxLines(1)
              .onClick(() => this.launch(false, true));
          }
          if (this.extra > 0) {
            Text('另有 ' + this.extra.toString() + ' 项').fontSize(11).fontColor(MUTED)
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .onClick(() => this.launch(false));
          }
        }.width('100%')
      }
    }.padding({ left: this.rows === 4 ? 20 : 13, right: this.rows === 4 ? 20 : 13,
      top: this.rows === 4 ? 18 : 10, bottom: this.rows === 4 ? 17 : 10 })
      .width('100%').height('100%').alignItems(HorizontalAlign.Start).backgroundColor('#E6F0F9')
      .linearGradient({ angle: 155, colors: [['#ECF5FC', 0], ['#E6F0F9', 0.54], ['#DBEAF6', 1]] })
  }
}
