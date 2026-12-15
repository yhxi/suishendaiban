import { util } from '@kit.ArkTS';
import { Cloud, loadSession, saveSession, clearSession, LOGIN_REQUIRED, Snapshot, Todo, TaskFields } from '../sync/Cloud';
import { UpdatePanel } from './UpdatePanel';
import { CalendarDay, calendarWeeks, compareTasks, dateKey, dayTitle, dueLabel, fromDateKey,
  isOverdue, matchingTasks, monthTitle, moveMonth } from './TaskViews';

@Entry
@Component
struct Index {
  @State private tasks: Todo[] = [];
  @State private page: string = '清单';
  @State private filter: string = '全部';
  @State private query: string = '';
  @State private today: string = dateKey(new Date());
  @State private selectedDay: string = dateKey(new Date());
  @State private editorOpen: boolean = false;
  @State private editorTitle: string = '';
  @State private editorNotes: string = '';
  @State private editorPriority: number = 0;
  @State private editorDate: string = '';
  @State private showDatePicker: boolean = false;
  @State private editorError: string = '';
  @State private username: string = '';
  @State private password: string = '';
  @State private signedIn: boolean = false;
  @State private settingsOpen: boolean = false;
  @State private updatesOpen: boolean = false;
  @State private busy: boolean = false;
  @State private refreshing: boolean = false;
  @State private ready: boolean = false;
  @State private message: string = '';
  private cloud: Cloud | null = null;
  private clock: number = -1;
  private draftId: string = '';
  private draftKey: string = '';
  private original: Todo | null = null;
  private loading: Promise<void> | null = null;

  async aboutToAppear(): Promise<void> {
    const session = await loadSession();
    if (session) {
      this.cloud = new Cloud(session.token);
      this.username = session.username;
      this.signedIn = true;
      await this.refresh();
    } else {
      this.settingsOpen = true;
    }
  }

  onPageShow(): void {
    this.today = dateKey(new Date());
    if (this.clock < 0) {
      this.clock = setInterval(() => {
        this.today = dateKey(new Date());
        this.refresh();
      }, 15000);
    }
    this.refresh();
  }

  onPageHide(): void {
    clearInterval(this.clock);
    this.clock = -1;
  }

  private apply(cloud: Cloud, snapshot: Snapshot): void {
    if (!Array.isArray(snapshot.tasks) || !Number.isInteger(snapshot.revision)) {
      throw new Error('服务器数据格式有误。');
    }
    this.tasks = snapshot.tasks;
    this.ready = true;
    cloud.seen(snapshot.revision).catch(() => {});
  }

  private failed(error: Error): void {
    this.message = /[\u4e00-\u9fff]/.test(error.message)
      ? error.message : '暂时无法连接同步服务，请检查网络后重试。';
    if (error.message === LOGIN_REQUIRED) {
      this.resetAccount();
      clearSession().catch(() => {});
    }
  }

  private async readTasks(cloud: Cloud): Promise<void> {
    const snapshot = await cloud.tasks();
    if (this.cloud === cloud) {
      this.apply(cloud, snapshot);
    }
  }

  private async refresh(manual: boolean = false): Promise<void> {
    const cloud = this.cloud;
    try {
      if (!cloud || this.busy) {
        return;
      }
      if (!this.loading) {
        this.loading = this.readTasks(cloud).finally(() => { this.loading = null; });
      }
      await this.loading;
    } catch (error) {
      if (this.cloud === cloud && (error as Error).message === LOGIN_REQUIRED) {
        this.failed(error as Error);
      } else if (manual) {
        this.getUIContext().getPromptAction().showToast({ message: '无法刷新，请检查网络后重试。' });
      }
    } finally {
      if (manual) {
        this.refreshing = false;
      }
    }
  }

  private async connect(register: boolean): Promise<void> {
    const name = this.username.trim().toLowerCase();
    if (this.busy) {
      return;
    }
    if (!/^[a-z0-9_.-]{3,32}$/.test(name) || this.password.length < 10) {
      this.message = '请输入随身待办用户名和至少 10 位的密码。';
      return;
    }
    this.busy = true;
    try {
      const session = await new Cloud().signIn(name, this.password, register);
      const cloud = new Cloud(session.token);
      await saveSession(session);
      this.cloud = cloud;
      this.signedIn = true;
      this.username = session.username;
      this.password = '';
      this.settingsOpen = false;
      await this.readTasks(cloud);
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
    } finally {
      this.busy = false;
    }
  }

  private resetAccount(): void {
    this.cloud = null;
    this.signedIn = false;
    this.ready = false;
    this.tasks = [];
    this.editorOpen = false;
    this.query = '';
    this.filter = '全部';
    this.page = '清单';
    this.draftId = '';
    this.draftKey = '';
    this.original = null;
    this.settingsOpen = true;
  }

  private async disconnect(): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await clearSession();
      this.resetAccount();
      this.message = '';
      await cloud.signOut().catch(() => {});
    } catch (_) {
      this.message = '无法清除本机登录状态，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private openEditor(task: Todo | null): void {
    this.original = task;
    this.editorTitle = task?.title ?? '';
    this.editorNotes = task?.notes ?? '';
    this.editorPriority = task?.priority ?? 0;
    this.editorDate = task ? task.dueDate ?? '' : this.page === '日历' ? this.selectedDay : '';
    this.showDatePicker = false;
    this.editorError = '';
    this.editorOpen = true;
  }

  private async saveTask(): Promise<void> {
    const cloud = this.cloud;
    const title = this.editorTitle.trim();
    if (!cloud || this.busy) {
      return;
    }
    if (!title) {
      this.editorError = '请输入待办标题。';
      return;
    }
    const fields: TaskFields = {
      title: title, dueDate: this.editorDate || null, notes: this.editorNotes.trim(), priority: this.editorPriority
    };
    const original = this.original;
    this.busy = true;
    try {
      await this.loading?.catch(() => {});
      if (this.cloud !== cloud) { return; }
      let snapshot: Snapshot;
      if (original) {
        const changes: TaskFields = {};
        if (original.title !== fields.title) { changes.title = fields.title; }
        if (original.dueDate !== fields.dueDate) { changes.dueDate = fields.dueDate; }
        if ((original.notes ?? '') !== fields.notes) { changes.notes = fields.notes; }
        if (original.priority !== fields.priority) { changes.priority = fields.priority; }
        if (Object.keys(changes).length === 0) {
          this.editorOpen = false;
          return;
        }
        snapshot = await cloud.edit(original.id, changes);
      } else {
        const key = JSON.stringify(fields);
        if (key !== this.draftKey || !this.draftId) {
          this.draftId = util.generateRandomUUID();
          this.draftKey = key;
        }
        snapshot = await cloud.add(this.draftId, fields);
        this.draftId = '';
        this.draftKey = '';
        if (this.page === '清单') {
          this.filter = '全部';
          this.query = '';
        }
      }
      this.editorOpen = false;
      this.apply(cloud, snapshot);
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
      this.editorError = this.message;
    } finally {
      this.busy = false;
    }
  }

  private async setDone(task: Todo): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.loading?.catch(() => {});
      if (this.cloud !== cloud) { return; }
      this.apply(cloud, await cloud.toggle(task.id, task.completedAt === null));
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
      if (this.signedIn) {
        this.getUIContext().getPromptAction().showToast({ message: this.message });
      }
    } finally {
      this.busy = false;
    }
  }

  private countsFor(day: string): number {
    return this.tasks.filter((task: Todo) => task.dueDate === day && !task.completedAt).length;
  }

  private completedToday(): number {
    return this.tasks.filter((task: Todo) => task.completedAt &&
      dateKey(new Date(task.completedAt)) === this.today).length;
  }

  private todayPercent(): number {
    const due = this.tasks.filter((task: Todo) => task.dueDate === this.today);
    return due.length ? Math.round(due.filter((task: Todo) => !!task.completedAt).length * 100 / due.length) : 0;
  }

  private visibleTasks(): Todo[] {
    const tasks = this.page === '日历'
      ? this.tasks.filter((task: Todo) => task.dueDate === this.selectedDay)
      : matchingTasks(this.tasks, this.filter, this.query, this.today);
    return tasks.sort((first: Todo, second: Todo) => Number(!!first.completedAt) - Number(!!second.completedAt) ||
      compareTasks(first, second));
  }

  private selectDay(day: CalendarDay): void {
    this.selectedDay = day.date;
  }

  @Builder
  private todaySummary() {
    Column({ space: 14 }) {
      Row({ space: 14 }) {
        Column({ space: 5 }) {
          Text(dayTitle(this.today) + ' · 周' + '日一二三四五六'.charAt(fromDateKey(this.today).getDay()))
            .fontSize(13).fontColor('#D3E5D5')
          Row({ space: 7 }) {
            Text(this.countsFor(this.today).toString()).fontSize(45)
              .fontWeight(FontWeight.Medium).fontColor('#F7F9ED')
            Text('项今日到期未完成').fontSize(13).fontColor('#E1ECDD').padding({ bottom: 8 })
          }.alignItems(VerticalAlign.Bottom)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Stack({ alignContent: Alignment.Center }) {
          Progress({ value: this.todayPercent(), total: 100, type: ProgressType.Ring })
            .width(67).height(67).color('#E7B970').backgroundColor('#3D6253').style({ strokeWidth: 5 })
          Text(this.todayPercent().toString() + '%').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#FFF3DE')
        }.accessibilityText('今日到期任务完成率 ' + this.todayPercent().toString() + '%')
      }.width('100%')
      Divider().color('#3D6253')
      Row() {
        Text('今日已完成 ' + this.completedToday().toString() + ' 项').fontSize(13).fontColor('#D3E5D5').layoutWeight(1)
        Text('查看今日 ›').fontSize(13).fontColor('#FFEAC5')
      }.width('100%')
    }.padding({ left: 18, right: 18, top: 16, bottom: 14 }).width('100%').borderRadius(19)
      .backgroundColor('#214839').onClick(() => { this.filter = '今天'; this.query = ''; })
  }

  @Builder
  private filters() {
    Scroll() {
      Row({ space: 7 }) {
        ForEach(['全部', '今天', '待完成', '逾期', '紧急', '已完成'], (label: string) => {
          Button(label, { type: ButtonType.Normal }).height(36).borderRadius(10)
            .fontSize(13).padding({ left: 11, right: 11 })
            .fontColor(this.filter === label ? '#FFFFFF' : '#365549')
            .backgroundColor(this.filter === label ? '#21614E' : '#E9EFE8')
            .onClick(() => { this.filter = label; })
        }, (label: string) => label)
      }.padding({ top: 2, bottom: 3 })
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
  }

  @Builder
  private taskRow(task: Todo) {
    Row({ space: 2 }) {
      Checkbox({ name: task.id }).select(!!task.completedAt).selectedColor('#21614E')
        .width(25).height(25).margin({ left: 11, right: 8 }).enabled(!this.busy)
        .accessibilityText(task.completedAt ? '重新打开 ' + task.title : '完成 ' + task.title)
        .onChange((checked: boolean) => {
          if (checked !== !!task.completedAt) { this.setDone(task); }
        })
      Column({ space: 5 }) {
        Row({ space: 6 }) {
          if (task.priority > 0 && !task.completedAt) {
            Text(task.priority === 2 ? '紧急' : '重要').fontSize(10).fontWeight(FontWeight.Medium)
              .fontColor(task.priority === 2 ? '#9A3C2A' : '#765124')
              .backgroundColor(task.priority === 2 ? '#F8E6DF' : '#F4EBDA')
              .borderRadius(5).padding({ left: 5, right: 5, top: 2, bottom: 2 })
          }
          Text(task.title).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor(task.completedAt ? '#64776D' : '#17392D').layoutWeight(1).maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .decoration({ type: task.completedAt ? TextDecorationType.LineThrough : TextDecorationType.None })
          Text('›').fontSize(22).fontColor('#658073')
        }.width('100%')
        if (task.dueDate) {
          Text(dueLabel(task, this.today)).fontSize(12)
            .fontColor(isOverdue(task, this.today) ? '#9A3C2A' : '#526F60')
        }
        if (task.notes) {
          Text(task.notes).fontSize(13).fontColor('#526F60').maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        .padding({ top: 12, bottom: 12, right: 13 })
        .onClick(() => { this.openEditor(task); })
    }.width('100%').constraintSize({ minHeight: 60 }).borderRadius(12).backgroundColor('#FFFFFF')
  }

  @Builder
  private calendar() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text(monthTitle(this.selectedDay)).fontSize(19).fontWeight(FontWeight.Medium).fontColor('#17392D')
          .layoutWeight(1)
        Button('‹', { type: ButtonType.Normal }).width(38).height(39).fontSize(23)
          .fontColor('#21614E').backgroundColor('#EAF1E9').borderRadius(10).accessibilityText('上个月')
          .onClick(() => { this.selectedDay = moveMonth(this.selectedDay, -1); })
        Button('今天', { type: ButtonType.Normal }).height(39).fontSize(12)
          .fontColor('#21614E').backgroundColor('#EAF1E9').borderRadius(10)
          .onClick(() => { this.selectedDay = this.today; })
        Button('›', { type: ButtonType.Normal }).width(38).height(39).fontSize(23)
          .fontColor('#21614E').backgroundColor('#EAF1E9').borderRadius(10).accessibilityText('下个月')
          .onClick(() => { this.selectedDay = moveMonth(this.selectedDay, 1); })
      }.width('100%')
      Row() {
        ForEach(['一', '二', '三', '四', '五', '六', '日'], (label: string) => {
          Text(label).fontSize(12).fontColor('#526F60').textAlign(TextAlign.Center).layoutWeight(1)
        }, (label: string) => label)
      }.width('100%')
      ForEach(calendarWeeks(this.selectedDay), (week: CalendarDay[]) => {
        Row() {
          ForEach(week, (day: CalendarDay) => {
            Column({ space: 3 }) {
              Text(day.number.toString()).fontSize(14).fontWeight(day.date === this.today ? FontWeight.Bold : FontWeight.Regular)
                .fontColor(day.date === this.selectedDay ? '#FFFFFF' : day.thisMonth ? '#17392D' : '#849289')
              Blank().width(4).height(4).borderRadius(2)
                .backgroundColor(day.date === this.selectedDay ? '#F5CC82' : '#A26C27')
                .opacity(this.countsFor(day.date) ? 1 : 0)
            }.justifyContent(FlexAlign.Center).height(39).layoutWeight(1).borderRadius(8)
              .backgroundColor(day.date === this.selectedDay ? '#21614E' : day.date === this.today ? '#E7F0E5' : '#FFFFFF')
              .accessibilityText(dayTitle(day.date) + '，' + this.countsFor(day.date).toString() + ' 项待完成')
              .onClick(() => { this.selectDay(day); })
          }, (day: CalendarDay) => day.date)
        }.width('100%')
      }, (week: CalendarDay[]) => week[0].date)
    }.width('100%').padding(12).borderRadius(16).backgroundColor('#FFFFFF')
  }

  @Builder
  private workList() {
    Refresh({ refreshing: $$this.refreshing }) {
      List({ space: 8 }) {
        if (this.page === '日历') {
          ListItem() { this.calendar() }
        } else {
          ListItem() { this.todaySummary() }
          ListItem() {
            TextInput({ placeholder: '搜索标题和备注', text: this.query })
              .height(43).width('100%').borderRadius(11).backgroundColor('#FFFFFF')
              .onChange((value: string) => { this.query = value; })
          }
          ListItem() { this.filters() }
        }
        ListItem() {
          Row() {
            Text(this.page === '日历' ? dayTitle(this.selectedDay) + '到期' : this.filter === '全部' ? '全部待办' : this.filter)
              .fontSize(18).fontWeight(FontWeight.Medium).fontColor('#17392D').layoutWeight(1)
            Text(this.visibleTasks().length.toString() + ' 项').fontSize(13).fontColor('#526F60')
          }.width('100%').padding({ top: 8, bottom: 3 })
        }
        if (this.visibleTasks().length === 0) {
          ListItem() {
            Text(this.ready ? '这里暂无待办' : '下拉从云端加载待办')
              .fontSize(14).fontColor('#526F60').width('100%').padding(14)
              .backgroundColor('#FFFFFF').borderRadius(12)
          }
        } else {
          ForEach(this.visibleTasks(), (task: Todo) => {
            ListItem() { this.taskRow(task) }
          }, (task: Todo) => task.id + ':' + task.updatedAt)
        }
      }.width('100%').height('100%').scrollBar(BarState.Auto)
    }.width('100%').layoutWeight(1).onRefreshing(() => { this.refresh(true); })
  }

  @Builder
  private account() {
    Column({ space: 12 }) {
      if (this.signedIn) {
        Text(this.username).fontSize(21).fontWeight(FontWeight.Medium).width('100%')
        Button('检查版本更新', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .backgroundColor('#EAF1E9').fontColor('#21614E').onClick(() => { this.updatesOpen = true; })
        Button('退出登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .backgroundColor('#21614E').enabled(!this.busy).onClick(() => { this.disconnect(); })
      } else {
        Text('登录随身待办').fontSize(22).fontWeight(FontWeight.Medium).width('100%')
        Text('使用 Windows 上的同一个账号').fontSize(13).fontColor('#526F60').width('100%')
        TextInput({ placeholder: '用户名', text: this.username }).maxLength(32).height(44)
          .enabled(!this.busy).onChange((text: string) => { this.username = text; })
        TextInput({ placeholder: '密码', text: this.password }).type(InputType.Password).maxLength(128).height(44)
          .enabled(!this.busy).onChange((text: string) => { this.password = text; })
          .onSubmit(() => { this.connect(false); })
        if (this.message) {
          Text(this.message).fontSize(13).fontColor('#9A3C2A').width('100%')
        }
        Button('登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .backgroundColor('#21614E').enabled(!this.busy).onClick(() => { this.connect(false); })
        Button('注册账号', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .fontColor('#21614E').backgroundColor('#EAF1E9')
          .enabled(!this.busy).onClick(() => { this.connect(true); })
        Button('检查版本更新', { type: ButtonType.Normal }).fontColor('#21614E').backgroundColor('#FFFFFF')
          .onClick(() => { this.updatesOpen = true; })
      }
    }.width('100%').padding(16).backgroundColor('#FFFFFF').borderRadius(15)
  }

  @Builder
  private editor() {
    Row({ space: 8 }) {
      Text(this.original ? '编辑待办' : '新待办').fontSize(27).fontWeight(FontWeight.Bold)
        .fontColor('#17392D').layoutWeight(1)
      Button('取消', { type: ButtonType.Normal }).borderRadius(9).backgroundColor('#EAF1E9').fontColor('#21614E')
        .enabled(!this.busy).onClick(() => { this.editorOpen = false; })
    }.width('100%')
    Scroll() {
      Column({ space: 12 }) {
        Text('标题').fontSize(13).fontColor('#526F60').width('100%')
        TextInput({ placeholder: '写下要做的事', text: this.editorTitle }).maxLength(160).height(46)
          .onChange((value: string) => { this.editorTitle = value; })
        Text('备注').fontSize(13).fontColor('#526F60').width('100%')
        TextArea({ placeholder: '补充细节', text: this.editorNotes }).maxLength(1000).height(90)
          .onChange((value: string) => { this.editorNotes = value; })
        Text('优先级').fontSize(13).fontColor('#526F60').width('100%')
        Row({ space: 7 }) {
          ForEach(['普通', '重要', '紧急'], (label: string, index: number) => {
            Button(label, { type: ButtonType.Normal }).layoutWeight(1).height(38).borderRadius(9)
              .fontColor(this.editorPriority === index ? '#FFFFFF' : '#21614E')
              .backgroundColor(this.editorPriority === index ? '#21614E' : '#EAF1E9')
              .onClick(() => { this.editorPriority = index; })
          }, (label: string) => label)
        }.width('100%')
        Row({ space: 8 }) {
          Text('到期日期').fontSize(13).fontColor('#526F60').layoutWeight(1)
          Button(this.editorDate || '选择日期', { type: ButtonType.Normal }).height(36).borderRadius(9)
            .fontColor('#21614E').backgroundColor('#EAF1E9')
            .onClick(() => {
              if (!this.showDatePicker && !this.editorDate) { this.editorDate = this.today; }
              this.showDatePicker = !this.showDatePicker;
            })
          if (this.editorDate) {
            Button('清除', { type: ButtonType.Normal }).fontColor('#526F60').backgroundColor('#FFFFFF')
              .onClick(() => { this.editorDate = ''; this.showDatePicker = false; })
          }
        }.width('100%')
        if (this.showDatePicker) {
          DatePicker({ selected: fromDateKey(this.editorDate || this.today) })
            .onDateChange((date: Date) => { this.editorDate = dateKey(date); })
        }
        if (this.editorError) {
          Text(this.editorError).fontSize(13).fontColor('#9A3C2A').width('100%')
        }
      }.width('100%').padding(16).borderRadius(15).backgroundColor('#FFFFFF')
    }.width('100%').layoutWeight(1).align(Alignment.Top)
    Button(this.busy ? '正在保存…' : '保存待办', { type: ButtonType.Normal }).width('100%').height(46)
      .borderRadius(12).backgroundColor('#21614E').enabled(!this.busy).onClick(() => { this.saveTask(); })
  }

  @Builder
  private navigation() {
    Row({ space: 8 }) {
      ForEach(['清单', '日历'], (label: string) => {
        Button(label, { type: ButtonType.Normal }).layoutWeight(1).height(42).borderRadius(11)
          .fontColor(this.page === label ? '#174F3F' : '#526F60')
          .fontWeight(this.page === label ? FontWeight.Bold : FontWeight.Regular)
          .backgroundColor(this.page === label ? '#DDEAE0' : '#FFFFFF')
          .onClick(() => { this.page = label; })
      }, (label: string) => label)
      Button('＋ 新建', { type: ButtonType.Normal }).height(42).borderRadius(11).backgroundColor('#21614E')
        .enabled(!this.busy).onClick(() => { this.openEditor(null); })
    }.width('100%').padding(5).backgroundColor('#FFFFFF').borderRadius(14)
  }

  onBackPress(): boolean {
    if (this.editorOpen && !this.busy) {
      this.editorOpen = false;
      return true;
    }
    if (this.settingsOpen && this.signedIn && !this.updatesOpen && !this.busy) {
      this.settingsOpen = false;
      return true;
    }
    return this.updatesOpen || this.editorOpen;
  }

  build() {
    Column({ space: 12 }) {
      if (this.updatesOpen) {
        UpdatePanel({ onClose: () => { this.updatesOpen = false; } })
      } else if (this.editorOpen && this.signedIn) {
        this.editor()
      } else {
        Row({ space: 8 }) {
          Text(this.signedIn && !this.settingsOpen ? this.page === '日历' ? '待办日历' : '随身待办' : '随身待办')
            .fontSize(29).fontWeight(FontWeight.Bold).fontColor('#17392D').layoutWeight(1)
          if (this.signedIn) {
            Button(this.settingsOpen ? '返回' : '账号', { type: ButtonType.Normal })
              .borderRadius(10).fontColor('#21614E').backgroundColor('#EAF1E9').height(38)
              .enabled(!this.busy).onClick(() => { this.settingsOpen = !this.settingsOpen; })
          }
        }.width('100%')
        if (this.settingsOpen || !this.signedIn) {
          Scroll() { this.account() }.width('100%').layoutWeight(1).align(Alignment.Top)
        } else {
          this.workList()
          this.navigation()
        }
      }
    }.width('100%').height('100%').padding({ top: 16, bottom: 12, left: 15, right: 15 })
      .backgroundColor('#F2F5EF').alignItems(HorizontalAlign.Start)
  }
}
