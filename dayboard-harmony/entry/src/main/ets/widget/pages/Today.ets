interface LaunchParams {
  quickTodo: boolean;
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

  private launch(quick: boolean): void {
    const action: LaunchAction = {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { quickTodo: quick }
    };
    postCardAction(this, action);
  }
  build() {
    Column({ space: 5 }) {
      Row() {
        Text('今日待办').fontSize(16).fontColor('#193A32').layoutWeight(1).onClick(() => this.launch(false));
        Text('＋').fontSize(22).fontColor('#193A32').width(42).height(32)
          .textAlign(TextAlign.Center).onClick(() => this.launch(true));
      }.width('100%')
      Text(this.lines || '打开随身待办查看今日任务').fontSize(13).lineHeight(20)
        .fontColor('#34564D').width('100%').maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).onClick(() => this.launch(false));
    }.padding({ left: 14, right: 9, top: 9, bottom: 9 })
      .width('100%').height('100%').alignItems(HorizontalAlign.Start).backgroundColor('#EAF4EC')
  }
}
