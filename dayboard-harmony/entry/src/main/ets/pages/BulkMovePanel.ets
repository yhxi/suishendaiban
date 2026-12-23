import { NativeTone } from './NativeStyle';
import { Todo, TodoList } from '../sync/Cloud';

@Component
export struct BulkMovePanel {
  @Prop tasks: Todo[] = [];
  @Prop lists: TodoList[] = [];
  @Prop destination: string = '';
  @State private selected: string[] = [];
  @State private query: string = '';
  @State private onlyUncategorized: boolean = false;
  @State private error: string = '';
  onMove: (ids: string[]) => string = (_: string[]) => '';
  onClose: () => void = () => {};

  private name(listId?: string | null): string {
    return this.lists.find((list: TodoList) => list.id === listId)?.name ?? '未分类';
  }

  private candidates(): Todo[] {
    const keyword = this.query.trim().toLowerCase();
    return this.tasks.filter((task: Todo) => task.listId !== this.destination &&
      (!this.onlyUncategorized || !task.listId) && (!keyword || task.title.toLowerCase().includes(keyword)));
  }

  private toggle(id: string): void {
    this.selected = this.selected.includes(id) ? this.selected.filter((value: string) => value !== id) : this.selected.concat(id);
    this.error = '';
  }

  private selectVisible(): void {
    const visible = this.candidates().map((task: Todo) => task.id);
    this.selected = Array.from(new Set<string>(this.selected.concat(visible)));
    this.error = '';
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('批量加入').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
        Button('取消', { type: ButtonType.Normal }).height(38).borderRadius(9)
          .backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent).onClick(() => { this.onClose(); });
      }.width('100%')
      Row({ space: 8 }) {
        Text('移入「' + this.name(this.destination) + '」').fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(NativeTone.ink).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('已选 ' + this.selected.length.toString() + ' 项').fontSize(13).fontColor(NativeTone.secondary)
      }.width('100%')
      TextInput({ text: this.query, placeholder: '搜索待办标题' }).height(40).borderRadius(10)
        .backgroundColor(NativeTone.surface).onChange((value: string) => { this.query = value; });
      Row({ space: 6 }) {
        Button('全部', { type: ButtonType.Normal }).height(32).fontSize(12).borderRadius(8)
          .backgroundColor(this.onlyUncategorized ? NativeTone.quiet : NativeTone.action)
          .fontColor(this.onlyUncategorized ? NativeTone.accent : NativeTone.onAction).onClick(() => { this.onlyUncategorized = false; });
        Button('未分类', { type: ButtonType.Normal }).height(32).fontSize(12).borderRadius(8)
          .backgroundColor(this.onlyUncategorized ? NativeTone.action : NativeTone.quiet)
          .fontColor(this.onlyUncategorized ? NativeTone.onAction : NativeTone.accent).onClick(() => { this.onlyUncategorized = true; });
        Blank().layoutWeight(1)
        Button('全选当前结果', { type: ButtonType.Normal }).height(32).fontSize(12).borderRadius(8)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(this.candidates().length > 0)
          .onClick(() => { this.selectVisible(); });
      }.width('100%')
      List({ space: 6 }) {
        if (!this.candidates().length) {
          ListItem() {
            Text(this.query.trim() ? '没有找到匹配的待办' : '没有可移入的待办').fontSize(14).fontColor(NativeTone.secondary)
              .padding(14).width('100%').borderRadius(10).backgroundColor(NativeTone.surface)
          }
        } else {
          Repeat<Todo>(this.candidates()).each((entry: RepeatItem<Todo>) => {
            ListItem() {
              Row({ space: 10 }) {
                Checkbox({ name: entry.item.id }).select(this.selected.includes(entry.item.id)).selectedColor(NativeTone.action)
                  .width(22).height(22).accessibilityText('选择 ' + entry.item.title)
                  .onChange((checked: boolean) => { if (checked !== this.selected.includes(entry.item.id)) { this.toggle(entry.item.id); } });
                Column({ space: 4 }) {
                  Text(entry.item.title).fontSize(15).fontColor(NativeTone.ink).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(this.name(entry.item.listId) + (entry.item.completedAt ? ' · 已完成' : ''))
                    .fontSize(12).fontColor(NativeTone.secondary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick(() => { this.toggle(entry.item.id); })
              }.width('100%').padding(10).borderRadius(10)
                .backgroundColor(this.selected.includes(entry.item.id) ? NativeTone.selected : NativeTone.surface)
            }
          }).key((task: Todo) => task.id).virtualScroll()
        }
      }.width('100%').layoutWeight(1)
      if (this.error) { Text(this.error).fontSize(13).fontColor(NativeTone.danger).width('100%') }
      Button(this.selected.length ? '移入 ' + this.selected.length.toString() + ' 项' : '移入所选待办', { type: ButtonType.Normal })
        .height(44).width('100%').borderRadius(10).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(this.selected.length > 0)
        .onClick(() => {
          this.error = this.onMove(this.selected);
          if (this.error) {
            const available = new Set<string>(this.tasks.filter((task: Todo) => task.listId !== this.destination)
              .map((task: Todo) => task.id));
            this.selected = this.selected.filter((id: string) => available.has(id));
          }
        });
    }.width('100%').layoutWeight(1)
  }
}
