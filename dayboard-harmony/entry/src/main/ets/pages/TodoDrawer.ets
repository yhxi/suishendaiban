import { Todo, TodoList } from '../sync/Cloud';
import { TagSummary } from './TaskViews';

@Component
export struct TodoDrawer {
  @Prop selected: string = '全部';
  @Prop lists: TodoList[] = [];
  @Prop tasks: Todo[] = [];
  @Prop listSupport: boolean = false;
  @Prop tagsSupport: boolean = false;
  @Prop tagRows: TagSummary[] = [];
  @State private editing: boolean = false;
  @State private deleting: boolean = false;
  @State private draftId: string = '';
  @State private draft: string = '';
  @State private error: string = '';
  @State private busy: boolean = false;
  onChangeList: (id: string, name: string, removing: boolean) => Promise<string> =
    (_: string, _name: string, _removing: boolean) => Promise.resolve('无法连接云端。');
  @Prop allCount: number = 0;
  @Prop todayCount: number = 0;
  @Prop overdueCount: number = 0;
  @Prop importantCount: number = 0;
  onSelect: (value: string) => void = (_: string) => {};
  onClose: () => void = () => {};
  onJournal: () => void = () => {};
  onTemplates: () => void = () => {};

  @Builder
  private category(label: string, symbol: string, count: number, key: string = label) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Text(symbol).fontSize(18).fontColor(this.selected === key ? '#22614E' : '#526F60')
          .width(24).textAlign(TextAlign.Center)
        Text(label).fontSize(16).fontColor('#17392D')
          .fontWeight(this.selected === key ? FontWeight.Medium : FontWeight.Regular)
          .layoutWeight(1)
        Text(count.toString()).fontSize(13).fontColor('#365549')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(20).backgroundColor(this.selected === key ? '#F7FAF3' : '#EAF1E9')
      }.width('100%').padding({ left: 11, right: 11, top: 9, bottom: 9 })
    }.width('100%').constraintSize({ minHeight: 52 })
      .borderRadius(12).backgroundColor(this.selected === key ? '#DBEDDF' : '#F8FAF4')
      .accessibilityText(label + '，' + count.toString() + ' 项未完成' + (this.selected === key ? '，已选中' : ''))
      .onClick(() => this.onSelect(key))
  }

  private begin(id: string, name: string): void {
    if (this.busy) { return; }
    this.editing = true;
    this.deleting = false;
    this.draftId = id;
    this.draft = name;
    this.error = '';
  }

  private async commit(): Promise<void> {
    if (this.busy || (!this.deleting && !this.draft.trim())) { return; }
    this.busy = true;
    try {
      this.error = await this.onChangeList(this.draftId, this.draft, this.deleting);
      if (!this.error) { this.editing = false; this.deleting = false; }
    } finally { this.busy = false; }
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
        Button('待办模板  ›', { type: ButtonType.Normal }).width('100%').height(43).fontSize(15)
          .fontColor('#21614E').backgroundColor('#EAF1E9').borderRadius(10).onClick(() => { this.onTemplates(); })
        Button('随记  ›', { type: ButtonType.Normal }).width('100%').height(43).fontSize(15)
          .fontColor('#21614E').backgroundColor('#EAF1E9').borderRadius(10)
          .onClick(() => { this.onJournal(); })
        if (this.listSupport) {
          Row() {
            Text('自定义清单').fontSize(15).fontColor('#526F60').layoutWeight(1)
            Button('＋ 新建', { type: ButtonType.Normal }).height(34).fontSize(12)
              .fontColor('#21614E').backgroundColor('#EAF1E9').enabled(!this.busy)
              .onClick(() => { this.begin('', ''); })
          }.width('100%').margin({ top: 14 })
          this.category('未分类', '○', this.tasks.filter((task: Todo) => !task.completedAt && !task.listId).length, '未分类')
          ForEach(this.lists, (list: TodoList) => {
            Row({ space: 4 }) {
              Column() {
                this.category(list.name, '▤', this.tasks.filter((task: Todo) =>
                  !task.completedAt && task.listId === list.id).length, 'list:' + list.id)
              }.layoutWeight(1)
              Button('⋯', { type: ButtonType.Normal }).width(36).height(44).padding(0)
                .fontColor('#21614E').backgroundColor('#EAF1E9').enabled(!this.busy)
                .accessibilityText('管理 ' + list.name)
                .onClick(() => { this.begin(list.id, list.name); })
            }.width('100%')
          }, (list: TodoList) => list.id)
          if (this.editing) {
            Column({ space: 7 }) {
              if (this.deleting) {
                Text('删除清单？待办会移到「未分类」，不会删除。').fontSize(13).fontColor('#9A3C2A')
              } else {
                TextInput({ placeholder: '清单名称', text: this.draft }).maxLength(40).height(38)
                  .enabled(!this.busy).onChange((value: string) => { this.draft = value; })
                  .onSubmit(() => { this.commit(); })
              }
              Row({ space: 4 }) {
                Button(this.deleting ? '确认删除' : '保存', { type: ButtonType.Normal }).height(34).fontSize(11)
                  .backgroundColor(this.deleting ? '#A23F32' : '#21614E').enabled(!this.busy)
                  .onClick(() => { this.commit(); })
                if (this.draftId && !this.deleting) {
                  Button('删除', { type: ButtonType.Normal }).height(34).fontSize(11)
                    .backgroundColor('#EAF1E9').fontColor('#9A3C2A').enabled(!this.busy)
                    .onClick(() => { this.deleting = true; })
                }
                Button('取消', { type: ButtonType.Normal }).height(34).fontSize(11)
                  .backgroundColor('#EAF1E9').fontColor('#21614E').enabled(!this.busy)
                  .onClick(() => { this.editing = false; this.deleting = false; })
              }.width('100%')
              if (this.error) { Text(this.error).fontSize(12).fontColor('#9A3C2A').width('100%') }
            }.width('100%').padding(8).backgroundColor('#FFFFFF').borderRadius(10)
          }
        }
        if (this.tagsSupport && this.tagRows.length > 0) {
          Text('标签').fontSize(15).fontColor('#526F60').width('100%').margin({ top: 14 })
          ForEach(this.tagRows, (tag: TagSummary) => {
            this.category(tag.name, '#', tag.pending, 'tag:' + tag.name)
          }, (tag: TagSummary) => tag.name.toLowerCase())
        }
      }.width('100%').padding({ left: 16, right: 16, top: 18, bottom: 24 })
    }.width('100%').height('100%').align(Alignment.TopStart)
      .backgroundColor('#F8FAF4').borderRadius({ topRight: 22, bottomRight: 22 }).clip(true)
      .scrollBar(BarState.Auto)
  }
}
