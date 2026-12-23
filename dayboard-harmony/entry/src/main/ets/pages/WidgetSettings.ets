import { NativeTone } from './NativeStyle';
import { common } from '@kit.AbilityKit';
import { TodoCard } from '../widget/TodoCard';
import { TodoWidget, WidgetOptions } from '../widget/TodoWidget';

@Component
export struct WidgetSettings {
  @State private options: WidgetOptions = { countOnly: false, showOverdue: true, showEmptyMessage: false };
  @State private rows: number = 2;
  @State private emptyPreview: boolean = false;
  @State private saving: boolean = false;
  @State private error: string = '';
  @State private refreshNeeded: boolean = false;
  private examples: string[] = ['确认本周安排', '整理会议记录', '给家人打电话', '准备明日清单'];

  aboutToAppear(): void {
    this.options = TodoWidget.options(this.getUIContext().getHostContext() as common.UIAbilityContext);
  }

  private async change(field: string, value: boolean): Promise<void> {
    if (this.saving) { return; }
    const next: WidgetOptions = {
      countOnly: field === 'countOnly' ? value : this.options.countOnly,
      showOverdue: field === 'showOverdue' ? value : this.options.showOverdue,
      showEmptyMessage: field === 'showEmptyMessage' ? value : this.options.showEmptyMessage
    };
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.saving = true;
    this.error = '';
    try {
      const updated = TodoWidget.saveOptions(context, next);
      this.options = next;
      this.refreshNeeded = !await updated;
    } catch (_) {
      this.error = '未能保存，请重试。';
    } finally {
      this.saving = false;
    }
  }

  private async retryRefresh(): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    try {
      this.refreshNeeded = !await TodoWidget.refreshForms(this.getUIContext().getHostContext() as common.UIAbilityContext);
    } finally { this.saving = false; }
  }

  @Builder
  private option(title: string, detail: string, field: string, selected: boolean) {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
        Text(detail).fontSize(12).fontColor(NativeTone.secondary)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: selected }).selectedColor(NativeTone.action)
        .accessibilityText(title).enabled(!this.saving)
        .onChange((on: boolean) => { if (on !== selected) { this.change(field, on); } })
    }.width('100%').padding({ top: 9, bottom: 9 })
  }

  build() {
    Scroll() {
      Column({ space: 13 }) {
        Column({ space: 10 }) {
          Row({ space: 7 }) {
            ForEach([2, 3, 4], (rows: number) => {
              Button(rows === 2 ? '2×2' : rows === 3 ? '2×4' : '4×4', { type: ButtonType.Normal })
                .layoutWeight(1).height(32).borderRadius(8).fontSize(13)
                .fontColor(this.rows === rows ? NativeTone.onAction : NativeTone.calendarInk)
                .backgroundColor(this.rows === rows ? NativeTone.calendarSolid : NativeTone.calendarFill).onClick(() => { this.rows = rows; });
            }, (rows: number) => rows.toString())
          }.width('100%')
          Column() {
            TodoCard({ rows: this.rows, total: this.emptyPreview ? 0 : 5, countOnly: this.options.countOnly,
              lines: this.emptyPreview || this.options.countOnly ? '' : this.examples.slice(0, this.rows).join('\n'),
              extra: this.emptyPreview || this.options.countOnly ? 0 : 5 - this.rows,
              overdue: this.emptyPreview || !this.options.showOverdue ? 0 : 1,
              emptyLabel: this.options.showEmptyMessage ? '今天没有待办' : '打开应用查看' })
          }.width(this.rows === 2 ? 150 : '100%').constraintSize({ maxWidth: 320 })
            .height(this.rows === 4 ? 300 : 150).borderRadius(18).clip(true)
          Row() {
            Text('示例预览').fontSize(12).fontColor(NativeTone.secondary).layoutWeight(1)
            Button(this.emptyPreview ? '查看有待办时' : '查看空卡片', { type: ButtonType.Normal }).height(30)
              .fontSize(12).fontColor(NativeTone.calendarInk).backgroundColor(NativeTone.calendarFill)
              .onClick(() => { this.emptyPreview = !this.emptyPreview; });
          }.width('100%')
        }.width('100%').padding(12).borderRadius(12).backgroundColor(NativeTone.surface)
        Column() {
          this.option('仅显示数量', '在负一屏隐藏待办标题', 'countOnly', this.options.countOnly)
          Divider().color(NativeTone.border)
          this.option('显示逾期提示', '显示逾期待办数量和快捷入口', 'showOverdue', this.options.showOverdue)
          Divider().color(NativeTone.border)
          this.option('空卡片显示「今天没有待办」', '关闭后显示「打开应用查看」', 'showEmptyMessage', this.options.showEmptyMessage)
          if (this.refreshNeeded) {
            Text('设置已保存，部分卡片仍待更新。').fontSize(13).fontColor(NativeTone.danger).width('100%')
            Button('重试更新卡片', { type: ButtonType.Normal }).enabled(!this.saving)
              .onClick(() => { this.retryRefresh(); })
          }
          if (this.error) { Text(this.error).fontSize(13).fontColor(NativeTone.danger).width('100%') }
        }.width('100%').padding(12).borderRadius(12).backgroundColor(NativeTone.surface)
      }.width('100%').padding({ bottom: 12 })
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }
}
