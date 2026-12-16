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
@Entry(storage)
@Component
struct Today {
  @LocalStorageProp('lines') private lines: string = '';
  @LocalStorageProp('extra') private extra: number = 0;

  @LocalStorageProp('overdue') private overdue: number = 0;

  private launch(quick: boolean, overdue: boolean = false): void {
    const action: LaunchAction = {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { quickTodo: quick, overdueTodo: overdue }
    };
    postCardAction(this, action);
  }
  build() {
    Column({ space: 5 }) {
      Row() {
        Text('今日待办').fontSize(16).fontColor('#193A32').layoutWeight(1).onClick(() => this.launch(false));
        if (this.overdue > 0) {
          Text('逾期 ' + this.overdue.toString()).fontSize(11).fontColor('#8D382E').margin({ right: 3 })
            .onClick(() => this.launch(false, true));
        }
        if (this.extra > 0) {
          Text('+' + this.extra.toString()).fontSize(11).fontColor('#34564D')
            .margin({ right: 3 }).onClick(() => this.launch(false));
        }
        Text('＋').fontSize(22).fontColor('#193A32').width(42).height(32)
          .textAlign(TextAlign.Center).onClick(() => this.launch(true));
      }.width('100%')
      if (this.lines) {
        ForEach(this.lines.split('\n'), (line: string) => {
          Text(line).fontSize(13).lineHeight(19).fontColor('#34564D').width('100%').maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).onClick(() => this.launch(false));
        }, (line: string, index: number) => index.toString() + line)
      } else {
        Text('打开应用查看').fontSize(13).fontColor('#34564D').width('100%').maxLines(2)
          .onClick(() => this.launch(false));
      }
    }.padding({ left: 14, right: 9, top: 9, bottom: 9 })
      .width('100%').height('100%').alignItems(HorizontalAlign.Start).backgroundColor('#EAF4EC')
  }
}
