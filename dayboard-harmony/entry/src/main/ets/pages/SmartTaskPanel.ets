import { NativeTone } from './NativeStyle';
import { dateKey, fromDateKey } from './TaskViews';
import { organizeTaskDrafts, SmartDraftDefaults, SmartTaskDraft, usableReminder } from './SmartTaskDrafts';

@Observed
class EditableTaskDraft {
  key: string;
  title: string;
  dueDate: string | null;
  notes: string;
  priority: number;
  reminderTime: string;

  constructor(key: string, draft: SmartTaskDraft) {
    this.key = key;
    this.title = draft.title;
    this.dueDate = draft.dueDate;
    this.notes = draft.notes;
    this.priority = draft.priority;
    this.reminderTime = draft.reminderTime ?? '';
  }
}

@Component
struct SmartDraftCard {
  @ObjectLink draft: EditableTaskDraft;
  @State private calendarOpen: boolean = false;
  @State private reminderOpen: boolean = false;
  onRemove: () => void = () => {};

  build() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        TextInput({ text: this.draft.title, placeholder: '待办标题' }).height(42)
          .layoutWeight(1).maxLength(160).accessibilityText('待办标题')
          .onChange((value: string) => { this.draft.title = value; })
        Button('移除', { type: ButtonType.Normal }).height(34).fontSize(13)
          .fontColor(NativeTone.secondary).backgroundColor(NativeTone.subduedSurface).onClick(() => { this.onRemove(); })
      }.width('100%')
      Row({ space: 6 }) {
        Button(this.draft.dueDate ?? '选择到期日', { type: ButtonType.Normal }).height(34).fontSize(13)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).accessibilityText('到期日 ' + (this.draft.dueDate ?? '未设置'))
          .onClick(() => { this.calendarOpen = !this.calendarOpen; })
        if (this.draft.dueDate) {
          Button('清除日期', { type: ButtonType.Normal }).height(34).fontSize(12)
            .fontColor(NativeTone.secondary).backgroundColor(NativeTone.surface).onClick(() => {
              this.draft.dueDate = null;
              this.draft.reminderTime = '';
              this.calendarOpen = false;
            })
        }
        Blank()
        Button(this.draft.priority === 2 ? '紧急' : this.draft.priority === 1 ? '重要' : '普通', { type: ButtonType.Normal })
          .height(34).fontSize(13).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
          .onClick(() => { this.draft.priority = (this.draft.priority + 1) % 3; })
      }.width('100%')
      if (this.calendarOpen) {
        DatePicker({ selected: this.draft.dueDate ? fromDateKey(this.draft.dueDate) : new Date() })
          .onDateChange((date: Date) => { this.draft.dueDate = dateKey(date); })
        Button('确认日期', { type: ButtonType.Normal }).height(34).fontSize(13)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => {
            this.draft.dueDate = this.draft.dueDate ?? dateKey(new Date());
            this.calendarOpen = false;
          })
      }
      if (this.draft.dueDate) {
        Row({ space: 8 }) {
          Button(this.draft.reminderTime ? '提醒 ' + this.draft.reminderTime : '设置提醒', { type: ButtonType.Normal })
            .height(33).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .onClick(() => { this.reminderOpen = !this.reminderOpen; })
          if (this.draft.reminderTime) {
            Button('取消提醒', { type: ButtonType.Normal }).height(33).fontSize(12).fontColor(NativeTone.secondary)
              .backgroundColor(NativeTone.subduedSurface).onClick(() => { this.draft.reminderTime = ''; this.reminderOpen = false; })
          }
        }.width('100%')
        if (this.reminderOpen) {
          TextInput({ text: this.draft.reminderTime, placeholder: '24小时制，如15:00' }).maxLength(5).height(40).width('100%')
            .onChange((value: string) => { this.draft.reminderTime = value.trim(); })
        }
      }
      TextArea({ text: this.draft.notes, placeholder: '备注（可选）' }).height(62).width('100%')
        .maxLength(1000).fontSize(14).accessibilityText('待办备注')
        .onChange((value: string) => { this.draft.notes = value; })
    }.width('100%').padding(10).borderRadius(12).backgroundColor(NativeTone.surface)
  }
}

@Component
export struct SmartTaskPanel {
  @Prop initialText: string = '';
  @Prop initialDate: string = '';
  @Prop initialNotes: string = '';
  @Prop initialPriority: number = 0;
  @Prop showScheduleHint: boolean = false;
  @State private transcript: string = '';
  @State private draftSource: string = '';
  @State private drafts: EditableTaskDraft[] = [];
  @State private error: string = '';
  private draftTimer: number = -1;
  private generation: number = 0;
  onClose: () => void = () => {};
  onSave: (drafts: SmartTaskDraft[]) => string = () => '';

  aboutToAppear(): void {
    this.transcript = this.initialText;
    this.generateDrafts();
  }

  aboutToDisappear(): void { clearTimeout(this.draftTimer); }

  private changeTranscript(value: string): void {
    if (value === this.transcript) { return; }
    this.transcript = value;
    this.error = '';
    clearTimeout(this.draftTimer);
    this.draftTimer = setTimeout(() => { this.generateDrafts(); }, 650);
  }

  private generateDrafts(): void {
    const source = this.transcript;
    const prefix = (++this.generation).toString() + '-';
    const defaults: SmartDraftDefaults = {
      dueDate: this.initialDate || null, notes: this.initialNotes, priority: this.initialPriority
    };
    this.drafts = organizeTaskDrafts(source, new Date(), defaults).map((draft: SmartTaskDraft, index: number) =>
      new EditableTaskDraft(prefix + index.toString(), draft));
    this.draftSource = source;
  }

  private confirm(): void {
    if (!this.drafts.length || this.draftSource !== this.transcript) { return; }
    const drafts = this.drafts.map((draft: EditableTaskDraft): SmartTaskDraft => ({
      title: draft.title.trim(), dueDate: draft.dueDate, notes: draft.notes.trim(), priority: draft.priority, reminderTime: draft.reminderTime || undefined
    }));
    if (drafts.some((draft: SmartTaskDraft) => !draft.title || draft.title.length > 160 || draft.notes.length > 1000)) {
      this.error = '请检查草稿。标题须为 1–160 个字符，备注最多 1000 个字符。';
      return;
    }
    if (drafts.some((draft: SmartTaskDraft) => !!draft.reminderTime && !usableReminder(draft.dueDate, draft.reminderTime))) {
      this.error = '提醒时间须为有效的未来时间；可调整日期或取消提醒。';
      return;
    }
    this.error = this.onSave(drafts);
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text('智能整理').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
        Button('返回', { type: ButtonType.Normal }).height(36).borderRadius(9)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.onClose(); })
      }.width('100%')
      Scroll() {
        Column({ space: 10 }) {
          Text('原始听写').fontSize(14).fontWeight(FontWeight.Medium).width('100%')
          TextArea({ text: this.transcript, placeholder: '用小艺输入法听写，或在这里输入。' })
            .width('100%').height(108).maxLength(3000).fontSize(15).accessibilityText('原始听写')
            .onChange((value: string) => { this.changeTranscript(value); })
          if (this.draftSource !== this.transcript) {
            Text('正在整理…').fontSize(13).fontColor(NativeTone.secondary).width('100%')
          } else if (this.drafts.length > 0) {
            Text('待办草稿 · ' + this.drafts.length.toString() + ' 项').fontSize(14).fontWeight(FontWeight.Medium).width('100%')
            ForEach(this.drafts, (draft: EditableTaskDraft) => {
              SmartDraftCard({ draft: draft, onRemove: () => {
                this.drafts = this.drafts.filter((item: EditableTaskDraft) => item.key !== draft.key);
              } })
            }, (draft: EditableTaskDraft) => draft.key)
          }
        }.width('100%')
      }.width('100%').layoutWeight(1).align(Alignment.Top)
      if (this.error) {
        Text(this.error).fontSize(13).fontColor(NativeTone.danger).width('100%')
      }
      if (this.showScheduleHint) {
        Text('重复设置需在保存后逐条确认，智能识别的提醒可在草稿中核对。').fontSize(12).fontColor(NativeTone.secondary).width('100%')
      }
      Button('确认保存', { type: ButtonType.Normal }).width('100%').height(46).borderRadius(12)
        .backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(this.drafts.length > 0 && this.draftSource === this.transcript)
        .onClick(() => { this.confirm(); })
    }.width('100%').height('100%')
  }
}
