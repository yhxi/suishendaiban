import { NativeTone } from './NativeStyle';
import { Todo } from '../sync/Cloud';
import { TaskTemplate, TaskTemplateEntry } from '../sync/TaskTemplates';
import { dateKey, fromDateKey } from './TaskViews';

@Component
export struct TaskTemplatePanel {
  @Prop templates: TaskTemplate[] = [];
  @Prop tasks: Todo[] = [];
  @Prop selectedId: string = '';
  @State private saving: boolean = false;
  @State private name: string = '';
  @State private query: string = '';
  @State private taskIds: string[] = [];
  @State private dueDate: string = '';
  @State private pickerOpen: boolean = false;
  @State private error: string = '';
  onClose: () => void = () => {};
  onSelect: (id: string) => void = (_id: string) => {};
  onSave: (name: string, ids: string[]) => string = (_name: string, _ids: string[]) => '';
  onApply: (id: string, due: string | null) => void = (_id: string, _due: string | null) => {};

  private visibleTasks(): Todo[] {
    const term = this.query.trim().toLowerCase();
    return term ? this.tasks.filter((task: Todo) => task.title.toLowerCase().includes(term)) : this.tasks;
  }

  private currentTemplate(): TaskTemplate {
    return this.templates.find((item: TaskTemplate) => item.id === this.selectedId) ??
      { id: '', name: '', entries: [] };
  }

  private openTemplate(id: string): void {
    this.error = '';
    this.dueDate = '';
    this.pickerOpen = false;
    this.onSelect(id);
  }

  private back(): void {
    if (this.selectedId) {
      this.onSelect('');
      this.error = '';
    } else {
      this.onClose();
    }
  }

  private save(): void {
    try {
      const id = this.onSave(this.name, this.taskIds);
      this.name = '';
      this.query = '';
      this.taskIds = [];
      this.saving = false;
      this.openTemplate(id);
    } catch (error) {
      this.error = this.message(error as Error, '模板未能保存，请重试。');
    }
  }

  private apply(): void {
    try {
      this.onApply(this.selectedId, this.dueDate || null);
    } catch (error) {
      this.error = this.message(error as Error, '待办未能保存，请重试。');
    }
  }

  private message(error: Error, fallback: string): string {
    return /[\u4e00-\u9fff]/.test(error.message) ? error.message : fallback;
  }

  @Builder
  private templateList() {
    List({ space: 6 }) {
      ForEach(this.templates, (template: TaskTemplate) => {
        ListItem() {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 8 }) {
              Text(template.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
                .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(template.entries.length.toString() + ' 项').fontSize(12).fontColor(NativeTone.secondary)
              Text('›').fontSize(19).fontColor(NativeTone.secondary).accessibilityLevel('no')
            }.width('100%').padding({ left: 13, right: 13, top: 11, bottom: 11 })
          }.width('100%').padding(0).borderRadius(12).backgroundColor(NativeTone.surface)
            .accessibilityText(template.name + '，' + template.entries.length.toString() + ' 项待办')
            .onClick(() => { this.openTemplate(template.id); })
        }
      }, (template: TaskTemplate) => template.id)
    }.width('100%').layoutWeight(1)
  }

  @Builder
  private templateDetail(template: TaskTemplate) {
    Scroll() {
      Column({ space: 12 }) {
        Column({ space: 6 }) {
          Text(template.name).fontSize(21).fontWeight(FontWeight.Bold).fontColor(NativeTone.onAction).width('100%')
          Text('待办预览').fontSize(12).fontColor(NativeTone.inverseSecondary).width('100%')
        }.width('100%').padding(13).backgroundColor(NativeTone.action)
        ForEach(template.entries, (entry: TaskTemplateEntry, index: number) => {
          Row({ space: 9 }) {
            Blank().width(6).height(6).borderRadius(3).backgroundColor(NativeTone.accent).margin({ top: 7 })
            Column({ space: 4 }) {
              Text(entry.title).fontSize(15).fontColor(NativeTone.ink).width('100%')
              if (entry.priority > 0 || entry.notes) {
                Text((entry.priority === 2 ? '紧急' : entry.priority === 1 ? '重要' : '') +
                  (entry.priority > 0 && entry.notes ? ' · ' : '') + entry.notes)
                  .fontSize(12).fontColor(NativeTone.secondary).width('100%')
              }
            }.layoutWeight(1)
          }.alignItems(VerticalAlign.Top).width('100%').padding({ left: 13, right: 13, bottom: 10 })
        }, (_entry: TaskTemplateEntry, index: number) => index.toString())
      }.width('100%').backgroundColor(NativeTone.surface).borderRadius(13).clip(true)
    }.width('100%').layoutWeight(1).align(Alignment.Top)
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('统一到期日').fontSize(13).fontColor(NativeTone.secondary).layoutWeight(1)
        Button(this.dueDate || '不设置', { type: ButtonType.Normal }).height(34)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.pickerOpen = !this.pickerOpen; })
        if (this.dueDate) {
          Button('清除', { type: ButtonType.Normal }).height(34).fontColor(NativeTone.secondary).backgroundColor(NativeTone.surface)
            .onClick(() => { this.dueDate = ''; this.pickerOpen = false; })
        }
      }.width('100%')
      if (this.pickerOpen) {
        DatePicker({ selected: fromDateKey(this.dueDate || dateKey(new Date())) }).height(132)
          .onDateChange((date: Date) => { this.dueDate = dateKey(date); })
        Button('选定日期', { type: ButtonType.Normal }).height(34).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
          .onClick(() => { this.dueDate = this.dueDate || dateKey(new Date()); this.pickerOpen = false; })
      }
      Button('添加 ' + template.entries.length.toString() + ' 条待办', { type: ButtonType.Normal })
        .width('100%').height(46).borderRadius(11).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(template.entries.length > 0)
        .onClick(() => { this.apply(); })
    }.width('100%').padding(9).backgroundColor(NativeTone.surface).borderRadius(12)
  }

  @Builder
  private saveForm() {
    TextInput({ placeholder: '模板名称', text: this.name }).maxLength(80).height(43).backgroundColor(NativeTone.surface)
      .accessibilityText('模板名称').onChange((value: string) => { this.name = value; this.error = ''; })
    TextInput({ placeholder: '搜索已有待办', text: this.query }).height(39).backgroundColor(NativeTone.surface)
      .accessibilityText('搜索已有待办').onChange((value: string) => { this.query = value; })
    if (!this.visibleTasks().length) {
      Text(this.tasks.length ? '没有匹配的待办。' : '添加待办后，就可以在这里保存为模板。')
        .fontSize(13).fontColor(NativeTone.secondary).width('100%').layoutWeight(1).padding(8)
    } else {
      List({ space: 5 }) {
        ForEach(this.visibleTasks(), (task: Todo) => {
          ListItem() {
            Row({ space: 8 }) {
              Checkbox({ name: task.id }).select(this.taskIds.includes(task.id)).selectedColor(NativeTone.action)
                .accessibilityText('选择 ' + task.title)
                .onChange((selected: boolean) => {
                  if (selected === this.taskIds.includes(task.id)) { return; }
                  this.taskIds = selected ? this.taskIds.concat(task.id) : this.taskIds.filter((id: string) => id !== task.id);
                  this.error = '';
                })
              Text(task.title).fontSize(15).fontColor(NativeTone.ink).layoutWeight(1)
              if (task.completedAt) { Text('已完成').fontSize(11).fontColor(NativeTone.secondary) }
            }.width('100%').padding({ left: 5, right: 12, top: 5, bottom: 5 }).backgroundColor(NativeTone.surface).borderRadius(9)
          }
        }, (task: Todo) => task.id + ':' + task.updatedAt)
      }.width('100%').layoutWeight(1)
    }
    Button('保存模板 · 已选 ' + this.taskIds.length.toString() + ' 项', { type: ButtonType.Normal })
      .width('100%').height(46).borderRadius(11).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
      .enabled(!!this.name.trim() && this.taskIds.length > 0).onClick(() => { this.save(); })
  }

  build() {
    Column({ space: 9 }) {
      Row({ space: 8 }) {
        Text('待办模板').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
        Button('返回', { type: ButtonType.Normal }).height(36).borderRadius(9).fontColor(NativeTone.accent)
          .backgroundColor(NativeTone.quiet).onClick(() => { this.back(); })
      }.width('100%')
      if (this.selectedId) {
        this.templateDetail(this.currentTemplate())
      } else {
        Row({ space: 6 }) {
          Button('使用模板', { type: ButtonType.Normal }).layoutWeight(1).height(37).borderRadius(9).fontColor(NativeTone.accent)
            .backgroundColor(this.saving ? NativeTone.surface : NativeTone.selected).onClick(() => { this.saving = false; this.error = ''; })
          Button('保存自己的模板', { type: ButtonType.Normal }).layoutWeight(1).height(37).borderRadius(9).fontColor(NativeTone.accent)
            .backgroundColor(this.saving ? NativeTone.selected : NativeTone.surface).onClick(() => { this.saving = true; this.error = ''; })
        }.width('100%')
        if (this.saving) { this.saveForm() }
        else { this.templateList() }
      }
      if (this.error) {
        Text(this.error).fontSize(13).fontColor(NativeTone.danger).width('100%')
      }
    }.width('100%').height('100%')
  }
}
