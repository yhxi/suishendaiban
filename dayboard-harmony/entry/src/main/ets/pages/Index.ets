import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { FrameCallback, KeyboardAvoidMode } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountSession, Cloud, loadSession, saveSession, clearSession, LOGIN_REQUIRED, Todo,
  SyncState, TaskFields, TodoList, RepeatRule, CloudHttpError } from '../sync/Cloud';
import { SystemCalendar, CalendarSource, WHOLE_CALENDAR_REQUIRED } from '../sync/SystemCalendar';
import { CalendarDelivery, BrowseDay, SharedCalendarEvent, calendarUploadConfirmed, eventTimeLabel } from '../sync/CalendarEvents';
import { TodoWidget, WidgetTaskRow } from '../widget/TodoWidget';
import { WidgetSettings } from './WidgetSettings';
import { BulkMovePanel } from './BulkMovePanel';
import { BackupBatch, BackupReceiptRow, DeletedTask, FailedTaskChange, PendingChange, TaskStore } from '../sync/TaskStore';
import { bulkCandidates, bulkSearch } from '../sync/BulkReschedule';
import { copyTaskDraft, describeSyncProblem, syncFailureAdvice, syncNotice, showMainSyncWarning, SyncNotice } from './MobileUx';
import { SyncEngine } from '../sync/SyncEngine';
import { LocalReminders } from '../reminders/LocalReminders';
import { BackupDocument, BackupPlan, exportBackup, makeBackup, openBackup, planBackup } from '../sync/TaskBackup';
import { UpdatePanel } from './UpdatePanel';
import { TodoDrawer } from './TodoDrawer';
import { NativeTone, nativeIconResource } from './NativeStyle';
import { TaskRowsSource } from './TaskRowsSource';
import { ArchiveMonth, archiveMonths } from './ArchiveViews';
import { AgendaRow, AgendaRowsSource, dayAgenda } from './DayAgenda';
import { SmartTaskPanel } from './SmartTaskPanel';
import { organizeTaskDrafts, SmartTaskDraft } from './SmartTaskDrafts';
import { TaskTemplatePanel } from './TaskTemplatePanel';
import { TaskTemplate } from '../sync/TaskTemplates';
import { LocalJournal } from './LocalJournal';
import { DraftStorage, EditorDraft } from './DraftStorage';
import { SyncCadence } from './SyncCadence';
import { eventCountdown, upcomingTime } from './UpcomingEvent';
import { CalendarLocalPhase, CalendarReadView, calendarLocalCaption } from './CalendarReadView';
import { FocusTimer } from './FocusTimer';
import { FocusStorage } from './FocusStorage';
import { installedVersion } from '../sync/Updates';
import { HolidayCalendar } from './Holidays';
import { lunarLabel } from './LunarCalendar';
import { CalendarDay, compareTasks, dateKey, dayTitle, dueLabel, fromDateKey, rollingWeek, weekMonday, calendarWeekDays, shiftDay, nextRepeatWeekday, nextRepeatMonthDay,
  isOverdue, monthTitle, moveMonth, TaskDay, taskDayTitle,
  pendingFilterCount, cardDateLabel, browseCardHeight, quickRescheduleDate, quickRescheduleDays, RescheduleDay,
  canQuickReschedule, TaskViewCache, sameVisibleTasks, browseRailWindow, parseTags, sameTags, reuseTaskRows } from './TaskViews';

enum AppSection {
  Main, Settings, Account, Updates, CalendarShare, RecentlyDeleted, Backup, SyncStatus, WidgetSettings, Archive
}

class LocalEditFrame extends FrameCallback {
  private complete: () => void;

  constructor(complete: () => void) {
    super();
    this.complete = complete;
  }

  onIdle(_timeLeftInNano: number): void { this.complete(); }
}

@Entry
@Component
struct Index {
  @State private tasks: Todo[] = [];
  @State private archivedTasks: Todo[] = [];
  @State private archiveSupport: boolean = false;
  @State private archiveGroups: ArchiveMonth[] = [];
  @State private archiveMonth: string = '';
  @State private archiveError: string = '';
  @State private backupMessage: string = '';
  @State private backupPlan: BackupPlan | null = null;
  @State private backupRows: BackupReceiptRow[] = [];
  @State private backupBatches: BackupBatch[] = [];
  @State private backupBatchId: string = '';
  @State private backupFilter: string = '全部';
  @State private backupDetail: string = '';
  private backupDocument: BackupDocument | null = null;
  private editingFailure: FailedTaskChange | null = null;
  @State private bulkOpen: boolean = false;
  @State private bulkMode: string = 'date';
  @State private bulkTargetList: string = '';
  @State private bulkQuery: string = '';
  @State private bulkIds: string[] = [];
  @State private bulkDate: string | null = null;
  @State private bulkOverdue: boolean = false;
  @State private bulkDayChoice: number = 1;
  @State private bulkConfirmed: string[] = [];
  @State private bulkError: string = '';
  private bulkSource: Todo[] | null = null;
  private bulkFilter: string = '';
  @State private snoozeMessage: string = '';
  private bulkVisible: Todo[] = [];
  @State @Watch('refreshTaskRows') private upcomingNow: number = Date.now();
  @State private journalOpen: boolean = false;
  @State private journalText: string = '';
  @State private journalStatus: string = '';
  @State private journalAvailable: boolean = false;
  private journal: LocalJournal | null = null;
  private journalSaveTimer: number = -1;
  private draftStorage: DraftStorage | null = null;
  private draftTimer: number = -1;
  private editorDraftDirty: boolean = false;
  private quickDraftDirty: boolean = false;
  private restoringDraft: boolean = false;
  @State private quickContinuous: boolean = false;
  private focus: FocusTimer = new FocusTimer();
  private focusClock: number = -1;
  private focusStorage: FocusStorage | null = null;
  @State private focusMode: string = 'focus';
  @State private configuredFocusMinutes: number = 25;
  @State private focusMinutesInput: string = '25';
  @State private restMinutesInput: string = '5';
  @State private focusError: string = '';
  @State private focusTaskId: string = '';
  @State private focusPanelTask: Todo | null = null;
  @State private focusStatus: string = 'idle';
  @State private focusSeconds: number = 25 * 60;
  @State @Watch('refreshTaskRows') private calendarEvents: SharedCalendarEvent[] = [];
  @State private todayCalendarRows: SharedCalendarEvent[] = [];
  @State private calendarLocalPhase: CalendarLocalPhase = 'unread';
  @State private calendarLocalReadAt: number = 0;
  @State private calendarRecurringIncomplete: boolean = false;
  private calendarView: CalendarReadView = new CalendarReadView();
  private noCalendarEvents: SharedCalendarEvent[] = [];
  @State private calendarChoices: CalendarSource[] = [];
  @State private calendarChoice: number = -1;
  @State private calendarSharing: boolean = false;
  @State @Watch('refreshTaskRows') private calendarDisplay: boolean = false;
  @State private calendarPendingClear: boolean = false;
  @State private calendarBusy: boolean = false;
  @State private calendarConfirmClear: boolean = false;
  @State private calendarLabel: string = '';
  @State private calendarNotice: string = '';
  @State private calendarNeedsReadPermission: boolean = false;
  @State private calendarPastDays: string = '7';
  @State private calendarFutureDays: string = '60';
  private calendarShare: SystemCalendar | null = null;
  private lastCalendarUpload: string = '';
  @State private calendarReadSummary: string = '';
  @State private calendarCloudSummary: string = '';
  @State private calendarWindowsSummary: string = '';
  @State private calendarRetry: boolean = false;
  private calendarSnapshotId: string = '';
  private calendarStatusBusy: boolean = false;
  private calendarReceiptPending: boolean = false;
  private calendarReceiptClock: number = -1;
  @State @Watch('refreshTaskRows') private lists: TodoList[] = [];
  @State private listSupport: boolean = false;
  @State private tagsSupport: boolean = false;
  @State private repeatWorkdaysSupport: boolean = false;
  @State @Watch('queueEditorDraft') private editorWorkdays: boolean = false;
  @State @Watch('queueEditorDraft') private editorMonthAnchor: number = 1;
  @State @Watch('queueEditorDraft') private editorTags: string = '';
  @State private bulkMoveTarget: string = '';
  @State @Watch('refreshTaskRows') private selectedList: string = '';
  @State @Watch('queueEditorDraft') private editorList: string = '';
  @State @Watch('queueEditorDraft') private editorRepeat: RepeatRule = 'none';
  @State @Watch('refreshTaskRows') private page: string = '清单';
  @State private drawerOpen: boolean = false;
  @State @Watch('refreshTaskRows') private filter: string = '全部';
  @State @Watch('refreshTaskRows') private query: string = '';
  @State private browseQuery: string = '';
  private viewCache: TaskViewCache = new TaskViewCache();
  private taskRowsSource: TaskRowsSource = new TaskRowsSource();
  private agendaRowsSource: AgendaRowsSource = new AgendaRowsSource();
  @State private agendaRowCount: number = 0;
  @State private visibleRowCount: number = 0;
  private listScroller: Scroller = new Scroller();
  private calendarScroller: Scroller = new Scroller();
  private timelineScroller: Scroller = new Scroller();
  private listOffset: number = 0;
  private calendarOffset: number = 0;
  private timelineOffset: number = 0;
  private cardOffsets: Map<string, number> = new Map<string, number>();
  private railSource: BrowseDay[] | null = null;
  private railKey: string = '';
  private railToday: string = '';
  private railIndex: number = 0;
  @State @Watch('refreshTaskRows') private today: string = dateKey(new Date());
  @State @Watch('refreshTaskRows') private selectedDay: string = dateKey(new Date());
  @State @Watch('refreshTaskRows') private calendarWeek: boolean = false;
  @State @Watch('refreshTaskRows') private calendarWeekStart: string = dateKey(new Date());
  @State private browseCards: boolean = true;
  @State private browseKey: string = dateKey(new Date());
  @State private quickOpen: boolean = false;
  @State private quickSaving: boolean = false;
  @State @Watch('queueQuickDraft') private quickTitle: string = '';
  private quickInputRevision: number = 0;
  @State private quickError: string = '';
  @State private smartOpen: boolean = false;
  @State private templatesOpen: boolean = false;
  @State private templateSelection: string = '';
  @State private availableTemplates: TaskTemplate[] = [];
  @State private editorOpen: boolean = false;
  @State @Watch('queueEditorDraft') private editorTitle: string = '';
  @State @Watch('queueEditorDraft') private editorNotes: string = '';
  @State @Watch('queueEditorDraft') private editorPriority: number = 0;
  @State @Watch('queueEditorDraft') private editorDate: string = '';
  @State private showDatePicker: boolean = false;
  @State private quickRescheduleTask: Todo | null = null;
  @State private quickRescheduleBase: string = '';
  @State private editorError: string = '';
  @State @Watch('queueEditorDraft') private editorReminder: string = '';
  @State private pickerReminder: boolean = false;
  @State private reminderMessage: string = '';
  @State @Watch('refreshTaskRows') private reminderTimes: Record<string, number> = {};
  @State private username: string = '';
  @State private password: string = '';
  @State private signedIn: boolean = false;
  @State private screen: AppSection = AppSection.Main;
  @State private versionLabel: string = '';
  @State private busy: boolean = false;
  @State private refreshing: boolean = false;
  @State private ready: boolean = false;
  @State private pending: number = 0;
  @State private failed: number = 0;
  @State private syncExpanded: boolean = false;
  @State private syncFailures: FailedTaskChange[] = [];
  @State private syncPage: number = 0;
  @State @Watch('queueEditorDraft') private editorCopy: boolean = false;
  @State private lastSyncAt: string = '';
  @State private lastSyncProblem: string = '';
  @State private lastSyncDiagnostic: string = '';
  @State private showSyncDiagnostic: boolean = false;
  @State private syncNowRunning: boolean = false;
  @State private syncState: SyncState | null = null;
  @State private deletedTasks: DeletedTask[] = [];
  @State private deletedError: string = '';
  @State private undoTask: Todo | null = null;
  @State private undoKind: string = '';
  private undoExpectedDate: string | null = null;
  private undoExpectedDone: boolean = false;
  private undoTimer: number = -1;
  @State private syncAuthRequired: boolean = false;
  @State private uploadError: string = '';
  private consecutiveSyncFailures: number = 0;
  @State private message: string = '';
  private cloud: Cloud | null = null;
  private clock: number = -1;
  private syncCadence: SyncCadence = new SyncCadence();
  private retryClock: number = -1;
  private store: TaskStore | null = null;
  private localFollowup: TaskStore | null = null;
  private localChangePreview: PendingChange | null = null;
  private localChangePreviews: PendingChange[] = [];
  @State private localSavingCount: number = 0;
  private localSaveTail: Promise<void> = Promise.resolve();
  private reminders: LocalReminders | null = null;
  private reminderApplying: boolean = false;
  private original: Todo | null = null;
  private loading: Promise<void> | null = null;
  private syncAgain: boolean = false;
  @State private holidays: HolidayCalendar | null = null;

  async aboutToAppear(): Promise<void> {
    // Resize the whole usable page with the IME; OFFSET only moves the focused
    // input and can leave the controls below it hidden behind the keyboard.
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    TodoWidget.onQuickEntry = () => { this.openWidgetQuick(); };
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const session = await loadSession();
    if (session) {
      try {
        this.openSession(session);
        this.refresh();
      } catch (_) {
        this.message = '无法读取本机待办，请重试登录。';
        TodoWidget.update(context, []);
      }
    } else {
      TodoWidget.update(context, []);
    }
    this.afterLocalFrame().then(() => {
      try {
        this.holidays = new HolidayCalendar(context.resourceManager.getRawFileContentSync('holidays-cn.json'));
        this.versionLabel = 'v' + installedVersion();
      } catch (_) {}
    }).catch(() => {});
  }

  private openWidgetQuick(): void {
    if (!this.signedIn || this.busy || this.quickSaving || this.editorOpen || this.journalOpen || this.bulkOpen || this.bulkMoveTarget ||
      this.quickRescheduleTask) { return; }
    const taskId = TodoWidget.takeTask();
    if (taskId) {
      this.screen = AppSection.Main;
      this.drawerOpen = false;
      this.quickOpen = false;
      const task = this.tasks.find((row: Todo) => row.id === taskId);
      if (task) { this.openEditor(task); }
      else { this.showDrawerFilter('今天'); }
      return;
    }
    if (TodoWidget.takeOverdue()) {
      this.screen = AppSection.Main;
      this.quickOpen = false;
      this.showDrawerFilter('逾期');
      return;
    }
    if (!TodoWidget.takeQuickEntry()) { return; }
    this.screen = AppSection.Main;
    this.drawerOpen = false;
    this.page = '日历';
    this.selectedDay = dateKey(new Date());
    this.calendarWeekStart = this.selectedDay;
    this.quickError = '';
    this.quickOpen = true;
  }

  aboutToDisappear(): void {
    TodoWidget.onQuickEntry = null;
    clearTimeout(this.undoTimer);
    this.flushDrafts();
    this.flushJournal();
    this.stopFocusTicker();
    this.stopPageTimers();
  }

  onPageShow(): void {
    this.syncCadence.noteActivity(Date.now());
    this.openWidgetQuick();
    this.refreshCalendar(false);
    this.upcomingNow = Date.now();
    this.tickFocus();
    this.ensureFocusTicker();
    this.today = dateKey(new Date());
    if (this.ready) { this.updateWidget(true); }
    if (this.clock < 0) {
      this.clock = setInterval(() => {
        this.upcomingNow = Date.now();
        const today = dateKey(new Date());
        if (today !== this.today) { this.today = today; this.updateWidget(); }
        if (this.syncCadence.shouldPoll(Date.now(), this.pending > this.failed,
          this.consecutiveSyncFailures > 0 || !!this.uploadError)) { this.refresh(); }
        if (this.screen === AppSection.CalendarShare && !this.calendarReceiptPending) { this.checkCalendarDelivery(); }
      }, 15000);
    }
    if (this.retryClock < 0) {
      // A short foreground retry for newly queued offline edits, then the normal
      // 15-second refresh interval; no extra permission or background service.
      this.retryClock = setInterval(() => {
        if (this.pending > this.failed && !this.loading && !this.busy &&
          this.consecutiveSyncFailures > 0 && this.consecutiveSyncFailures < 4) { this.refresh(); }
      }, 5000);
    }
    if (this.calendarReceiptClock < 0) {
      this.calendarReceiptClock = setInterval(() => {
        if (this.screen === AppSection.CalendarShare && this.calendarReceiptPending) { this.checkCalendarDelivery(); }
      }, 5000);
    }
    this.refresh();
  }

  onPageHide(): void {
    this.quickRescheduleTask = null;
    this.flushDrafts();
    this.flushJournal();
    this.stopFocusTicker();
    this.stopPageTimers();
  }

  private stopPageTimers(): void {
    clearInterval(this.clock);
    this.clock = -1;
    clearInterval(this.retryClock);
    this.retryClock = -1;
    clearInterval(this.calendarReceiptClock);
    this.calendarReceiptClock = -1;
  }

  private openSession(session: AccountSession): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const store = new TaskStore(context.filesDir, session.accountId);
    this.store = store;
    this.flushJournal();
    this.journal = new LocalJournal(context.filesDir, session.accountId);
    this.journalOpen = false;
    this.journalAvailable = false;
    this.reminders = new LocalReminders(context, session.accountId);
    this.reminderMessage = '';
    this.cloud = new Cloud(session.token);
    this.calendarShare = new SystemCalendar(context, session.accountId);
    this.updateCalendarSettings();
    this.loading = null;
    this.username = session.username;
    this.signedIn = true;
    this.syncState = null;
    this.syncAuthRequired = false;
    this.uploadError = '';
    this.consecutiveSyncFailures = 0;
    this.lastSyncProblem = '';
    this.lastSyncDiagnostic = '';
    this.showSyncDiagnostic = false;
    this.display(store);
    this.draftStorage = new DraftStorage(context.filesDir, session.accountId);
    this.restoreDrafts();
    this.openWidgetQuick();
    this.afterLocalFrame().then(() => {
      if (this.store === store) { this.loadFocus(context.filesDir, session.accountId); this.refreshCalendar(false); }
    }).catch(() => {});
  }

  private display(store: TaskStore, localEdit: boolean = false, listsOnly: boolean = false): void {
    let changed = false;
    let archivedChanged = false;
    if (!listsOnly) {
      const all = store.visible(this.localChangePreview ?? undefined, this.localChangePreviews);
      const nextTasks = all.filter((task: Todo) => !task.archivedAt);
      const archived = all.filter((task: Todo) => !!task.archivedAt);
      archivedChanged = !sameVisibleTasks(this.archivedTasks, archived);
      if (archivedChanged) { this.archivedTasks = reuseTaskRows(this.archivedTasks, archived); }
      changed = !sameVisibleTasks(this.tasks, nextTasks);
      if (changed) { this.tasks = reuseTaskRows(this.tasks, nextTasks); this.refreshTaskRows(); }
    }
    const nextLists = store.visibleLists(this.localChangePreview ?? undefined);
    if (this.lists.length !== nextLists.length ||
      !this.lists.every((list: TodoList, index: number) => list.id === nextLists[index].id && list.name === nextLists[index].name)) {
      this.lists = nextLists;
    }
    this.listSupport = store.listSupport;
    this.tagsSupport = store.tagsSupport;
    this.repeatWorkdaysSupport = store.repeatWorkdaysSupport;
    this.archiveSupport = store.archiveSupport;
    if (this.screen === AppSection.Archive && (changed || archivedChanged)) { this.refreshArchive(); }
    if (this.selectedList && !this.lists.some((list: TodoList) => list.id === this.selectedList)) {
      this.selectedList = '';
    }
    this.pending = store.pendingCount;
    this.failed = store.failedCount;
    if (this.failed > 0) {
      this.syncFailures = store.failedDetails();
      this.syncPage = Math.min(this.syncPage, Math.floor((this.failed - 1) / 5));
    }
    else if (this.syncFailures.length > 0) { this.syncFailures = []; this.syncExpanded = false; }
    this.lastSyncAt = store.lastSyncAt;
    if (this.screen === AppSection.Backup) { this.loadBackupHistory(store); }
    const wasReady = this.ready;
    this.ready = true;
    if (this.localChangePreview || this.localChangePreviews.length > 0) { return; }
    if (localEdit) {
      this.scheduleLocalFollowup(store);
    } else if (this.localFollowup !== store) {
      if (changed || !wasReady) { this.updateWidget(); this.reconcileReminders(); }
    }
  }

  private afterLocalFrame(rendered?: () => void): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      const fallback = setTimeout(resolve, 80);
      try {
        this.getUIContext().postFrameCallback(new LocalEditFrame(() => {
          clearTimeout(fallback);
          resolve();
          rendered?.();
        }));
      } catch (_) {
        // An inactive UI may not produce a frame. The timer releases the queued work.
      }
    });
  }

  private markLocalTiming(change: PendingChange, phase: string): void {
    const elapsed = Date.now() - Date.parse(change.time);
    if (!Number.isFinite(elapsed) || elapsed < 0) { return; }
    hilog.info(0x0000, 'SuishenTiming', '%{public}s %{public}s %{public}dms', change.kind, phase, elapsed);
  }

  private scheduleLocalFollowup(store: TaskStore): void {
    this.syncCadence.noteActivity(Date.now());
    if (this.localFollowup === store || this.localChangePreviews.length || this.localChangePreview) { return; }
    this.localFollowup = store;
    this.afterLocalFrame().then(() => {
      if (this.localFollowup !== store) { return; }
      this.localFollowup = null;
      if (this.store !== store) { return; }
      if (this.loading) { this.syncAgain = true; }
      else { this.refresh(); }
      if (this.localChangePreviews.length === 0 && !this.localChangePreview) { this.updateWidget(); this.reconcileReminders(); }
    }).catch(() => {});
  }

  private updateWidget(forceRefresh: boolean = false): void {
    if (this.localChangePreviews.length || this.localChangePreview) { return; }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const today = dateKey(new Date());
    const pending = this.tasks.filter((task: Todo) => !task.completedAt && !!task.dueDate);
    const todayRows = pending.filter((task: Todo) => task.dueDate === today).sort(compareTasks);
    const dates = pending.map((task: Todo) => task.dueDate as string);
    const futureRows = pending.filter((task: Todo) => (task.dueDate as string) > today).sort(compareTasks)
      .map((task: Todo): WidgetTaskRow => ({ date: task.dueDate as string, title: task.title, id: task.id }));
    TodoWidget.update(context, todayRows.map((task: Todo) => task.title), dates, todayRows.map((task: Todo) => task.id),
      futureRows, forceRefresh);
  }

  private async sync(cloud: Cloud, store: TaskStore): Promise<void> {
    try {
      await SyncEngine.run(cloud, store, () => this.cloud === cloud, (state: SyncState | null) => {
        if (this.cloud !== cloud) { return; }
        this.syncState = state;
        this.display(store);
      }, (change: PendingChange) => { this.markLocalTiming(change, 'cloud-confirmed'); });
      if (this.cloud !== cloud) { return; }
      this.consecutiveSyncFailures = 0;
      this.uploadError = '';
      this.lastSyncProblem = '';
      this.lastSyncDiagnostic = '';
      this.showSyncDiagnostic = false;
    } catch (error) {
      if (this.cloud !== cloud) { return; }
      const message = (error as Error).message;
      this.lastSyncDiagnostic = '';
      if (message === LOGIN_REQUIRED) {
        this.lastSyncProblem = '账号登录已过期，请重新登录。';
        this.syncState = null;
        this.syncAuthRequired = true;
      } else if (message?.startsWith('服务器未确认操作')) {
        this.lastSyncProblem = '云端还未确认本次操作';
        this.consecutiveSyncFailures = 0;
        this.syncState = null;
        this.uploadError = message;
      } else {
        const problem = describeSyncProblem(message, (error as BusinessError).code);
        this.lastSyncProblem = problem.summary;
        this.lastSyncDiagnostic = problem.diagnostic;
        if (++this.consecutiveSyncFailures >= 3) {
          this.syncState = null;
          this.uploadError = '暂未连接云端';
        }
      }
    }
  }

  private reconcileReminders(): void {
    const reminders = this.reminders;
    if (!reminders || this.reminderApplying || !this.signedIn) { return; }
    this.updateReminderTimes(reminders);
    reminders.reconcileAll(this.tasks).then(() => { this.updateReminderTimes(reminders); }).catch((error: Error) => {
      if (this.reminders === reminders) {
        this.reminderMessage = error.message || '无法更新系统日历提醒。';
      }
    });
  }

  private updateReminderTimes(reminders: LocalReminders): void {
    if (this.reminders !== reminders) { return; }
    const future: Record<string, number> = {};
    const now = Date.now();
    for (const task of this.tasks) {
      if (!task.completedAt && task.dueDate) {
        const at = reminders.nextReminderFor(task.id, now);
        if (at > 0) { future[task.id] = at; }
      }
    }
    if (JSON.stringify(future) !== JSON.stringify(this.reminderTimes)) { this.reminderTimes = future; }
  }

  private reminderCaption(task: Todo): string {
    const timestamp = this.reminderTimes[task.id] ?? 0;
    if (timestamp <= this.upcomingNow) { return ''; }
    const time = new Date(timestamp);
    const date = dateKey(time);
    const next = fromDateKey(this.today);
    next.setDate(next.getDate() + 1);
    const day = date === this.today ? (time.getHours() >= 18 ? '今晚' : '今天') :
      date === dateKey(next) ? '明天' : date;
    return day + ' ' + time.getHours().toString().padStart(2,'0') + ':' +
      time.getMinutes().toString().padStart(2,'0') + ' 提醒';
  }

  private async adjustTaskReminder(task: Todo, choice: number): Promise<void> {
    const reminders = this.reminders;
    const current = this.tasks.find((item: Todo) => item.id === task.id);
    if (!reminders || this.busy || !current?.dueDate || current.completedAt) { return; }
    this.busy = true;
    try {
      if (choice < 0) {
        await reminders.clear(task.id);
        this.reminderMessage = '已取消此待办的提醒。';
      } else {
        await reminders.snooze(task.id, current.title, current.dueDate, choice);
        this.reminderMessage = '已调整此待办的提醒。';
      }
      this.updateReminderTimes(reminders);
    } catch (error) {
      this.reminderMessage = (error as Error).message || '未能修改提醒。';
    } finally {
      this.busy = false;
    }
  }

  @Builder
  private reminderActions(task: Todo) {
    Menu() {
      MenuItem({ content: '10 分钟后提醒' }).onClick(() => { this.adjustTaskReminder(task, 0); })
      MenuItem({ content: '1 小时后提醒' }).onClick(() => { this.adjustTaskReminder(task, 1); })
      MenuItem({ content: '今晚 21:00 提醒' }).onClick(() => { this.adjustTaskReminder(task, 2); })
      MenuItem({ content: '取消提醒' }).onClick(() => { this.adjustTaskReminder(task, -1); })
    }
  }

  private async refresh(manual: boolean = false): Promise<void> {
    const cloud = this.cloud;
    const store = this.store;
    try {
      if (!cloud || !store || this.busy || this.syncAuthRequired) {
        return;
      }
      if (!this.loading) {
        this.syncCadence.noteRequest(Date.now());
        this.loading = this.sync(cloud, store).finally(() => {
          if (this.cloud === cloud) {
            this.loading = null;
            if (this.syncAgain) {
              this.syncAgain = false;
              this.refresh();
            }
          }
        });
      }
      await this.loading;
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
      await saveSession(session);
      this.openSession(session);
      this.password = '';
      this.screen = AppSection.Main;
      this.message = '';
    } catch (error) {
      const reason = (error as Error).message;
      this.message = /[\u4e00-\u9fff]/.test(reason) ? reason : '暂时无法登录，请检查网络后重试。';
    } finally {
      this.busy = false;
      this.openWidgetQuick();
      if (this.signedIn && !this.syncAuthRequired) { this.refresh(); }
    }
  }

  private resetAccount(): void {
    this.flushDrafts();
    this.draftStorage = null;
    this.editorDraftDirty = false;
    this.quickDraftDirty = false;
    this.quickContinuous = false;
    this.closeBulkReschedule();
    this.bulkSource = null;
    this.bulkVisible = [];
    this.flushJournal();
    this.journal = null;
    this.journalOpen = false;
    this.journalAvailable = false;
    this.journalText = '';
    this.journalStatus = '';
    this.focusStorage = null;
    this.focus = new FocusTimer();
    this.focusTaskId = '';
    this.focusPanelTask = null;
    this.focusError = '';
    this.configuredFocusMinutes = 25;
    this.focusMinutesInput = '25';
    this.restMinutesInput = '5';
    this.tickFocus();
    this.cloud = null;
    this.calendarShare = null;
    this.resetLocalCalendarRead();
    this.calendarChoices = [];
    this.calendarChoice = -1;
    this.calendarNotice = '';
    this.calendarNeedsReadPermission = false;
    this.calendarConfirmClear = false;
    this.lastCalendarUpload = '';
    this.resetCalendarDelivery();
    this.updateCalendarSettings();
    this.store = null;
    this.localFollowup = null;
    this.reminders = null;
    this.reminderMessage = '';
    this.reminderTimes = {};
    this.loading = null;
    this.syncAgain = false;
    this.signedIn = false;
    this.ready = false;
    this.drawerOpen = false;
    this.localChangePreview = null;
    this.localChangePreviews = [];
    this.localSavingCount = 0;
    this.quickSaving = false;
    this.localSaveTail = Promise.resolve();
    this.tasks = [];
    this.refreshTaskRows();
    this.lists = [];
    this.listSupport = false;
    this.tagsSupport = false;
    this.repeatWorkdaysSupport = false;
    this.archiveSupport = false;
    this.archivedTasks = [];
    this.archiveGroups = [];
    this.archiveMonth = '';
    this.archiveError = '';
    this.bulkMoveTarget = '';
    this.selectedList = '';
    this.syncState = null;
    this.lastSyncAt = '';
    this.lastSyncProblem = '';
    this.lastSyncDiagnostic = '';
    this.showSyncDiagnostic = false;
    this.deletedTasks = [];
    this.deletedError = '';
    this.undoTask = null;
    clearTimeout(this.undoTimer);
    this.updateWidget();
    this.quickOpen = false;
    this.quickTitle = '';
    this.quickError = '';
    this.smartOpen = false;
    this.templatesOpen = false;
    this.templateSelection = '';
    this.availableTemplates = [];
    this.editorOpen = false;
    this.query = '';
    this.browseQuery = '';
    this.listOffset = 0;
    this.calendarOffset = 0;
    this.timelineOffset = 0;
    this.cardOffsets.clear();
    this.browseKey = this.today;
    this.selectedDay = this.today;
    this.calendarWeekStart = this.today;
    this.viewCache = new TaskViewCache();
    this.filter = '全部';
    this.page = '清单';
    this.pending = 0;
    this.failed = 0;
    this.syncExpanded = false;
    this.syncFailures = [];
    this.backupPlan = null;
    this.backupDocument = null;
    this.backupRows = [];
    this.backupBatches = [];
    this.backupBatchId = '';
    this.backupDetail = '';
    this.backupMessage = '';
    this.syncAuthRequired = false;
    this.uploadError = '';
    this.consecutiveSyncFailures = 0;
    this.original = null;
  }

  private async disconnect(): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy || this.calendarBusy) {
      return;
    }
    this.busy = true;
    try {
      const reminders = this.reminders;
      await this.localSaveTail;
      await clearSession();
      this.resetAccount();
      this.message = '';
      try {
        await reminders?.clearAll();
      } catch (_) {
        this.message = '已退出登录；部分提醒未能取消，请在系统日历确认。';
      }
      await cloud.signOut().catch(() => {});
    } catch (_) {
      this.message = '无法清除本机登录状态，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private openEditor(task: Todo | null): void {
    this.restoringDraft = true;
    this.editorDraftDirty = false;
    this.editorCopy = false;
    this.original = task;
    this.editorTitle = task?.title ?? '';
    this.editorNotes = task?.notes ?? '';
    this.editorTags = (task?.tags ?? (this.filter.startsWith('tag:') ? [this.filter.slice(4)] : [])).join('，');
    this.editorPriority = task?.priority ?? 0;
    this.editorDate = task ? task.dueDate ?? '' : this.newTaskDate() ?? '';
    this.editorList = task ? task.listId ?? '' : this.newTaskList();
    this.editorRepeat = task?.repeat ?? 'none';
    this.editorWorkdays = task?.repeatWorkdays === true;
    this.editorMonthAnchor = task?.repeatAnchor ?? fromDateKey(this.editorDate || this.today).getDate();
    this.showDatePicker = false;
    this.pickerReminder = false;
    this.editingFailure = null;
    this.editorReminder = task ? (this.reminders?.timeFor(task.id) ?? '') : '';
    const snooze = task ? this.reminders?.snoozeFor(task.id) ?? 0 : 0;
    this.snoozeMessage = snooze ? '暂缓提醒至 ' + new Date(snooze).toLocaleString() : '';
    this.editorError = '';
    this.editorOpen = true;
    this.restoringDraft = false;
  }

  private currentEditorDraft(): EditorDraft {
    return { taskId: this.original?.id ?? '', baseUpdatedAt: this.original?.updatedAt ?? '',
      title: this.editorTitle, notes: this.editorNotes, tags: this.editorTags, priority: this.editorPriority,
      date: this.editorDate, listId: this.editorList, repeat: this.editorRepeat, workdays: this.editorWorkdays,
      monthAnchor: this.editorMonthAnchor, reminder: this.editorReminder, copy: this.editorCopy };
  }

  private queueEditorDraft(): void {
    if (this.restoringDraft || !this.editorOpen || !this.draftStorage) { return; }
    this.editorDraftDirty = true;
    this.scheduleDraftFlush();
  }

  private queueQuickDraft(): void {
    if (this.restoringDraft || !this.quickOpen || this.quickSaving || !this.draftStorage) { return; }
    this.quickDraftDirty = true;
    this.scheduleDraftFlush();
  }

  private scheduleDraftFlush(): void {
    clearTimeout(this.draftTimer);
    this.draftTimer = setTimeout(() => { this.flushDrafts(); }, 250);
  }

  private flushDrafts(): void {
    clearTimeout(this.draftTimer);
    this.draftTimer = -1;
    const storage = this.draftStorage;
    if (!storage || this.restoringDraft) { return; }
    try {
      if (this.quickDraftDirty && !this.quickSaving) {
        storage.saveQuick(this.quickTitle);
        this.quickDraftDirty = false;
      }
      if (this.editorDraftDirty && this.editorOpen) {
        storage.saveEditor(this.currentEditorDraft());
        this.editorDraftDirty = false;
      }
    } catch (_) {
      // Keep an unsaved marker; retry at the next edit or lifecycle transition.
    }
  }

  private clearEditorDraft(): void {
    this.editorDraftDirty = false;
    try { this.draftStorage?.clearEditor(); } catch (_) {}
  }

  private clearQuickDraft(): void {
    this.quickDraftDirty = false;
    try { this.draftStorage?.clearQuick(); } catch (_) {}
  }

  private cancelEditor(): void {
    this.editorOpen = false;
    this.clearEditorDraft();
  }

  private closeQuickEntry(): void {
    this.flushDrafts();
    this.quickOpen = false;
  }

  private restoreDrafts(): void {
    const storage = this.draftStorage;
    if (!storage) { return; }
    this.restoringDraft = true;
    try {
      this.quickTitle = storage.loadQuick();
      this.quickOpen = !!this.quickTitle.trim();
      const draft = storage.loadEditor();
      if (draft) {
        const match = draft.taskId ? this.tasks.find((task: Todo) =>
          task.id === draft.taskId && task.updatedAt === draft.baseUpdatedAt) : undefined;
        this.openEditor(match ?? null);
        this.restoringDraft = true;
        this.quickOpen = false;
        this.editorTitle = draft.title;
        this.editorNotes = draft.notes;
        this.editorTags = draft.tags;
        this.editorPriority = draft.priority;
        this.editorDate = draft.date;
        this.editorList = draft.listId && this.lists.some((list: TodoList) => list.id === draft.listId) ? draft.listId : '';
        this.editorRepeat = draft.repeat;
        this.editorWorkdays = draft.workdays;
        this.editorMonthAnchor = draft.monthAnchor;
        this.editorReminder = draft.reminder;
        this.editorCopy = draft.copy;
        this.editorError = draft.taskId && !match ?
          '原待办已变更或删除，草稿已恢复为新待办，保存前请核对。' : '已恢复上次未保存的编辑。';
        this.editorDraftDirty = true;
      } else if (this.quickOpen) {
        this.quickError = '已恢复上次未保存的输入。';
      }
    } catch (_) {
      // A storage error must never prevent opening the task list.
    } finally {
      this.restoringDraft = false;
    }
  }

  private newTaskList(): string {
    return this.page === '清单' ? this.selectedList : '';
  }

  private listName(id: string): string {
    return this.lists.find((list: TodoList) => list.id === id)?.name ?? '未分类';
  }

  private newTaskDate(): string | null {
    if (this.page === '清单' && this.filter === '今天') { return this.today; }
    if (this.page === '日历') { return this.selectedDay; }
    if (this.page === '浏览' && this.browseCards && this.browseKey !== '~') { return this.browseKey; }
    return null;
  }

  private addLocal(store: TaskStore, fields: TaskFields): string {
    const id = util.generateRandomUUID();
    store.enqueue({ kind: 'add', taskId: id, time: new Date().toISOString(), fields: fields });
    return id;
  }

  private async saveQuick(): Promise<void> {
    const store = this.store;
    const rawTitle = this.quickTitle;
    const inputRevision = this.quickInputRevision;
    const title = rawTitle.trim();
    if (!store || !title || this.busy || this.quickSaving) { return; }
    const drafts = organizeTaskDrafts(title, new Date());
    if (drafts.some((draft: SmartTaskDraft) => !!draft.dueDate && draft.title !== title || !!draft.reminderTime)) {
      this.smartOpen = true;
      return;
    }
    const change: PendingChange = { kind: 'add', taskId: util.generateRandomUUID(), time: new Date().toISOString(),
      fields: { title: title, dueDate: this.newTaskDate(), notes: '', priority: 0,
        listId: this.newTaskList() || undefined, tags: this.tagsSupport && this.filter.startsWith('tag:') ? [this.filter.slice(4)] : undefined } };
    this.quickDraftDirty = true;
    this.flushDrafts();
    const keepOpen = this.quickContinuous;
    this.quickSaving = true;
    if (!keepOpen) { this.quickOpen = false; }
    let saved = false;
    try {
      // Give the input/IME event one frame to complete before changing LazyForEach.
      // Keep the TextInput mounted and enabled; do not request focus after saving.
      if (keepOpen) { await this.afterLocalFrame(); }
      if (this.store !== store) { return; }
      saved = await this.commitLocalChange(store, change);
    } catch (_) {
      saved = false;
    }
    if (this.store !== store) { return; }
    if (saved) {
      const nextTitle = this.quickTitle !== rawTitle || this.quickInputRevision !== inputRevision ? this.quickTitle : '';
      this.clearQuickDraft();
      this.quickTitle = nextTitle;
      this.quickError = '';
      this.quickSaving = false;
      if (nextTitle.trim()) {
        this.quickDraftDirty = true;
        this.flushDrafts();
      }
      this.scheduleLocalFollowup(store);
    } else {
      this.quickSaving = false;
      this.quickOpen = true;
      if (this.quickTitle === rawTitle || !this.quickTitle.trim()) {
        this.quickTitle = rawTitle;
        this.quickError = '无法写入手机存储，已保留输入。';
      } else {
        // If the user has already started typing again, keep both texts.
        this.quickError = '上一条「' + title + '」未保存；当前输入仍保留，请重新添加上一条。';
      }
      this.queueQuickDraft();
    }
  }

  private changeQuickInput(value: string): void {
    if (value === this.quickTitle) { return; }
    this.quickInputRevision++;
    this.quickTitle = value;
  }

  // The durable queue remains authoritative. Overlay one in-flight edit on any
  // arriving snapshot, render before I/O, then reconcile or rollback after fsync.
  private async commitLocalChange(store: TaskStore, change: PendingChange): Promise<boolean> {
    this.localChangePreviews = this.localChangePreviews.concat(change);
    this.localSavingCount = this.localChangePreviews.length;
    try { this.display(store); } catch (_) {
      // A presentation failure must not interrupt the durable local queue.
    }
    const frame = this.afterLocalFrame(() => { this.markLocalTiming(change, 'rendered'); });
    const prior = this.localSaveTail;
    const work = prior.then(async (): Promise<boolean> => {
      let saved = false;
      try {
        await frame;
        if (this.store !== store) { return false; }
        await store.waitForLocalWrite();
        if (this.store !== store) { return false; }
        await store.enqueueAsync(change, change.kind === 'edit' || change.kind === 'complete');
        saved = true;
        this.markLocalTiming(change, 'local-saved');
        return true;
      } catch (_) {
        return false;
      } finally {
        if (this.store === store) {
          this.localChangePreviews = this.localChangePreviews.filter((pending: PendingChange) => pending !== change);
          this.localSavingCount = this.localChangePreviews.length;
          try { this.display(store, true); } catch (_) {
            // Durable success remains success, even if native rendering must recover later.
          }
        }
      }
    });
    this.localSaveTail = work.then(() => {}).catch(() => {});
    return work;
  }

  private expandQuick(): void {
    this.openEditor(null);
    this.editorTitle = this.quickTitle;
    this.editorDate = this.newTaskDate() ?? '';
    this.editorDraftDirty = true;
    this.flushDrafts();
    if (!this.editorDraftDirty) { this.clearQuickDraft(); this.quickTitle = ''; }
    this.quickOpen = false;
  }

  private saveSmartDrafts(drafts: SmartTaskDraft[]): string {
    const store = this.store;
    if (!store || !this.smartOpen || this.busy || !drafts.length) { return '暂时无法保存，请重试。'; }
    const listId = (this.editorOpen ? this.editorList : this.newTaskList()) || undefined;
    let ids: string[] = [];
    try {
      ids = store.addTasks(drafts.map((draft: SmartTaskDraft): TaskFields => ({
        title: draft.title, dueDate: draft.dueDate, notes: draft.notes, priority: draft.priority, listId: listId
      })));
    } catch (error) {
      return (error as Error).message === '全部待办最多 3000 条。' ? '全部待办最多 3000 条。' : '无法写入手机存储，草稿已保留。';
    }
    this.smartOpen = false;
    this.editorOpen = false;
    this.quickOpen = false;
    this.clearEditorDraft();
    this.clearQuickDraft();
    this.quickTitle = '';
    this.display(store, true);
    const reminders = this.reminders;
    if (reminders && drafts.some((draft: SmartTaskDraft) => !!draft.reminderTime)) {
      this.installSmartReminders(store, reminders, drafts, ids);
    }
    return '';
  }

  private async installSmartReminders(store: TaskStore, reminders: LocalReminders, drafts: SmartTaskDraft[], ids: string[]): Promise<void> {
    let failed = 0;
    for (let i = 0; i < drafts.length; i++) {
      if (this.store !== store || this.reminders !== reminders) { return; }
      const draft = drafts[i];
      if (!draft.reminderTime) { continue; }
      try { await reminders.set(ids[i], draft.title, draft.dueDate, draft.reminderTime); }
      catch (_) { failed++; }
    }
    if (this.store !== store) { return; }
    this.updateReminderTimes(reminders);
    if (failed) {
      this.getUIContext().getPromptAction().showToast({ message: '待办已保存，有 ' + failed.toString() + ' 个提醒未能创建，请在任务详情重试。' });
    }
  }

  private openTaskTemplates(): void {
    if (!this.store || this.busy) { return; }
    this.availableTemplates = this.store.taskTemplates();
    this.templateSelection = '';
    this.drawerOpen = false;
    this.templatesOpen = true;
  }

  private saveTaskTemplate(name: string, taskIds: string[]): string {
    const store = this.store;
    if (!store || !this.templatesOpen || this.busy) { throw new Error('暂时无法保存模板，请重试。'); }
    const id = store.saveTaskTemplate(name, taskIds);
    this.availableTemplates = store.taskTemplates();
    return id;
  }

  private applyTaskTemplate(id: string, dueDate: string | null): void {
    const store = this.store;
    if (!store || !this.templatesOpen || this.busy) { throw new Error('暂时无法添加待办，请重试。'); }
    const count = store.addFromTemplate(id, dueDate);
    this.templatesOpen = false;
    this.templateSelection = '';
    this.quickOpen = false;
    this.changePage('清单');
    this.filter = '全部';
    this.selectedList = '';
    this.query = '';
    this.display(store, true);
    this.getUIContext().getPromptAction().showToast({ message: '已添加 ' + count.toString() + ' 条待办。' });
  }

  private pickerDate(time: string): Date {
    const date = this.editorDate ? fromDateKey(this.editorDate) : new Date();
    const parts = (time || '09:00').split(':');
    date.setHours(Number(parts[0]), Number(parts[1]), 0, 0);
    return date;
  }

  private async saveTask(): Promise<void> {
    const store = this.store;
    const title = this.editorTitle.trim();
    if (!store || this.busy) { return; }
    if (!title) {
      this.editorError = '请输入待办标题。';
      return;
    }
    const original = this.original;
    const reminders = this.reminders;
    const dueDate = this.editorDate || null;
    if (this.editorWorkdays && dueDate && this.firstWorkday(dueDate) !== dueDate && dueDate !== original?.dueDate) {
      this.editorError = '请选择周一至周五作为工作日重复的首次到期日。';
      return;
    }
    if (this.editorRepeat !== 'none' && !dueDate) {
      this.editorError = '重复待办需要到期日期。';
      return;
    }
    const reminder = dueDate && !original?.completedAt ? this.editorReminder : '';
    const previousReminder = original ? reminders?.timeFor(original.id) ?? '' : '';
    const schedulingChange = reminder !== previousReminder ||
      (!!reminder && dueDate !== (original?.dueDate ?? null));
    if (reminder && schedulingChange && this.pickerDate(reminder).getTime() <= Date.now()) {
      this.editorError = '请选择晚于现在的提醒时间，或关闭提醒。';
      return;
    }
    let tags: string[] | undefined = undefined;
    if (this.tagsSupport) {
      try { tags = parseTags(this.editorTags); }
      catch (error) { this.editorError = (error as Error).message; return; }
    }
    const fields: TaskFields = {
      title: title, dueDate: dueDate, notes: this.editorNotes.trim(), priority: this.editorPriority, tags: tags,
      listId: this.listSupport ? this.editorList || null : undefined,
      repeat: this.listSupport ? this.editorRepeat : undefined,
      repeatWorkdays: this.repeatWorkdaysSupport && this.editorRepeat === 'daily' ? this.editorWorkdays : undefined,
      repeatAnchor: store.explicitAnchorSupport && this.editorRepeat === 'monthly' ? this.editorMonthAnchor : undefined
    };
    this.editorDraftDirty = true;
    this.flushDrafts();
    this.busy = true;
    this.reminderApplying = true;
    let taskId = original?.id ?? '';
    let saved = false;
    try {
      const time = new Date().toISOString();
      if (original) {
        const changes: TaskFields = {};
        if (original.title !== fields.title) { changes.title = fields.title; }
        if (original.dueDate !== fields.dueDate) { changes.dueDate = fields.dueDate; }
        if ((original.notes ?? '') !== fields.notes) { changes.notes = fields.notes; }
        if (original.priority !== fields.priority) { changes.priority = fields.priority; }
        if (fields.listId !== undefined && (original.listId ?? null) !== fields.listId) { changes.listId = fields.listId; }
        if (fields.repeat !== undefined && (original.repeat ?? 'none') !== fields.repeat) { changes.repeat = fields.repeat; }
        if (fields.repeatWorkdays !== undefined && !!original.repeatWorkdays !== fields.repeatWorkdays) { changes.repeatWorkdays = fields.repeatWorkdays; }
        if (fields.repeatAnchor !== undefined && (original.repeatAnchor !== fields.repeatAnchor || original.dueDate !== fields.dueDate)) { changes.repeatAnchor = fields.repeatAnchor; }
        if (fields.tags !== undefined && !sameTags(original.tags, fields.tags)) { changes.tags = fields.tags; }
        if (this.editingFailure) {
          store.retryFailed(this.editingFailure, fields);
          this.editingFailure = null;
        } else if (Object.keys(changes).length) {
          this.editorOpen = false;
          if (!await this.commitLocalChange(store, { kind: 'edit', taskId: original.id, time: time, fields: changes })) {
            throw new Error('本机保存失败');
          }
          if (changes.dueDate !== undefined) {
            this.undoExpectedDate = changes.dueDate;
            this.offerUndo(original, 'date');
          }
        }
      } else {
        taskId = util.generateRandomUUID();
        this.editorOpen = false;
        if (!await this.commitLocalChange(store, { kind: 'add', taskId: taskId, time: time, fields: fields })) {
          throw new Error('本机保存失败');
        }
        this.quickTitle = '';
      }
      this.display(store, true);
      saved = true;
      this.editorOpen = false;
      this.clearEditorDraft();
      this.reminderMessage = '';
      if (reminders && schedulingChange && !original?.completedAt) {
        try {
          await this.afterLocalFrame();
          if (reminder) {
            await reminders.set(taskId, title, dueDate, reminder);
          } else {
            await reminders.clear(taskId);
          }
        } catch (error) {
          this.reminderMessage = '待办已保存；' + ((error as Error).message || '提醒未能更新。');
        }
      }
    } catch (_) {
      if (this.store === store) { this.editorOpen = true; }
      this.editorError = '未能写入手机存储，待办仍在编辑框中，请重试。';
    } finally {
      this.reminderApplying = false;
      this.busy = false;
      if (saved) { this.scheduleLocalFollowup(store); }
    }
  }

  private async setDone(task: Todo): Promise<void> {
    const store = this.store;
    if (!store || this.busy) {
      return;
    }
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    if (!current || !!current.completedAt !== !!task.completedAt) { return; }
    const completed = !current.completedAt;
    const saved = await this.commitLocalChange(store, { kind: 'complete', taskId: current.id,
      time: new Date().toISOString(), fields: {}, completed: completed });
    if (this.store !== store) { return; }
    if (saved) {
      this.undoExpectedDone = completed;
      this.offerUndo(current, 'completion');
      this.scheduleLocalFollowup(store);
    } else {
      this.getUIContext().getPromptAction().showToast({ message: '无法保存勾选状态，已恢复，请重试。' });
    }
  }

  private async snoozeReminder(choice: number): Promise<void> {
    const task = this.original;
    const reminders = this.reminders;
    const due = task?.dueDate;
    if (!task || !due || !reminders || this.busy) { return; }
    this.busy = true;
    try {
      await reminders.snooze(task.id, task.title, due, choice);
      this.snoozeMessage = '暂缓提醒至 ' + new Date(reminders.snoozeFor(task.id)).toLocaleString();
      this.updateReminderTimes(reminders);
    } catch (error) {
      this.snoozeMessage = (error as Error).message || '无法暂缓提醒。';
    } finally {
      this.busy = false;
    }
  }

  private reschedule(task: Todo, choice: number): void {
    this.rescheduleTo(task, quickRescheduleDate(dateKey(new Date()), choice));
  }

  private rescheduleTo(task: Todo, due: string): boolean {
    const store = this.store;
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    if (!store || this.busy || !current || current.completedAt) { return false; }
    if (current.dueDate === due) { return true; }
    this.finishQuickDate(store, current, due, new Date().toISOString());
    return true;
  }

  private async finishQuickDate(store: TaskStore, current: Todo, due: string, time: string): Promise<void> {
    const change: PendingChange = { kind: 'edit', taskId: current.id, time: time, fields: { dueDate: due } };
    const saved = await this.commitLocalChange(store, change);
    if (this.store !== store) { return; }
    if (!saved) {
      this.getUIContext().getPromptAction().showToast({ message: '改期未保存，已恢复，请重试。' });
      return;
    }
    this.undoExpectedDate = due;
    const prior = change.base?.dueDate;
    if (prior !== undefined) {
      const undo: Todo = { id: current.id, title: current.title, notes: current.notes, priority: current.priority,
        dueDate: prior, completedAt: current.completedAt, createdAt: current.createdAt, updatedAt: current.updatedAt,
        listId: current.listId, repeat: current.repeat, repeatWorkdays: current.repeatWorkdays, repeatAnchor: current.repeatAnchor, tags: current.tags };
      this.offerUndo(undo, 'date');
    }
    const reminder = this.reminders?.timeFor(current.id) ?? '';
    if (reminder && new Date(due + 'T' + reminder + ':00').getTime() <= Date.now()) {
      this.reminderMessage = '已改期；原提醒时间已过期，请在待办中重新设置。';
    }
  }

  private openQuickReschedule(taskId: string): void {
    if (this.busy || !this.store) { return; }
    const task = this.tasks.find((row: Todo) => row.id === taskId);
    if (!task || task.completedAt) {
      this.getUIContext().getPromptAction().showToast({ message: '这条待办已变更，请刷新后再试。' });
      return;
    }
    this.quickRescheduleBase = dateKey(new Date());
    this.quickRescheduleTask = task;
  }

  private async changeList(id: string, name: string, removing: boolean): Promise<string> {
    const store = this.store;
    if (!store || this.busy) { return '本机正在保存，请稍后再试。'; }
    if (!removing) {
      try { name = store.validateListName(id, name); }
      catch (error) { return (error as Error).message; }
    }
    this.busy = true;
    const selected = this.selectedList;
    const newId = id || util.generateRandomUUID();
    const preview: PendingChange = { kind: removing ? 'list-remove' : id ? 'list-rename' : 'list-add',
      taskId: newId, time: new Date().toISOString(), fields: { title: name } };
    this.localChangePreview = preview;
    this.display(store, false, !removing);
    let saved = false;
    try {
      await this.afterLocalFrame(() => { this.markLocalTiming(preview, 'rendered'); });
      if (this.store !== store) { return '账号已变更，请重试。'; }
      await this.localSaveTail;
      await store.waitForLocalWrite();
      if (this.store !== store) { return '账号已变更，请重试。'; }
      if (removing) { await store.removeList(id); }
      else if (id) { await store.renameList(id, name); }
      else { await store.createList(name, newId); }
      saved = true;
      this.markLocalTiming(preview, 'local-saved');
      return '';
    } catch (error) { return (error as Error).message || '无法保存清单，请重试。'; }
    finally {
      if (this.store === store) {
        this.localChangePreview = null;
        this.busy = false;
        this.display(store, saved, !removing);
        if (!saved && selected && this.lists.some((list: TodoList) => list.id === selected)) { this.selectedList = selected; }
      }
    }
  }

  private async removeTask(task: Todo): Promise<void> {
    const store = this.store;
    if (!store || this.busy) { return; }
    try {
      await this.localSaveTail;
      if (this.store !== store) { return; }
      const latest = store.visible().find((row: Todo) => row.id === task.id);
      if (!latest) { return; }
      store.removeTasks([latest]);
      this.offerUndo(task, 'delete');
      this.editorOpen = false;
      this.clearEditorDraft();
      this.display(store, true);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: '无法保存删除操作，请重试。' });
    }
  }

  private offerUndo(task: Todo, kind: string): void {
    this.undoTask = task;
    this.undoKind = kind;
    clearTimeout(this.undoTimer);
    this.undoTimer = setTimeout(() => { this.undoTask = null; }, 8000);
  }

  private async undoLastChange(): Promise<void> {
    const task = this.undoTask;
    const store = this.store;
    if (!task || !store || this.busy) { return; }
    await this.localSaveTail;
    if (this.store !== store || this.undoTask !== task) { return; }
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    try {
      let changed = false;
      const time = new Date().toISOString();
      if (this.undoKind === 'delete') {
        changed = store.restoreDeleted(task.id);
      } else if (this.undoKind === 'date' && current && current.dueDate === this.undoExpectedDate) {
        const fields: TaskFields = { dueDate: task.dueDate };
        if (!task.dueDate && current.repeat && current.repeat !== 'none') { fields.repeat = 'none'; }
        store.enqueue({ kind: 'edit', taskId: task.id, time: time, fields: fields });
        changed = true;
      } else if (this.undoKind === 'completion' && current && !!current.completedAt === this.undoExpectedDone) {
        store.enqueue({ kind: 'complete', taskId: task.id, time: time, fields: {}, completed: !!task.completedAt });
        changed = true;
      }
      this.undoTask = null;
      clearTimeout(this.undoTimer);
      if (changed) {
        this.display(store, true);
      } else {
        this.getUIContext().getPromptAction().showToast({ message: '待办已变更，无法撤销。' });
      }
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: '无法保存撤销操作，请重试。' });
    }
  }

  private syncLabel(): string {
    if (this.localSavingCount > 0) { return '正在保存到本机 · ' + this.localSavingCount.toString() + ' 项'; }
    const notice = this.currentSyncNotice();
    if (notice === 'signin') { return '登录过期 · 待办保留在本机'; }
    if (notice === 'failed') { return '已存本机 · ' + this.failed.toString() + ' 项同步失败' +
      (this.uploadError ? ' · 云端暂不可用' : ''); }
    if (notice === 'pending') { return '已保存到本机 · ' + this.pending.toString() + ' 项待上传' +
      (this.uploadError ? ' · 联网后自动重试' : ''); }
    if (notice === 'offline') { return '显示本机待办 · ' + this.uploadError; }
    if (notice === 'quiet') {
      const state = this.syncState;
      if (!state) { return '显示本机待办 · 等待云端确认'; }
      return state.windows?.revision === state.revision && state.harmony?.revision === state.revision ?
        '两端数据已同步' : '已同步到云端 · 等待双端确认';
    }
    return '正在连接云端…';
  }

  private currentSyncNotice(): SyncNotice {
    return syncNotice(this.syncAuthRequired, this.failed, this.pending, this.uploadError, this.ready, !!this.lastSyncAt);
  }

  private chooseTaskConflict(failure: FailedTaskChange): void {
    const remote = failure.conflicts;
    if (!remote || !this.store) { return; }
    const lines: string[] = [];
    if (remote.dueDate !== undefined) {
      lines.push('到期日 · 本机 ' + (failure.local?.dueDate || '无') + ' · 云端 ' + (remote.dueDate || '无'));
    }
    if (remote.notes !== undefined) {
      lines.push('本机备注：' + (failure.local?.notes || '（空）'));
      lines.push('云端备注：' + (remote.notes || '（空）'));
    }
    this.getUIContext().showAlertDialog({
      title: '选择要保留的内容',
      message: lines.join('\n'),
      primaryButton: { value: '保留本机', action: () => { this.resolveTaskConflict(failure, true); } },
      secondaryButton: { value: '保留云端', action: () => { this.resolveTaskConflict(failure, false); } }
    });
  }

  private resolveTaskConflict(failure: FailedTaskChange, keepLocal: boolean): void {
    const store = this.store;
    if (!store || this.busy) { return; }
    try {
      store.resolveConflict(failure, keepLocal);
      this.display(store);
      this.refresh(true);
    } catch (error) {
      this.uploadError = (error as Error).message || '无法处理这项冲突。';
    }
  }

  private editFailedTask(failure: FailedTaskChange): void {
    const task = this.tasks.find((row: Todo) => row.id === failure.taskId);
    if (!task || this.busy) { return; }
    this.openEditor(task);
    this.editingFailure = failure;
    if (failure.field === 'listId' || failure.field === 'missing-list') {
      this.editorList = '';
      this.editorError = '清单无法上传，保存后将这条待办改为未分类。';
      return;
    }
    if (this.editorList && !this.lists.some((list: TodoList) => list.id === this.editorList)) { this.editorList = ''; }
    const field = this.syncFieldLabel(failure.field ?? '');
    this.editorError = field ? '请检查「' + field + '」后保存。' : '保存后会更新这次失败的同步操作。';
    if (failure.field === 'dueDate') { this.showDatePicker = true; }
    const id = failure.field ?? '';
    if (field) {
      setTimeout(() => {
        if (this.editorOpen && this.editingFailure === failure) {
          this.getUIContext().getFocusController().requestFocus('repair-' + id);
        }
      }, 100);
    }
  }

  private syncFieldLabel(field: string): string {
    switch (field) {
      case 'title': return '标题';
      case 'notes': return '备注';
      case 'dueDate': return '到期日期';
      case 'priority': return '优先级';
      case 'repeat': return '重复频率';
      case 'missing-list':
      case 'listId': return '所属清单';
      default: return '';
    }
  }

  private retryUncategorized(failure: FailedTaskChange): void {
    const store = this.store;
    if (!store || this.busy) { return; }
    try {
      store.retryWithoutList(failure);
      this.display(store);
      this.refresh(true);
    } catch (error) {
      this.uploadError = (error as Error).message || '无法修改所属清单。';
    }
  }

  private cancelArchiveFailure(failure: FailedTaskChange): void {
    const store = this.store;
    if (!store || this.busy) { return; }
    try {
      if (store.cancelRejectedArchive(failure)) { this.display(store, true); }
      else { this.uploadError = '该归档操作已变更，请重新选择。'; }
    } catch (_) { this.uploadError = '无法更新本机上传队列'; }
  }

  private retryTaskSync(failure?: FailedTaskChange): void {
    try {
      const store = this.store;
      if (store && this.failed > 0) {
        store.retryFailed(failure);
        this.display(store);
      }
      this.refresh(true);
    } catch (_) {
      this.uploadError = '无法更新本机上传队列';
    }
  }

  private failedOperation(kind: string): string {
    switch (kind) {
      case 'add': return '新建';
      case 'complete': return '完成状态';
      case 'remove': return '删除';
      case 'restore': return '恢复';
      case 'list-add': return '新建清单';
      case 'list-rename': return '重命名清单';
      case 'list-remove': return '删除清单';
      case 'import': return '恢复备份';
      default: return '修改';
    }
  }

  @Builder
  private lineIcon(name: string, tint: ResourceColor) {
    Image(nativeIconResource(name, tint))
      .width(name === 'next' ? 16 : name === 'search' ? 20 : 24)
      .height(name === 'next' ? 16 : name === 'search' ? 20 : 24)
      .objectFit(ImageFit.Contain).accessibilityLevel('no')
  }

  @Builder
  private syncBar() {
    Column({ space: 5 }) {
      Row({ space: 6 }) {
        Blank().width(6).height(6).borderRadius(3)
          .backgroundColor(this.failed || this.syncAuthRequired || this.uploadError ? NativeTone.dangerSolid : NativeTone.action)
        Text(this.syncLabel()).layoutWeight(1).fontSize(12).fontColor(NativeTone.secondary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.syncAuthRequired) {
          Button('重新登录', { type: ButtonType.Normal }).height(32).fontSize(11)
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.screen = AppSection.Account; })
        } else {
          if (this.failed > 0) {
            Button(this.syncExpanded ? '收起' : '详情', { type: ButtonType.Normal }).height(32).fontSize(11)
              .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
              .onClick(() => { this.syncExpanded = !this.syncExpanded; })
          }
          if (this.failed > 0 || this.uploadError) {
            Button('重试', { type: ButtonType.Normal }).height(32).fontSize(11)
              .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
              .onClick(() => { this.retryTaskSync(); })
          }
        }
      }.width('100%')
      if (this.syncExpanded && this.failed > 0) { this.syncFailureRows() }
    }.width('100%').padding({ left: 4, right: 4, top: 1, bottom: 1 })
  }

  @Builder
  private syncFailureRows() {
    Column({ space: 7 }) {
      ForEach(this.syncFailures.slice(this.syncPage * 5, this.syncPage * 5 + 5), (failure: FailedTaskChange) => {
        Row({ space: 5 }) {
          Text((failure.archived === undefined ? this.failedOperation(failure.kind) : failure.archived ? '归档' : '恢复归档') + '「' + failure.title + '」 · ' +
            (failure.field === 'listName' ? '另一端已有同名清单，请在清单管理中改名。' : failure.conflicts ? '两端修改冲突。' : failure.missingList ? '目标清单已不存在。' : this.syncFieldLabel(failure.field ?? '') ?
            '请检查' + this.syncFieldLabel(failure.field ?? '') + '。' : syncFailureAdvice(failure.status)))
            .fontSize(12).fontColor(NativeTone.danger).layoutWeight(1).maxLines(4)
          if (failure.archived === undefined && !failure.conflicts && (failure.kind === 'add' || failure.kind === 'edit') && this.tasks.some((row: Todo) => row.id === failure.taskId)) {
            Button('修改', { type: ButtonType.Normal }).fontSize(11).height(32).enabled(!this.busy)
              .onClick(() => { this.editFailedTask(failure); })
          }
          if (failure.archived !== undefined) {
            Button('取消此项', { type: ButtonType.Normal }).fontSize(11).height(32).enabled(!this.busy)
              .onClick(() => { this.cancelArchiveFailure(failure); })
          }
          if (failure.conflicts) {
            Button('解决冲突', { type: ButtonType.Normal }).fontSize(11).height(32).enabled(!this.busy)
              .onClick(() => { this.chooseTaskConflict(failure); })
          } else if (failure.missingList && (failure.kind === 'add' || failure.kind === 'edit')) {
            Button('改为未分类并重试', { type: ButtonType.Normal }).fontSize(11).height(32).enabled(!this.busy)
              .onClick(() => { this.retryUncategorized(failure); })
          } else {
            Button('重试此项', { type: ButtonType.Normal }).fontSize(11).height(32).enabled(!this.busy)
              .onClick(() => { this.retryTaskSync(failure); })
          }
        }.width('100%')
      }, (failure: FailedTaskChange) => failure.taskId + ':' + failure.time + ':' + failure.kind)
      if (this.failed > 5) {
        Row({ space: 5 }) {
          Button('上一页', { type: ButtonType.Normal }).fontSize(11).height(30).enabled(this.syncPage > 0)
            .onClick(() => { this.syncPage--; })
          Text((this.syncPage + 1).toString() + ' / ' + Math.ceil(this.failed / 5).toString())
            .fontSize(11).fontColor(NativeTone.secondary).layoutWeight(1)
          Button('下一页', { type: ButtonType.Normal }).fontSize(11).height(30).enabled((this.syncPage + 1) * 5 < this.failed)
            .onClick(() => { this.syncPage++; })
        }.width('100%')
      }
    }.width('100%')
  }

  @Builder
  private swipeDateButton(task: Todo, caption: string, choice: number) {
    Button(caption, { type: ButtonType.Normal }).fontSize(12).width(57).height('100%')
      .borderRadius(10).backgroundColor(NativeTone.accent).fontColor(NativeTone.onAction)
      .accessibilityText('改期到' + caption + ' ' + task.title).enabled(!this.busy)
      .onClick(() => { this.reschedule(task, choice); })
  }

  @Builder
  private swipeRescheduleAction(task: Todo) {
    Row({ space: 4 }) {
      this.swipeDateButton(task, '今天', 0)
      this.swipeDateButton(task, '明天', 1)
      this.swipeDateButton(task, '下周一', 2)
    }.height('100%').padding({ right: 4 })
  }

  @Builder
  private deleteAction(task: Todo) {
    Button('删除', { type: ButtonType.Normal }).fontSize(14).width(70).height('100%')
      .borderRadius(10).backgroundColor(NativeTone.dangerSolid).fontColor(NativeTone.onAction)
      .accessibilityText('删除 ' + task.title).enabled(!this.busy)
      .onClick(() => { this.removeTask(task); })
  }

  private countsFor(day: string): number {
    return this.viewCache.count(this.tasks, day);
  }

  private completedToday(): number {
    return this.viewCache.count(this.tasks, this.today, true) - this.viewCache.count(this.tasks, this.today);
  }

  private todayPercent(): number {
    const total = this.viewCache.count(this.tasks, this.today, true);
    return total ? Math.round((total - this.viewCache.count(this.tasks, this.today)) * 100 / total) : 0;
  }

  private visibleTasks(): Todo[] {
    if (this.page === '清单' && this.filter === '即将提醒') {
      const rows = this.viewCache.list(this.tasks, '', '待完成', this.query, this.today, this.selectedList);
      return rows.filter((task: Todo) => (this.reminderTimes[task.id] ?? 0) > this.upcomingNow && !task.completedAt)
        .sort((a: Todo, b: Todo) => this.reminderTimes[a.id] - this.reminderTimes[b.id]);
    }
    return this.viewCache.list(this.tasks, this.page === '日历' ? this.selectedDay : '',
      this.filter, this.query, this.today, this.selectedList);
  }

  private refreshTaskRows(property: string = ''): void {
    // Explicitly rebuild the filtered projection (ArkUI proxies can retain identity).
    if (!property || property === 'tasks') { this.viewCache.invalidateTasks(); }
    if (property === 'calendarEvents') { this.calendarView.invalidateEvents(); }
    if (!property || ['calendarEvents', 'calendarDisplay', 'today', 'page', 'filter', 'selectedList', 'query'].includes(property)) {
      const todayRows = this.calendarView.listToday(this.calendarEvents, this.today, this.calendarDisplay,
        this.page, this.filter, this.selectedList, this.query);
      if (JSON.stringify(this.todayCalendarRows) !== JSON.stringify(todayRows)) {
        this.todayCalendarRows = todayRows;
      }
    }
    if (property === 'upcomingNow' && (this.page !== '清单' || this.filter !== '即将提醒')) { return; }
    if ((property === 'calendarEvents' || property === 'calendarDisplay') && this.page !== '日历') { return; }
    if (property === 'selectedDay' && this.page !== '日历') { return; }
    if (this.page === '浏览') { return; }
    const rows = this.visibleTasks();
    if (this.page === '日历') {
      const agenda: AgendaRow[] = [];
      const dates = this.calendarWeek ? rollingWeek(this.calendarWeekStart).map((day: CalendarDay) => day.date) : [this.selectedDay];
      const groups = new Map<string, Todo[]>();
      if (this.calendarWeek) {
        dates.forEach((date: string) => groups.set(date, []));
        this.tasks.forEach((task: Todo) => {
          if (task.dueDate) { groups.get(task.dueDate)?.push(task); }
        });
      }
      for (const date of dates) {
        const tasks = this.calendarWeek ? (groups.get(date) ?? []).sort(compareTasks) : rows;
        agenda.push(...dayAgenda(tasks, this.calendarDisplay ? this.calendarView.day(this.calendarEvents, date) : [], date, this.reminderTimes));
      }
      this.agendaRowsSource.replace(agenda, property === 'today' || property === 'lists');
      this.agendaRowCount = agenda.length;
    } else {
      this.taskRowsSource.replace(rows, property === 'today' || property === 'lists');
    }
    this.visibleRowCount = rows.length;
  }

  private taskRowKey(task: Todo): string {
    return JSON.stringify([task.id, task.updatedAt, task.dueDate, task.listId, task.tags ?? [], task.title, task.notes, task.priority, task.completedAt, task.repeat, task.repeatWorkdays, task.repeatAnchor]);
  }

  private selectDay(day: CalendarDay): void {
    this.selectedDay = day.date;
  }

  private holidayMark(key: string): string {
    return this.holidays?.mark(key) ?? '';
  }

  private systemCalendarCount(day: string): number {
    return this.calendarDisplay ? this.calendarView.day(this.calendarEvents, day).length : 0;
  }

  private resetLocalCalendarRead(): void {
    this.calendarEvents = [];
    this.calendarLocalPhase = 'unread';
    this.calendarLocalReadAt = 0;
    this.calendarRecurringIncomplete = false;
    this.calendarView = new CalendarReadView();
  }

  private browseDays(): BrowseDay[] {
    return this.calendarView.browse(this.viewCache.browse(this.tasks, this.browseQuery, this.today),
      this.calendarDisplay ? this.calendarEvents : this.noCalendarEvents, this.today, this.browseQuery,
      this.calendarShare?.coverage(fromDateKey(this.today)));
  }

  private browseIndex(): number {
    const days = this.browseDays();
    if (this.railSource !== days || this.railKey !== this.browseKey || this.railToday !== this.today) {
      const previous = days.findIndex((day: TaskDay) => day.key === this.browseKey);
      this.railIndex = previous >= 0 ? previous : days.findIndex((day: TaskDay) => day.key === this.today);
      this.railSource = days;
      this.railKey = this.browseKey;
      this.railToday = this.today;
    }
    return this.railIndex;
  }

  private selectBrowseIndex(index: number): void {
    const day = this.browseDays()[index];
    if (day) { this.browseKey = day.key; }
  }

  private dayDescription(key: string): string {
    return this.holidays?.describe(key) ?? '';
  }

  @Builder
  private todaySummary() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Text(dayTitle(this.today) + ' · 周' + '日一二三四五六'.charAt(fromDateKey(this.today).getDay()))
            .fontSize(13).fontColor(NativeTone.summarySecondary).maxLines(1)
          Row({ space: 6 }) {
            Text(this.countsFor(this.today).toString()).fontSize(36)
              .fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
            Text('项今日到期未完成').fontSize(13).fontColor(NativeTone.summarySecondary)
              .padding({ bottom: 5 }).layoutWeight(1)
          }.alignItems(VerticalAlign.Bottom).width('100%')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Stack({ alignContent: Alignment.Center }) {
          Progress({ value: this.todayPercent(), total: 100, type: ProgressType.Ring })
            .width(70).height(70).color(NativeTone.accent).backgroundColor(NativeTone.summaryTrack).style({ strokeWidth: 5 })
          Text(this.todayPercent().toString() + '%').fontSize(17).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
        }.accessibilityText('今日到期任务完成率 ' + this.todayPercent().toString() + '%')
      }.width('100%')
      Divider().color(NativeTone.summaryDivider).strokeWidth(1)
      Row({ space: 3 }) {
        Text('今日到期已完成 ' + this.completedToday().toString() + '/' + this.viewCache.count(this.tasks, this.today, true).toString())
          .fontSize(12).fontColor(NativeTone.summarySecondary).layoutWeight(1)
        Text('查看今日').fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
        this.lineIcon('next', NativeTone.accent)
      }.width('100%')
    }.padding({ left: 16, right: 16, top: 14, bottom: 12 }).width('100%').borderRadius(18)
      .linearGradient({ angle: 115, colors: [[NativeTone.summaryStart, 0], [NativeTone.summaryEnd, 1]] })
      .onClick(() => { this.selectedList = ''; this.filter = '今天'; this.query = ''; })
  }

  @Builder
  private filters() {
    Scroll() {
      Row({ space: 7 }) {
        ForEach(['全部', '今天', '待完成', '逾期', '即将提醒', '重要', '紧急', '已完成'], (label: string) => {
          Button(label, { type: ButtonType.Normal }).height(38).borderRadius(13)
            .fontSize(13).padding({ left: 12, right: 12 })
            .fontWeight(this.filter === label ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(this.filter === label ? NativeTone.onAction : NativeTone.secondary)
            .backgroundColor(this.filter === label ? NativeTone.action : NativeTone.quiet)
            .accessibilityText(label + (this.filter === label ? '，已选中' : ''))
            .onClick(() => { this.selectedList = ''; this.filter = label; this.query = ''; })
        }, (label: string) => label)
      }.padding({ top: 2, bottom: 3 })
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
  }

  private copyTask(task: Todo): void {
    if (this.busy) { return; }
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    if (!current) { return; }
    const draft = copyTaskDraft(current);
    this.openEditor(null);
    this.editorCopy = true;
    this.editorTitle = draft.title ?? '';
    this.editorNotes = draft.notes ?? '';
    this.editorTags = (draft.tags ?? []).join('，');
    this.editorPriority = draft.priority ?? 0;
    this.editorDate = draft.dueDate ?? '';
    this.editorList = draft.listId ?? '';
    this.editorRepeat = 'none';
    this.editorWorkdays = false;
  }

  private async moveTask(task: Todo, listId: string | null): Promise<void> {
    const store = this.store;
    if (!store || this.busy || !this.listSupport) { return; }
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    if (!current || (current.listId ?? null) === listId) { return; }
    if (listId && !this.lists.some((list: TodoList) => list.id === listId)) {
      this.getUIContext().getPromptAction().showToast({ message: '这份清单已不存在，请重新选择。' });
      return;
    }
    await this.quickEdit(store, current, { listId: listId }, '移动');
  }

  private async quickEdit(store: TaskStore, task: Todo, fields: TaskFields, label: string): Promise<void> {
    const saved = await this.commitLocalChange(store, { kind: 'edit', taskId: task.id, time: new Date().toISOString(), fields: fields });
    if (this.store !== store) { return; }
    if (saved) { this.scheduleLocalFollowup(store); }
    else { this.getUIContext().getPromptAction().showToast({ message: label + '未保存，已恢复，请重试。' }); }
  }

  private changePriority(task: Todo, priority: number): void {
    const store = this.store;
    const current = this.tasks.find((row: Todo) => row.id === task.id);
    if (!store || this.busy || !current || current.completedAt || current.priority === priority) { return; }
    this.quickEdit(store, current, { priority: priority }, '优先级');
  }

  private moveIntoSelectedList(ids: string[]): string {
    const store = this.store;
    if (!store || this.busy || !this.bulkMoveTarget) { return '暂时无法移动，请重试。'; }
    if (!this.lists.some((list: TodoList) => list.id === this.bulkMoveTarget)) { return '目标清单已不存在。'; }
    let count: number;
    try {
      count = store.bulkMoveToList(ids, this.bulkMoveTarget);
    } catch (_) {
      return '未能保存这批移动，请重试。';
    }
    if (!count) { return '有待办已移动或删除，请重新核对所选待办。'; }
    this.bulkMoveTarget = '';
    this.display(store, true);
    this.getUIContext().getPromptAction().showToast({ message: '已移入 ' + count.toString() + ' 项待办。' });
    return '';
  }

  @Builder
  private quickReschedulePanel(task: Todo) {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text('改期').fontSize(19).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink)
          Text(task.title).fontSize(12).fontColor(NativeTone.secondary).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button('取消', { type: ButtonType.Normal }).height(36).fontSize(13).borderRadius(8)
          .fontColor(NativeTone.secondary).backgroundColor(NativeTone.subduedSurface).onClick(() => { this.quickRescheduleTask = null; });
      }.width('100%')
      Row({ space: 6 }) {
        ForEach(quickRescheduleDays(this.quickRescheduleBase || this.today), (day: RescheduleDay) => {
          Button({ type: ButtonType.Normal }) {
            Column({ space: 3 }) {
              Text(day.caption).fontSize(11).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
              Text(day.shortDate).fontSize(17).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink)
              Text(day.weekday).fontSize(10).fontColor(NativeTone.secondary)
            }.width('100%')
          }.layoutWeight(1).height(68).padding(0).borderRadius(10)
            .backgroundColor(task.dueDate === day.date ? NativeTone.quiet : NativeTone.quiet)
            .enabled(!this.busy && task.dueDate !== day.date)
            .accessibilityText(day.caption + '，' + dayTitle(day.date) + '，' + day.weekday +
              (task.dueDate === day.date ? '，当前到期日' : ''))
            .onClick(() => {
              if (this.rescheduleTo(task, day.date)) { this.quickRescheduleTask = null; }
            });
        }, (day: RescheduleDay) => day.date)
      }.width('100%')
      Button({ type: ButtonType.Normal }) {
        Row() {
          Text('选择其他日期').fontSize(13).fontColor(NativeTone.accent).layoutWeight(1)
          Text('›').fontSize(20).fontColor(NativeTone.muted)
        }.width('100%')
      }.width('100%').height(36).padding({ left: 10, right: 10 }).borderRadius(8).backgroundColor(NativeTone.subduedSurface)
        .enabled(!this.busy).onClick(() => {
          this.quickRescheduleTask = null;
          this.chooseQuickDate(task);
        });
    }.width('100%').constraintSize({ maxWidth: 420 }).padding(16).borderRadius(18).backgroundColor(NativeTone.surface)
  }

  @Builder
  private dateChoices(task: Todo) {
    Menu() {
      MenuItem({ content: '今天' }).onClick(() => { this.reschedule(task, 0); })
      MenuItem({ content: '明天' }).onClick(() => { this.reschedule(task, 1); })
      MenuItem({ content: '下周一' }).onClick(() => { this.reschedule(task, 2); })
      MenuItem({ content: '选其他日期' }).onClick(() => { this.chooseQuickDate(task); })
    }
  }

  private chooseQuickDate(task: Todo): void {
    if (this.busy || task.completedAt) { return; }
    this.getUIContext().showDatePickerDialog({
      selected: fromDateKey(task.dueDate ?? this.today),
      onAccept: (value: DatePickerResult) => {
        if (value.year !== undefined && value.month !== undefined && value.day !== undefined) {
          this.rescheduleTo(task, dateKey(new Date(value.year, value.month, value.day)));
        }
      }
    });
  }

  @Builder
  private priorityChoices(task: Todo) {
    Menu() {
      ForEach(['普通', '重要', '紧急'], (label: string, index: number) => {
        MenuItem({ content: label }).selected(task.priority === index)
          .onClick(() => { this.changePriority(task, index); })
      }, (label: string) => label)
    }
  }

  @Builder
  private listChoices(task: Todo) {
    Menu() {
      MenuItem({ content: '未分类' }).selected(!task.listId)
        .onClick(() => { this.moveTask(task, null); })
      ForEach(this.lists, (list: TodoList) => {
        MenuItem({ content: list.name }).selected(task.listId === list.id)
          .onClick(() => { this.moveTask(task, list.id); })
      }, (list: TodoList) => list.id)
    }
  }

  @Builder
  private taskActions(task: Todo) {
    Menu() {
      if (!task.completedAt) {
        MenuItem({ content: '改期', builder: () => { this.dateChoices(task); } }).enabled(!this.busy)
        MenuItem({ content: '设置优先级', builder: () => { this.priorityChoices(task); } }).enabled(!this.busy)
      }
      if (task.completedAt && this.archiveSupport) {
        MenuItem({ content: '归档已完成待办' }).enabled(!this.busy).onClick(() => { this.setArchived([task.id], true); })
      }
      if (this.listSupport) {
        MenuItem({ content: '移动清单', builder: () => { this.listChoices(task); } }).enabled(!this.busy)
      }
      MenuItem({ content: '专注计时' }).enabled(!this.busy && this.focusStorage !== null).onClick(() => { this.focusPanelTask = task; })
      MenuItem({ content: '复制' }).enabled(!this.busy).onClick(() => { this.copyTask(task); })
    }
  }

  @Builder
  private taskRow(task: Todo, browse: boolean = false) {
    Row({ space: 2 }) {
      Checkbox({ name: task.id }).select(!!task.completedAt).selectedColor(NativeTone.action)
        .width(25).height(25).margin({ left: 11, right: 8 }).enabled(!this.busy)
        .accessibilityText(task.completedAt ? '重新打开 ' + task.title : '完成 ' + task.title)
        .onChange((checked: boolean) => {
          if (checked !== !!task.completedAt) { this.setDone(task); }
        })
      Column({ space: 5 }) {
        Column({ space: 5 }) {
          Row({ space: 6 }) {
            if (task.priority > 0 && !task.completedAt) {
              Text(task.priority === 2 ? '紧急' : '重要').fontSize(10).fontWeight(FontWeight.Medium)
                .fontColor(task.priority === 2 ? NativeTone.danger : NativeTone.warning)
                .backgroundColor(task.priority === 2 ? NativeTone.dangerFill : NativeTone.warningFill)
                .borderRadius(5).padding({ left: 5, right: 5, top: 2, bottom: 2 })
            }
            Text(task.title).fontSize(16).fontWeight(task.completedAt ? FontWeight.Regular : FontWeight.Medium)
              .fontColor(task.completedAt ? NativeTone.secondary : NativeTone.ink).layoutWeight(1).maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .decoration({ type: task.completedAt ? TextDecorationType.LineThrough : TextDecorationType.None })
            this.lineIcon('next', NativeTone.secondary)
          }.width('100%')
          if (task.dueDate || task.listId) {
            Row({ space: 8 }) {
              if (task.dueDate) {
                Text(dueLabel(task, this.today)).fontSize(12)
                  .fontColor(isOverdue(task, this.today) ? NativeTone.danger : NativeTone.secondary)
              }
              if (task.listId) {
                Text(this.listName(task.listId)).fontSize(11).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
                  .maxLines(1).constraintSize({ maxWidth: '48%' }).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 }).backgroundColor(NativeTone.selected).borderRadius(5)
              }
            }.width('100%')
          }
          if ((task.tags ?? []).length) {
            Row({ space: 5 }) {
              ForEach((task.tags ?? []).slice(0, 2), (tag: string) => {
                Button('#' + tag, { type: ButtonType.Normal }).height(25).fontSize(11)
                  .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).borderRadius(6)
                  .padding({ left: 5, right: 5 }).constraintSize({ maxWidth: '43%' })
                  .onClick(() => { this.showDrawerFilter('tag:' + tag); })
              }, (tag: string) => tag)
              if ((task.tags ?? []).length > 2) {
                Text('+' + ((task.tags ?? []).length - 2).toString()).fontSize(11).fontColor(NativeTone.secondary)
              }
            }.width('100%')
          }
          if (task.repeat && task.repeat !== 'none') {
            Text(task.repeatWorkdays ? '工作日重复' : task.repeat === 'weekly' ? '每周重复' : task.repeat === 'monthly' ? '每月重复' : '每天重复').fontSize(11).fontColor(NativeTone.secondary).maxLines(1)
          }
          if (task.notes) {
            Text(task.notes).fontSize(13).fontColor(NativeTone.secondary).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.alignItems(HorizontalAlign.Start).width('100%')
          .onClick(() => { this.openEditor(task); })
          .bindContextMenu(() => { this.taskActions(task); }, ResponseType.LongPress)
        if (this.page === '清单' && this.reminderCaption(task)) {
          Button(this.reminderCaption(task), { type: ButtonType.Normal }).height(29).fontSize(11)
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
            .bindMenu(() => { this.reminderActions(task); })
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        .padding({ top: 12, bottom: 12, right: 10 })
      if (canQuickReschedule(task, this.today)) {
        Button('改期', { type: ButtonType.Normal }).height(44).fontSize(12).borderRadius(22).margin({ right: 8 })
          .constraintSize({ minWidth: 48 }).padding({ left: 8, right: 8 })
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
          .accessibilityText('为 ' + task.title + ' 选择新的到期日')
          .onClick(() => { this.openQuickReschedule(task.id); })
      }
    }.width('100%').constraintSize({ minHeight: 64 }).borderRadius(browse ? 0 : 14)
      .backgroundColor(browse ? Color.Transparent : task.completedAt ? NativeTone.subduedSurface : NativeTone.surface)
      .border({ width: browse ? 0 : 1, color: NativeTone.border })
  }

  @Builder
  private calendarLunarLine(date: string, selected: boolean, active: boolean) {
    Text(lunarLabel(date).term || lunarLabel(date).day)
      .fontSize(10).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .fontColor(selected ? NativeTone.onAction : lunarLabel(date).term ? NativeTone.accent : active ? NativeTone.secondary : NativeTone.muted)
  }

  private upcomingEvent(): SharedCalendarEvent | null {
    return this.calendarView.next(this.calendarEvents, this.upcomingNow);
  }

  private localCalendarCaption(hasEvent: boolean): string {
    return calendarLocalCaption(this.calendarLocalPhase, hasEvent, this.calendarRecurringIncomplete);
  }

  @Builder
  private upcomingCalendar(event: SharedCalendarEvent | null) {
    Column({ space: 5 }) {
      Text('下一项系统日程 · 只读').fontSize(12).fontColor(NativeTone.secondary).width('100%')
      if (event) {
        Text(event.title).fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor(NativeTone.ink).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 8 }) {
          Text(upcomingTime(event.startMs, this.upcomingNow))
            .fontSize(13).fontColor(NativeTone.secondary).layoutWeight(1)
          Text(eventCountdown(event.startMs, this.upcomingNow))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
        }.width('100%')
      }
      if (this.localCalendarCaption(!!event)) {
        Row({ space: 8 }) {
          Text(this.localCalendarCaption(!!event)).fontSize(12).fontColor(NativeTone.secondary).layoutWeight(1)
          if (this.calendarLocalPhase !== 'ready' && this.calendarLocalPhase !== 'reading') {
            Button(this.calendarNeedsReadPermission ? '日历设置' : '重试', { type: ButtonType.Normal })
              .height(31).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
              .enabled(!this.calendarBusy).onClick(() => {
                if (this.calendarNeedsReadPermission) { this.screen = AppSection.CalendarShare; }
                else { this.refreshCalendar(true); }
              })
          }
        }.width('100%')
        if (this.calendarLocalReadAt > 0 && this.calendarLocalPhase !== 'ready') {
          Text((this.calendarLocalPhase === 'partial' ? '读取时间 ' : '上次读取 ') +
            upcomingTime(this.calendarLocalReadAt, this.upcomingNow))
            .fontSize(11).fontColor(NativeTone.secondary).width('100%').maxLines(1)
        }
      }
    }.width('100%').padding(14).borderRadius(14).backgroundColor(NativeTone.selected)
  }

  private moveCalendar(direction: number): void {
    if (this.calendarWeek) {
      this.calendarWeekStart = shiftDay(this.calendarWeekStart, direction * 7);
      this.selectedDay = this.calendarWeekStart;
    } else { this.selectedDay = moveMonth(this.selectedDay, direction); }
  }

  @Builder
  private calendar() {
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        Button('月视图', { type: ButtonType.Normal }).height(34).layoutWeight(1).fontSize(13).borderRadius(10)
          .fontColor(this.calendarWeek ? NativeTone.accent : NativeTone.onAction).backgroundColor(this.calendarWeek ? Color.Transparent : NativeTone.action)
          .onClick(() => { this.calendarWeek = false; })
        Button('周视图', { type: ButtonType.Normal }).height(34).layoutWeight(1).fontSize(13).borderRadius(10)
          .fontColor(this.calendarWeek ? NativeTone.onAction : NativeTone.accent).backgroundColor(this.calendarWeek ? NativeTone.action : Color.Transparent)
          .onClick(() => { this.calendarWeekStart = this.selectedDay; this.calendarWeek = true; })
      }.width('100%').padding(3).borderRadius(13).backgroundColor(NativeTone.quiet)
      Row({ space: 6 }) {
        Text(this.calendarWeek ? dayTitle(weekMonday(this.calendarWeekStart)) + '–' + dayTitle(shiftDay(weekMonday(this.calendarWeekStart), 6)) : monthTitle(this.selectedDay)).fontSize(19).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
          .layoutWeight(1)
        Button('‹', { type: ButtonType.Normal }).width(38).height(39).fontSize(23)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).borderRadius(10).accessibilityText(this.calendarWeek ? '上周' : '上个月')
          .onClick(() => { this.moveCalendar(-1); })
        Button('今天', { type: ButtonType.Normal }).height(39).fontSize(12)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).borderRadius(10)
          .onClick(() => { this.selectedDay = this.today; this.calendarWeekStart = this.today; })
        Button('›', { type: ButtonType.Normal }).width(38).height(39).fontSize(23)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).borderRadius(10).accessibilityText(this.calendarWeek ? '下周' : '下个月')
          .onClick(() => { this.moveCalendar(1); })
      }.width('100%')
      Row() {
        ForEach(['一', '二', '三', '四', '五', '六', '日'], (label: string) => {
          Text(label).fontSize(12).fontColor(NativeTone.secondary).textAlign(TextAlign.Center).layoutWeight(1)
        }, (label: string) => label)
      }.width('100%')
      ForEach(this.calendarWeek ? [calendarWeekDays(this.calendarWeekStart)] : this.calendarView.monthWeeks(this.selectedDay), (week: CalendarDay[]) => {
        Row() {
          ForEach(week, (day: CalendarDay) => {
            Column({ space: 3 }) {
              Text(day.number.toString()).fontSize(14).fontWeight(day.date === this.today ? FontWeight.Bold : FontWeight.Regular)
                .fontColor(day.date === this.selectedDay ? NativeTone.onAction : day.thisMonth ? NativeTone.ink : NativeTone.muted)
              this.calendarLunarLine(day.date, day.date === this.selectedDay, day.thisMonth)
              Row({ space: 3 }) {
                if (this.holidayMark(day.date)) {
                  Text(this.holidayMark(day.date)).fontSize(10).fontWeight(FontWeight.Medium)
                    .fontColor(this.holidayMark(day.date) === '休' ? NativeTone.holidayInk : NativeTone.holidayWorkInk)
                    .backgroundColor(this.holidayMark(day.date) === '休' ? NativeTone.holidayFill : NativeTone.holidayWorkFill)
                    .borderRadius(3).padding({ left: 2, right: 2 })
                }
                if (this.viewCache.count(this.tasks, day.date, true) > 0) {
                  Blank().width(6).height(6).borderRadius(3)
                    .backgroundColor(day.date === this.selectedDay ? NativeTone.calendarSelectedTask : NativeTone.accent)
                }
                if (this.systemCalendarCount(day.date) > 0) {
                  Blank().width(6).height(6).borderRadius(3)
                    .backgroundColor(day.date === this.selectedDay ? NativeTone.calendarSelectedEvent : NativeTone.calendarInk)
                }
              }.height(12).justifyContent(FlexAlign.Center)
            }.justifyContent(FlexAlign.Center).height(55).layoutWeight(1).borderRadius(8)
              .backgroundColor(day.date === this.selectedDay ? NativeTone.action : day.date === this.today ? NativeTone.selected : Color.Transparent)
              .accessibilityText(dayTitle(day.date) + '，' + lunarLabel(day.date).full + '，' + lunarLabel(day.date).term + '，' + this.dayDescription(day.date) + '，' +
                this.viewCache.count(this.tasks, day.date, true).toString() + ' 项待办' +
                (this.calendarDisplay ? '，' + this.systemCalendarCount(day.date).toString() + ' 条系统日程' : ''))
              .onClick(() => { this.selectDay(day); })
          }, (day: CalendarDay) => day.date)
        }.width('100%')
      }, (week: CalendarDay[]) => week[0].date)
      if (this.holidays?.covers(this.selectedDay)) {
        Text('休 放假  ·  班 调休上班').fontSize(11).fontColor(NativeTone.secondary).width('100%').padding({ top: 3 })
      } else {
        Text('本版本内置 2025–2027 年放假及调休安排').fontSize(11).fontColor(NativeTone.secondary)
          .width('100%').padding({ top: 3 })
      }
      Row({ space: 12 }) {
        Text('● 我的待办').fontSize(11).fontColor(NativeTone.accent)
        if (this.calendarDisplay) {
          Text('● 系统日程').fontSize(11).fontColor(NativeTone.calendarInk)
        }
      }.width('100%')
      if (lunarLabel(this.selectedDay).full) {
        Text('农历 ' + lunarLabel(this.selectedDay).full +
          (lunarLabel(this.selectedDay).term ? ' · ' + lunarLabel(this.selectedDay).term : ''))
          .fontSize(12).fontColor(NativeTone.secondary).width('100%')
      }
      if (this.dayDescription(this.selectedDay)) {
        Text(this.dayDescription(this.selectedDay)).fontSize(12).fontColor(NativeTone.warning).width('100%')
      }
    }.width('100%').padding(12).borderRadius(16).backgroundColor(NativeTone.surface)
      .border({ width: 1, color: NativeTone.border })
      .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 24 })
        .onActionEnd((event: GestureEvent) => {
          if (Math.abs(event.offsetX) >= 50) { this.moveCalendar(event.offsetX < 0 ? 1 : -1); }
        }))
  }

  private rememberOffset(scroller: Scroller, destination: string): void {
    const position = scroller.currentOffset().yOffset;
    if (!Number.isFinite(position) || position < 0) { return; }
    if (destination === '日历') { this.calendarOffset = position; }
    else if (destination === '浏览') { this.timelineOffset = position; }
    else { this.listOffset = position; }
  }

  private restoreOffset(scroller: Scroller, destination: string): void {
    const offset = destination === '日历' ? this.calendarOffset :
      destination === '浏览' ? this.timelineOffset : this.listOffset;
    if (offset <= 0) { return; }
    setTimeout(() => {
      if (this.page === destination && !this.editorOpen && this.screen === AppSection.Main &&
        (destination !== '浏览' || !this.browseCards)) {
        scroller.scrollTo({ xOffset: 0, yOffset: offset, animation: false });
      }
    }, 0);
  }

  private changePage(label: string): void {
    if (this.page === label) { return; }
    const started = Date.now();
    if (this.page === '日历') { this.rememberOffset(this.calendarScroller, this.page); }
    else if (this.page === '清单') { this.rememberOffset(this.listScroller, this.page); }
    else if (!this.browseCards) { this.rememberOffset(this.timelineScroller, this.page); }
    this.page = label;
    this.afterLocalFrame(() => {
      hilog.info(0x0000, 'SuishenTiming', '%{public}s %{public}s %{public}dms', 'page-switch', 'rendered', Date.now() - started);
    }).catch(() => {});
  }

  @Builder
  private workList(section: string, scroller: Scroller) {
    Refresh({ refreshing: $$this.refreshing }) {
      List({ space: 8, scroller: scroller }) {
        if (section === '日历') {
          if (this.calendarDisplay) {
            ListItem() { this.upcomingCalendar(this.upcomingEvent()) }
          }
          ListItem() { this.calendar() }
        } else {
          ListItem() { this.todaySummary() }
          ListItem() {
            Row({ space: 3 }) {
              this.lineIcon('search', NativeTone.secondary)
              TextInput({ placeholder: '搜索标题和备注（含已完成）', text: this.query })
                .height(44).layoutWeight(1).fontSize(14).backgroundColor(Color.Transparent)
                .padding({ left: 4, right: 8 }).onChange((value: string) => { this.query = value; })
            }.width('100%').padding({ left: 10, right: 5 }).borderRadius(14).backgroundColor(NativeTone.surface).border({ width: 1, color: NativeTone.border })
          }
          ListItem() { this.filters() }
          if (this.todayCalendarRows.length > 0) {
            ListItem() {
              Row() {
                Text('今日日程').fontSize(18).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).layoutWeight(1)
                Text(this.todayCalendarRows.length.toString() + ' 项 · 只读')
                  .fontSize(12).fontColor(NativeTone.calendarInk)
              }.width('100%').padding({ top: 8, bottom: 3 })
            }
            ForEach(this.todayCalendarRows, (event: SharedCalendarEvent) => {
              ListItem() { this.calendarEventRow(event, this.today) }
            }, (event: SharedCalendarEvent) => JSON.stringify([this.today, event.id, event.title,
              event.startMs, event.endMs, event.allDay, event.allDayStart, event.allDayEnd]))
          }
          if (this.tasks.some((task: Todo) => !task.completedAt)) {
            ListItem() {
              Row() {
                Blank()
                Button('批量操作', { type: ButtonType.Normal }).height(34).fontSize(12).borderRadius(9)
                  .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
                  .onClick(() => { this.openBulkReschedule(); })
              }.width('100%')
            }
          }
        }
        ListItem() {
          Row() {
            Text(section === '日历' ? (this.calendarWeek ? '未来7天 · 日程与待办' : dayTitle(this.selectedDay) + ' · 日程与待办') : this.query.trim() ? '搜索结果' :
              this.selectedList ? this.listName(this.selectedList) : this.filter === '全部' ? '全部待办' :
                 this.filter.startsWith('tag:') ? '#' + this.filter.slice(4) : this.filter)
              .fontSize(18).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).layoutWeight(1)
            Text((section === '日历' ? this.agendaRowCount : this.visibleRowCount).toString() + ' 项').fontSize(12).fontColor(NativeTone.accent)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 }).borderRadius(10).backgroundColor(NativeTone.selected)
            if (section === '清单' && this.selectedList && this.listSupport) {
              Button('批量加入', { type: ButtonType.Normal }).height(33).fontSize(12).borderRadius(8)
                .margin({ left: 8 }).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
                .onClick(() => {
                  this.rememberOffset(this.listScroller, this.page);
                  this.quickOpen = false;
                  this.openBulkReschedule(false, 'move');
                });
            }
          }.width('100%').padding({ top: 8, bottom: 3 })
        }
        if ((section === '日历' ? this.agendaRowCount : this.visibleRowCount) === 0) {
          ListItem() {
            Text(this.ready ? (section === '日历' ? (this.calendarWeek ? '这7天没有日程或待办' : '当天没有日程或待办') : '这里暂无待办') : '下拉从云端加载待办')
              .fontSize(14).fontColor(NativeTone.secondary).width('100%').padding(14)
              .backgroundColor(NativeTone.surface).borderRadius(12)
          }
        } else if (section === '日历') {
          LazyForEach(this.agendaRowsSource, (item: AgendaRow) => {
            if (item.task) {
              ListItem() {
                Column({ space: 0 }) {
                  Text((this.calendarWeek ? dayTitle(item.date) + ' · ' : '') + '● 我的待办' + (item.timeLabel ? ' · 提醒 ' + item.timeLabel : ' · 未设时间'))
                    .fontSize(11).fontColor(NativeTone.accent).width('100%').padding({ left: 13, top: 10 })
                  this.taskRow(item.task)
                }.width('100%').borderRadius(12).backgroundColor(NativeTone.surface)
              }.swipeAction({ start: item.task.completedAt ? undefined : () => { this.swipeRescheduleAction(item.task as Todo); },
                end: () => { this.deleteAction(item.task as Todo); }, edgeEffect: SwipeEdgeEffect.None })
            } else if (item.event) {
              ListItem() {
                Column({ space: 2 }) {
                  if (this.calendarWeek) { Text(dayTitle(item.date)).fontSize(12).fontColor(NativeTone.calendarInk).width('100%').padding({ left: 13, top: 6 }) }
                  this.calendarEventRow(item.event, item.date)
                }.width('100%').backgroundColor(NativeTone.surface).borderRadius(12)
              }
            }
          }, (item: AgendaRow) => item.key)
        } else {
          LazyForEach(this.taskRowsSource, (task: Todo) => {
            ListItem() { this.taskRow(task) }
              .swipeAction({ start: task.completedAt ? undefined : () => { this.swipeRescheduleAction(task); },
                end: () => { this.deleteAction(task); }, edgeEffect: SwipeEdgeEffect.None })
          }, (task: Todo) => this.taskRowKey(task))
        }

      }.width('100%').height('100%').scrollBar(BarState.Off).contentEndOffset(64)
        .onAppear(() => { this.restoreOffset(scroller, section); })
        .onScrollStop(() => { this.rememberOffset(scroller, section); })
    }.width('100%').layoutWeight(1).onRefreshing(() => { this.refresh(true); })
  }

  @Builder
  private calendarEventRow(event: SharedCalendarEvent, date: string) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text('系统日程 · 只读 · ' + eventTimeLabel(event, date)).fontSize(12).fontColor(NativeTone.calendarInk).width('100%')
        Text(event.title).fontSize(15).fontColor(NativeTone.ink).width('100%').maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').padding(12).borderRadius(12).backgroundColor(NativeTone.calendarFill)
  }

  @Builder
  private timelineHeader(day: TaskDay) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(day.key === '~' ? '未设到期日' : dayTitle(day.key))
          .fontSize(20).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
        if (day.key !== '~') {
          Text(cardDateLabel(day.key, this.today)).fontSize(12).fontColor(NativeTone.secondary).width('100%')
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Column({ space: 4 }) {
        Text((day.tasks.length - day.completed).toString() + ' 项待完成')
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
        Text('已完成 ' + day.completed.toString() + '/' + day.tasks.length.toString())
          .fontSize(11).fontColor(NativeTone.secondary)
      }.alignItems(HorizontalAlign.End)
    }.width('100%').padding({ left: 14, right: 14, top: 14, bottom: 12 }).backgroundColor(NativeTone.selected)
  }

  @Builder
  private browseHeader(day: TaskDay) {
    Column({ space: 9 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          if (day.key !== '~') {
            Text(dayTitle(day.key)).fontSize(23).fontWeight(FontWeight.Medium)
              .fontColor(NativeTone.ink).width('100%').maxLines(1)
            Text(cardDateLabel(day.key, this.today)).fontSize(12).fontColor(NativeTone.secondary).width('100%')
          } else {
            Text('未设到期日').fontSize(23).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Column({ space: 5 }) {
          Text((day.tasks.length - day.completed).toString()).fontSize(24)
            .fontWeight(FontWeight.Medium).fontColor(NativeTone.accent)
          Text('待完成').fontSize(12).fontColor(NativeTone.secondary)
        }.alignItems(HorizontalAlign.End)
      }.width('100%')
      Row({ space: 10 }) {
        if (day.tasks.length > 0) {
          Progress({ value: day.completed, total: day.tasks.length, type: ProgressType.Linear })
            .layoutWeight(1).color(NativeTone.accent).backgroundColor(NativeTone.summaryTrack).style({ strokeWidth: 4 })
            .accessibilityText('完成进度 ' + day.completed.toString() + ' / ' + day.tasks.length.toString())
          Text('已完成 ' + day.completed.toString() + '/' + day.tasks.length.toString())
            .fontSize(12).fontColor(NativeTone.secondary)
        } else {
          Text('暂无待办').fontSize(13).fontColor(NativeTone.secondary).layoutWeight(1)
        }
      }.width('100%')
      Divider().color(NativeTone.summaryDivider).strokeWidth(1)
    }.width('100%').padding({ left: 14, right: 14, top: 13, bottom: 8 }).backgroundColor(NativeTone.summaryStart)
  }

  private railLabel(day: BrowseDay): string {
    if (day.key === '~') { return '未定'; }
    if (day.key === this.today) { return '今天'; }
    return '周' + '日一二三四五六'.charAt(fromDateKey(day.key).getDay());
  }

  private railDate(day: BrowseDay): string {
    if (day.key === '~') { return '—'; }
    const date = fromDateKey(day.key);
    return (date.getMonth() + 1).toString() + '/' + date.getDate().toString();
  }

  private railDays(): BrowseDay[] {
    const days = this.browseDays();
    const start = browseRailWindow(days.length, this.browseIndex());
    return days.slice(start, start + 5);
  }

  private isSelectedBrowseDay(key: string): boolean {
    return key === this.browseDays()[this.browseIndex()]?.key;
  }

  @Builder
  private browseRail() {
    Row({ space: 4 }) {
      Button('‹', { type: ButtonType.Normal }).width(32).height(50).padding(0).borderRadius(10)
        .fontSize(24).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).accessibilityText('上一组')
        .enabled(this.browseIndex() > 0).onClick(() => { this.selectBrowseIndex(this.browseIndex() - 1); })
      ForEach(this.railDays(), (day: BrowseDay) => {
        Button({ type: ButtonType.Normal }) {
          Column({ space: 4 }) {
            Text(this.railLabel(day)).fontSize(11)
              .fontColor(this.isSelectedBrowseDay(day.key) ? NativeTone.onAction : NativeTone.secondary)
            Text(this.railDate(day)).fontSize(15).fontWeight(FontWeight.Medium).maxLines(1)
              .fontColor(this.isSelectedBrowseDay(day.key) ? NativeTone.onAction : NativeTone.ink)
          }.width('100%')
        }.layoutWeight(1).height(50).padding(0).borderRadius(10)
          .backgroundColor(this.isSelectedBrowseDay(day.key) ? NativeTone.action : NativeTone.subduedSurface)
          .accessibilityText(this.railLabel(day) + ' ' + this.railDate(day))
          .onClick(() => { this.browseKey = day.key; })
      }, (day: BrowseDay) => day.key)
      Button('›', { type: ButtonType.Normal }).width(32).height(50).padding(0).borderRadius(10)
        .fontSize(24).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).accessibilityText('下一组')
        .enabled(this.browseIndex() + 1 < this.browseDays().length)
        .onClick(() => { this.selectBrowseIndex(this.browseIndex() + 1); })
    }.width('100%')
  }

  private restoreCardOffset(key: string, scroller: Scroller): void {
    const offset = this.cardOffsets.get(key) ?? 0;
    if (offset <= 0) { return; }
    setTimeout(() => {
      if (this.page === '浏览' && this.browseCards) {
        scroller.scrollTo({ xOffset: 0, yOffset: offset, animation: false });
      }
    }, 0);
  }

  private rememberCardOffset(key: string, scroller: Scroller): void {
    const offset = scroller.currentOffset().yOffset;
    if (!Number.isFinite(offset) || offset < 0) { return; }
    this.cardOffsets.delete(key);
    if (offset > 0) { this.cardOffsets.set(key, offset); }
    if (this.cardOffsets.size > 64) {
      for (const oldKey of this.cardOffsets.keys()) {
        this.cardOffsets.delete(oldKey);
        break;
      }
    }
  }

  @Builder
  private cardList(day: BrowseDay, scroller: Scroller) {
    List({ space: 0, scroller: scroller }) {
      ForEach(day.tasks, (task: Todo) => {
        ListItem() { this.taskRow(task, true) }
          .swipeAction({ end: () => { this.deleteAction(task); }, edgeEffect: SwipeEdgeEffect.None })
      }, (task: Todo) => this.taskRowKey(task))
      if (day.events.length) {
        ListItem() { this.browseEventHeading(day.events.length) }
        ForEach(day.events, (event: SharedCalendarEvent) => {
          ListItem() { this.calendarEventRow(event, day.key) }
        }, (event: SharedCalendarEvent) => event.id + ':' + event.title + ':' + event.endMs.toString())
      }
    }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
      .divider({ strokeWidth: 1, color: NativeTone.border, startMargin: 12, endMargin: 12 })
      .onAppear(() => { this.restoreCardOffset(day.key, scroller); })
      .onScrollStop(() => { this.rememberCardOffset(day.key, scroller); })
  }

  @Builder
  private browseEventHeading(count: number) {
    Text('系统日程 · ' + count.toString())
      .fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%').padding(7)
  }

  @Builder
  private browseContent() {
    Row({ space: 3 }) {
      this.lineIcon('search', NativeTone.secondary)
      TextInput({ placeholder: '搜索待办、标签和系统日程', text: this.browseQuery })
        .height(44).layoutWeight(1).fontSize(14).backgroundColor(Color.Transparent)
        .padding({ left: 4, right: 8 }).onChange((value: string) => { this.browseQuery = value; })
    }.width('100%').padding({ left: 10, right: 5 }).borderRadius(14).backgroundColor(NativeTone.surface).border({ width: 1, color: NativeTone.border })
    Row({ space: 8 }) {
      Row({ space: 3 }) {
        ForEach(['卡片', '时间轴'], (label: string) => {
          Button(label, { type: ButtonType.Normal }).height(36).borderRadius(9).fontSize(14)
            .fontColor(this.browseCards === (label === '卡片') ? NativeTone.onAction : NativeTone.secondary)
            .backgroundColor(this.browseCards === (label === '卡片') ? NativeTone.action : Color.Transparent)
            .onClick(() => {
              if (!this.browseCards) { this.rememberOffset(this.timelineScroller, '浏览'); }
              this.browseCards = label === '卡片';
            })
        }, (label: string) => label)
      }.padding(3).borderRadius(12).backgroundColor(NativeTone.quiet)
      Blank()
      if (this.browseCards) {
        Button('回到今天', { type: ButtonType.Normal }).height(40).borderRadius(10).fontSize(13)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.surface).onClick(() => { this.browseKey = this.today; })
      }
    }.width('100%')
    if (this.browseCards) {
      this.browseRail()
      Swiper() {
        Repeat<BrowseDay>(this.browseDays()).each((entry: RepeatItem<BrowseDay>) => {
          Column() {
            Column({ space: 3 }) {
              this.browseHeader(entry.item)
              if (entry.item.tasks.length > 0 || entry.item.events.length > 0) {
                this.cardList(entry.item, new Scroller())
              } else {
                Text('这一天没有到期待办或系统日程').fontSize(13).fontColor(NativeTone.secondary)
                  .padding({ left: 16, right: 16, top: 8, bottom: 12 }).width('100%')
              }
            }.width('100%').height(browseCardHeight(entry.item.tasks.length + entry.item.events.length +
              (entry.item.events.length ? 1 : 0)) + 12).constraintSize({ maxHeight: '100%' })
              .padding({ bottom: 8 }).borderRadius(16).backgroundColor(NativeTone.surface)
              .border({ width: 1, color: NativeTone.border }).clip(true)
          }.width('100%').height('100%').justifyContent(FlexAlign.Start)
        }).key((day: BrowseDay) => day.key)
      }.width('100%').layoutWeight(1).loop(false).indicator(false).cachedCount(1).index(this.browseIndex()).itemSpace(10)
        .onChange((index: number) => { this.selectBrowseIndex(index); })
    } else {
      Refresh({ refreshing: $$this.refreshing }) {
        List({ space: 7, scroller: this.timelineScroller }) {
          Repeat<BrowseDay>(this.browseDays()).each((entry: RepeatItem<BrowseDay>) => {
            ListItemGroup() {
              ListItem() { this.timelineHeader(entry.item) }
              if (entry.item.tasks.length === 0 && entry.item.events.length === 0) {
                ListItem() { Text('这一天暂无到期待办').fontSize(14).fontColor(NativeTone.secondary).padding(12) }
              } else {
                ForEach(entry.item.tasks, (task: Todo) => {
                  ListItem() { this.taskRow(task, true) }
              .swipeAction({ start: task.completedAt ? undefined : () => { this.swipeRescheduleAction(task); },
                end: () => { this.deleteAction(task); }, edgeEffect: SwipeEdgeEffect.None })
                }, (task: Todo) => this.taskRowKey(task))
              }
              if (entry.item.events.length) {
                ListItem() { this.browseEventHeading(entry.item.events.length) }
                ForEach(entry.item.events, (event: SharedCalendarEvent) => {
                  ListItem() { this.calendarEventRow(event, entry.item.key) }
                }, (event: SharedCalendarEvent) => event.id + ':' + event.title + ':' + event.endMs.toString())
              }
            }.borderRadius(14).backgroundColor(NativeTone.surface)
              .divider({ strokeWidth: 1, color: NativeTone.border, startMargin: 12, endMargin: 12 })
          }).key((day: BrowseDay) => day.key)
        }.width('100%').height('100%').scrollBar(BarState.Off).contentEndOffset(64)
          .onAppear(() => { this.restoreOffset(this.timelineScroller, '浏览'); })
          .onScrollStop(() => { this.rememberOffset(this.timelineScroller, '浏览'); })
      }.width('100%').layoutWeight(1).onRefreshing(() => { this.refresh(true); })
    }
  }

  @Builder
  private settingRow(title: string, subtitle: string, target: AppSection) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        Column({ space: 5 }) {
          Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
          Text(subtitle).fontSize(13).fontColor(NativeTone.secondary).maxLines(2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        this.lineIcon('next', NativeTone.secondary)
      }.width('100%').padding({ left: 15, right: 15, top: 13, bottom: 13 })
    }.width('100%').borderRadius(14).backgroundColor(NativeTone.surface).padding(0).border({ width: 1, color: NativeTone.border })
      .onClick(() => {
        if (target === AppSection.RecentlyDeleted) { this.showRecentlyDeleted(); }
        else if (target === AppSection.Archive) { this.showArchive(); }
        else {
          this.screen = target;
          if (target === AppSection.Backup && this.store) { this.loadBackupHistory(this.store); }
        }
      })
  }

  private updateCalendarSettings(): void {
    this.calendarSharing = this.calendarShare?.shared ?? false;
    this.calendarDisplay = this.calendarShare?.display ?? false;
    this.calendarPendingClear = this.calendarShare?.pendingClear ?? false;
    this.calendarLabel = this.calendarShare?.label ?? '';
    this.calendarPastDays = (this.calendarShare?.pastDays ?? 7).toString();
    this.calendarFutureDays = (this.calendarShare?.futureDays ?? 60).toString();
  }

  private saveCalendarRange(): void {
    const share = this.calendarShare;
    if (!share || this.calendarBusy) { return; }
    if (!/^\d{1,3}$/.test(this.calendarPastDays) || !/^\d{1,3}$/.test(this.calendarFutureDays)) {
      this.calendarNotice = '过去和未来天数均须为 0 到 365 的整数。';
      return;
    }
    try {
      share.setRange(Number(this.calendarPastDays), Number(this.calendarFutureDays));
      this.updateCalendarSettings();
      this.lastCalendarUpload = '';
      this.resetCalendarDelivery();
      this.refreshCalendar(true);
    } catch (error) {
      this.calendarNotice = (error as Error).message;
    }
  }

  private async chooseCalendars(): Promise<void> {
    const share = this.calendarShare;
    if (!share || this.calendarBusy) { return; }
    this.calendarBusy = true;
    this.calendarChoice = -1;
    this.calendarChoices = [];
    this.calendarNotice = '';
    try {
      const choices = await share.sources();
      if (this.calendarShare !== share) { return; }
      this.calendarChoices = choices;
      this.calendarNeedsReadPermission = false;
      if (!choices.length) { this.calendarNotice = '系统未向本应用提供可选日历。'; }
    } catch (error) {
      const reason = (error as Error).message;
      this.calendarNeedsReadPermission = reason === WHOLE_CALENDAR_REQUIRED;
      this.calendarNotice = this.calendarNeedsReadPermission ? reason : '无法读取日历列表，请检查系统权限。';
    } finally {
      this.calendarBusy = false;
    }
  }

  private async authorizeCalendarReading(): Promise<void> {
    const share = this.calendarShare;
    if (!share || this.calendarBusy) { return; }
    this.calendarBusy = true;
    try {
      await share.authorize();
      this.calendarNeedsReadPermission = false;
      this.calendarNotice = '';
    } catch (_) {
      this.calendarNotice = '尚未获得「读取所有日历」权限。请在系统设置中检查日历授权。';
      return;
    } finally {
      this.calendarBusy = false;
    }
    if (share.label) { this.refreshCalendar(true); }
    else { this.chooseCalendars(); }
  }

  private selectCalendarSource(): void {
    const share = this.calendarShare;
    const choice = this.calendarChoices[this.calendarChoice];
    if (!share || !choice || this.calendarBusy) { return; }
    try {
      share.enable(choice);
      this.calendarChoices = [];
      this.calendarChoice = -1;
      this.resetLocalCalendarRead();
      this.lastCalendarUpload = '';
      this.resetCalendarDelivery();
      this.updateCalendarSettings();
      this.refreshCalendar(true);
    } catch (_) {
      this.calendarNotice = '未能保存日历选择。';
    }
  }

  private resetCalendarDelivery(): void {
    this.calendarSnapshotId = '';
    this.calendarReceiptPending = false;
    this.calendarReadSummary = '';
    this.calendarCloudSummary = '';
    this.calendarWindowsSummary = '';
    this.calendarRetry = false;
  }

  private localTimeLabel(value: string | null | undefined): string {
    if (!value) { return ''; }
    const stamp = new Date(value);
    if (Number.isNaN(stamp.getTime())) { return ''; }
    return dateKey(stamp) + ' ' + stamp.getHours().toString().padStart(2, '0') +
      ':' + stamp.getMinutes().toString().padStart(2, '0');
  }

  private showCalendarDelivery(snapshot: CalendarDelivery): void {
    const uploaded = this.localTimeLabel(snapshot.updatedAt);
    const received = this.localTimeLabel(snapshot.windowsReceivedAt);
    this.calendarCloudSummary = uploaded ? '快照最后变更 · ' + uploaded : '云端未确认';
    this.calendarReceiptPending = !!snapshot.snapshotId && !received;
    this.calendarWindowsSummary = !snapshot.snapshotId ? '电脑接收确认待开通' :
      received ? '电脑已收到 · ' + received : '等待电脑确认';
  }

  private async checkCalendarDelivery(): Promise<void> {
    const share = this.calendarShare;
    const cloud = this.cloud;
    const id = this.calendarSnapshotId;
    if (!share?.shared || !cloud || !id || this.syncAuthRequired || this.calendarBusy ||
      this.calendarStatusBusy) { return; }
    this.calendarStatusBusy = true;
    try {
      const snapshot = await cloud.calendarDelivery();
      if (this.calendarShare !== share || !share.shared || this.calendarSnapshotId !== id || this.calendarBusy) { return; }
      if (snapshot.snapshotId === id) {
        this.showCalendarDelivery(snapshot);
      } else {
        this.calendarReceiptPending = false;
        this.calendarWindowsSummary = '云端日程已变化，请刷新核对';
      }
    } catch (_) {
      // Keep the current receipt state on a failed status check. The timer will check again.
    } finally {
      this.calendarStatusBusy = false;
    }
  }

  private async refreshCalendar(manual: boolean): Promise<void> {
    const share = this.calendarShare;
    const cloud = this.cloud;
    if (!share || !share.enabled || this.calendarBusy ||
      (!manual && !share.dueForRefresh())) { return; }
    this.calendarBusy = true;
    this.calendarNotice = '';
    this.calendarReadSummary = '正在读取所选日历…';
    this.calendarLocalPhase = 'reading';
    this.calendarRetry = false;
    try {
      const window = share.coverage(new Date());
      const events = await share.read(window);
      if (this.calendarShare !== share) { return; }
      this.calendarNeedsReadPermission = false;
      this.calendarEvents = events;
      const partial = share.partialRead;
      this.calendarRecurringIncomplete = share.recurringReadIncomplete;
      this.calendarLocalPhase = partial ? 'partial' : 'ready';
      this.calendarLocalReadAt = Date.now();
      this.upcomingNow = this.calendarLocalReadAt;
      const readTime = this.localTimeLabel(new Date(this.calendarLocalReadAt).toISOString());
      this.calendarReadSummary = readTime + ' · 已读取 ' + events.length.toString() + ' 条' +
        (partial ? '（' + share.readIssue + '）' : '');
      if (share.shared && (!cloud || this.syncAuthRequired)) {
        this.calendarCloudSummary = '待上传，请先登录';
        this.calendarWindowsSummary = '';
      }
      if (!share.shared || !cloud || this.syncAuthRequired) {
        return;
      }
      if (partial && events.length === 0) {
        this.calendarSnapshotId = '';
        this.calendarReceiptPending = false;
        this.calendarCloudSummary = '读取不完整，保留上次云端记录';
        this.calendarWindowsSummary = '';
        this.calendarRetry = true;
        return;
      }
      const signature = JSON.stringify(events) + (partial ? ':partial' : ':' + window.first + ':' + window.last);
      if (!manual && signature === this.lastCalendarUpload) {
        if (this.screen === AppSection.CalendarShare) { setTimeout(() => { this.checkCalendarDelivery(); }, 0); }
        return;
      }
      this.calendarSnapshotId = '';
      this.calendarReceiptPending = false;
      this.calendarCloudSummary = '正在上传…';
      this.calendarWindowsSummary = '';
      try {
        const coverage = partial ? undefined : window;
        const snapshot = await cloud.putCalendarEvents(events, coverage);
        if (this.calendarShare !== share) { return; }
        if (!calendarUploadConfirmed(events, snapshot, coverage)) {
          this.calendarCloudSummary = '确认内容与手机读取结果不一致';
          this.calendarRetry = true;
          this.calendarNotice = '云端已响应，但未确认本次日程变更。请刷新重试。';
          return;
        }
        this.lastCalendarUpload = signature;
        this.calendarSnapshotId = snapshot.snapshotId ?? '';
        this.showCalendarDelivery(snapshot);
        if (partial) { this.calendarNotice = '仅上传本次已读到的日程，保留此前共享的日程。'; }
      } catch (caught) {
        if (this.calendarShare !== share) { return; }
        this.calendarCloudSummary = '上传未确认';
        this.calendarRetry = true;
        const error = caught as BusinessError;
        if (error.message === LOGIN_REQUIRED) {
          this.syncAuthRequired = true;
          this.calendarCloudSummary = '待上传，请先登录';
          this.calendarNotice = '账号登录已过期。请重新登录后刷新日程。';
        } else if (error instanceof CloudHttpError) {
          this.calendarCloudSummary = '上传未确认（HTTP ' + error.status.toString() + '）';
          this.calendarNotice = error.status === 409 && error.reportedByService ?
            '日程超过共享容量，云端保留了原有日程。' : '云端未接受本次更新，请刷新重试。';
        } else if (error.message?.startsWith('本次日程数据超过')) {
          this.calendarNotice = error.message;
        } else if (error.message?.startsWith('云端请求过于频繁')) {
          this.calendarCloudSummary = '上传未确认（HTTP 429）';
          this.calendarNotice = '云端请求过于频繁，请稍后重试。';
        } else {
          this.calendarNotice = '未收到云端确认' + (Number.isInteger(error.code) ? '（请求错误 ' + error.code.toString() + '）' : '') +
            '。请重试读取与同步。';
        }
      }
    } catch (error) {
      if (this.calendarShare !== share) { return; }
      this.resetCalendarDelivery();
      this.calendarReadSummary = '本次未能读取';
      this.calendarLocalPhase = 'failed';
      this.calendarRetry = true;
      const reason = (error as Error).message;
      this.calendarNeedsReadPermission = reason === WHOLE_CALENDAR_REQUIRED;
      if (this.calendarNeedsReadPermission) { this.calendarEvents = []; }
      this.calendarNotice = reason.startsWith('可共享日程超过') || reason.startsWith('找不到选中的日历') ||
        reason.startsWith('系统日历读取') || this.calendarNeedsReadPermission ?
        reason : '无法读取系统日历；未改动上次云端记录。';
    } finally {
      this.calendarBusy = false;
    }
  }

  private async stopCalendarSharing(): Promise<void> {
    const share = this.calendarShare;
    const cloud = this.cloud;
    if (!share || !cloud || this.calendarBusy) { return; }
    this.calendarConfirmClear = false;
    this.calendarBusy = true;
    try {
      share.disable();
    } catch (_) {
      this.calendarNotice = '未能保存关闭设置，请重试。';
      this.calendarBusy = false;
      return;
    }
    this.calendarChoices = [];
    this.calendarChoice = -1;
    this.lastCalendarUpload = '';
    this.resetCalendarDelivery();
    this.updateCalendarSettings();
    try {
      const snapshot = await cloud.clearCalendarEvents();
      if (!Array.isArray(snapshot.events) || snapshot.events.length !== 0 || snapshot.updatedAt !== null) {
        throw new Error('无效确认');
      }
      share.cleared();
      this.calendarNotice = '已停止共享，云端副本已清除；系统日历未改动。';
    } catch (_) {
      this.calendarNotice = '已停止共享，但还未确认清除云端副本。请联网后点「重试清除」。';
    } finally {
      this.updateCalendarSettings();
      this.calendarBusy = false;
    }
  }

  private toggleCalendarDisplay(on: boolean): void {
    const share = this.calendarShare;
    if (!share || this.calendarBusy) { return; }
    if (on && !share.label) {
      this.chooseCalendars();
      return;
    }
    try {
      share.setDisplay(on);
      this.updateCalendarSettings();
      if (on) { this.refreshCalendar(true); }
    } catch (_) {
      this.calendarNotice = '未能保存显示设置。';
    }
  }

  private toggleCalendarSharing(on: boolean): void {
    const share = this.calendarShare;
    if (!share || this.calendarBusy) { return; }
    if (!on) { this.calendarConfirmClear = true; return; }
    try {
      share.startSharing();
      this.updateCalendarSettings();
      this.refreshCalendar(true);
    } catch (_) {
      this.calendarNotice = '未能开启 Windows 共享。';
    }
  }

  @Builder
  private calendarSharingSettings() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text('在手机显示系统日程').fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
            Text('显示在日历、日期卡片和时间轴').fontSize(12).fontColor(NativeTone.secondary)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.calendarDisplay }).selectedColor(NativeTone.action)
            .enabled(!this.calendarBusy && this.calendarLabel.length > 0).onChange((on: boolean) => {
              if (on !== this.calendarDisplay) { this.toggleCalendarDisplay(on); }
            })
        }.width('100%').padding({ bottom: 7 })
        Divider().color(NativeTone.border)
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text('共享到 Windows').fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink)
            Text('同账号可查看所选日历的标题和时间').fontSize(12).fontColor(NativeTone.secondary)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.calendarSharing }).selectedColor(NativeTone.action)
            .enabled(!this.calendarBusy && this.calendarLabel.length > 0 && !this.calendarPendingClear)
            .onChange((on: boolean) => {
              if (on !== this.calendarSharing) { this.toggleCalendarSharing(on); }
            })
        }.width('100%').padding({ bottom: 7 })
        if (this.calendarDisplay || this.calendarSharing) {
          Column({ space: 7 }) {
            Text('手机读取 · ' + (this.calendarReadSummary || '尚未读取'))
              .fontSize(13).fontColor(NativeTone.ink).width('100%')
            if (this.calendarSharing) {
              Text('云端上传 · ' + (this.calendarCloudSummary || '待上传'))
                .fontSize(13).fontColor(NativeTone.ink).width('100%')
              Text('Windows · ' + (this.calendarWindowsSummary || '等待云端确认'))
                .fontSize(13).fontColor(NativeTone.ink).width('100%')
            }
          }.width('100%').padding(10).backgroundColor(NativeTone.quiet).borderRadius(9)
        }
        Divider().color(NativeTone.border)
        if (!this.calendarPendingClear) {
          Text(this.calendarLabel ? '所选日历 · ' + this.calendarLabel : '尚未选择系统日历')
            .fontSize(14).fontColor(NativeTone.ink).width('100%')
          if (this.calendarNeedsReadPermission) {
            Button('授权读取华为日历', { type: ButtonType.Normal })
              .backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.calendarBusy)
              .onClick(() => { this.authorizeCalendarReading(); })
            Text('授权后读取所选日历。共享到 Windows 由上方开关控制。')
              .fontSize(12).fontColor(NativeTone.secondary).width('100%')
          }
          Button(this.calendarLabel ? '更换日历' : '授权并选择日历', { type: ButtonType.Normal })
            .backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent).enabled(!this.calendarBusy)
            .onClick(() => { this.chooseCalendars(); })
          ForEach(this.calendarChoices, (choice: CalendarSource, index: number) => {
            Button(choice.label, { type: ButtonType.Normal }).width('100%')
              .fontColor(this.calendarChoice === index ? NativeTone.onAction : NativeTone.accent)
              .backgroundColor(this.calendarChoice === index ? NativeTone.action : NativeTone.quiet)
              .enabled(!this.calendarBusy).onClick(() => { this.calendarChoice = index; })
          }, (choice: CalendarSource) => choice.type.toString() + ':' + choice.name)
          if (this.calendarChoices.length > 0) {
            Button(this.calendarSharing ? '更换已共享日历' : '使用所选日历', { type: ButtonType.Normal })
              .backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.calendarBusy && this.calendarChoice >= 0)
              .onClick(() => { this.selectCalendarSource(); })
          }
        }
        if (this.calendarDisplay || this.calendarSharing) {
          Button(this.calendarRetry ? '重试读取与同步' : '立即刷新日程', { type: ButtonType.Normal }).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.calendarBusy)
            .onClick(() => { this.refreshCalendar(true); })
          Text('日程读取范围').fontSize(15).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
          Row({ space: 8 }) {
            Text('过去').fontSize(13).fontColor(NativeTone.secondary)
            TextInput({ text: this.calendarPastDays }).type(InputType.Number).width(58).height(36)
              .maxLength(3).accessibilityText('过去天数').onChange((value: string) => { this.calendarPastDays = value; })
            Text('天').fontSize(13).fontColor(NativeTone.secondary)
            Text('未来').fontSize(13).fontColor(NativeTone.secondary)
            TextInput({ text: this.calendarFutureDays }).type(InputType.Number).width(58).height(36)
              .maxLength(3).accessibilityText('未来天数').onChange((value: string) => { this.calendarFutureDays = value; })
            Text('天').fontSize(13).fontColor(NativeTone.secondary)
          }.width('100%')
          Button('保存范围并刷新', { type: ButtonType.Normal }).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
            .enabled(!this.calendarBusy).onClick(() => { this.saveCalendarRange(); })
          if (!this.calendarShare?.canExpand) {
            Text('当前系统版本仅显示可读取的原始日程记录。').fontSize(12).fontColor(NativeTone.secondary).width('100%')
          }
        }
        if (this.calendarConfirmClear) {
          Text('仅清除随身待办云端副本，不删除系统日程。').fontSize(13).fontColor(NativeTone.danger).width('100%')
          Row({ space: 8 }) {
            Button('确认停用并清除', { type: ButtonType.Normal }).backgroundColor(NativeTone.dangerSolid)
              .enabled(!this.calendarBusy).onClick(() => { this.stopCalendarSharing(); })
            Button('取消', { type: ButtonType.Normal }).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
              .onClick(() => { this.calendarConfirmClear = false; })
          }
        }
        if (this.calendarPendingClear) {
          Text('已停止共享；云端副本尚未确认清除。').fontSize(13).fontColor(NativeTone.danger).width('100%')
          Button('重试清除', { type: ButtonType.Normal }).backgroundColor(NativeTone.dangerSolid).enabled(!this.calendarBusy)
            .onClick(() => { this.stopCalendarSharing(); })
        }
        if (this.calendarNotice) {
          Text(this.calendarNotice).fontSize(13).fontColor(NativeTone.ink).width('100%')
        }
      }.width('100%').padding(15).backgroundColor(NativeTone.surface).borderRadius(15).alignItems(HorizontalAlign.Start)
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  private refreshArchive(): void {
    this.archiveGroups = archiveMonths(this.tasks, this.archivedTasks);
    if (!this.archiveGroups.some((group: ArchiveMonth) => group.key === this.archiveMonth)) {
      this.archiveMonth = this.archiveGroups[0]?.key ?? '';
    }
  }

  private showArchive(): void {
    this.archiveError = '';
    this.refreshArchive();
    this.screen = AppSection.Archive;
  }

  private archiveOptions(): SelectOption[] {
    return this.archiveGroups.map((group: ArchiveMonth): SelectOption => ({ value: group.key }));
  }

  private selectedArchive(): ArchiveMonth {
    return this.archiveGroups.find((group: ArchiveMonth) => group.key === this.archiveMonth) ??
      { key: '', completed: [], archived: [] };
  }

  private async setArchived(ids: string[], archived: boolean): Promise<void> {
    const store = this.store;
    if (!store || this.busy || !this.archiveSupport || !ids.length) { return; }
    this.busy = true;
    this.archiveError = '';
    try {
      await this.localSaveTail;
      await store.waitForLocalWrite();
      if (store !== this.store) { return; }
      const count = await store.archiveTasks(ids, archived);
      if (store !== this.store) { return; }
      if (!count) { throw new Error('待办已发生变化，请重新选择。'); }
      this.display(store, true);
      this.getUIContext().getPromptAction().showToast({ message: archived ? '已归档 ' + count.toString() + ' 项' : '已恢复 ' + count.toString() + ' 项' });
    } catch (error) {
      if (store === this.store) {
        this.archiveError = (error as Error).message || '无法保存归档操作，请重试。';
        if (this.screen !== AppSection.Archive) { this.getUIContext().getPromptAction().showToast({ message: this.archiveError }); }
      }
    } finally {
      if (store === this.store) { this.busy = false; this.refreshArchive(); this.display(store, true); }
    }
  }

  @Builder
  private archivePage() {
    Column({ space: 10 }) {
      Text('按完成月份整理。归档仅隐藏已完成待办，不删除数据；可随时恢复，备份包含归档。')
        .fontSize(13).fontColor(NativeTone.secondary).width('100%')
      if (this.archiveError) { Text(this.archiveError).fontSize(13).fontColor(NativeTone.danger).width('100%') }
      if (!this.archiveSupport) {
        Text('当前服务暂不支持归档，已归档记录仅供查看。').fontSize(13).fontColor(NativeTone.secondary)
      }
      if (!this.archiveGroups.length) {
        Text('暂无已完成待办').fontSize(16).fontColor(NativeTone.secondary).margin({ top: 18 })
      } else {
        Row({ space: 10 }) {
          Select(this.archiveOptions()).selected(this.archiveGroups.findIndex((item: ArchiveMonth) => item.key === this.archiveMonth))
            .value(this.archiveMonth).onSelect((index: number) => { this.archiveMonth = this.archiveGroups[index].key; })
          Text('已归档 ' + this.selectedArchive().archived.length.toString() + ' 项').fontSize(13).fontColor(NativeTone.secondary)
        }.width('100%')
        Row({ space: 8 }) {
          Button('归档本月已完成 (' + this.selectedArchive().completed.length.toString() + ')', { type: ButtonType.Normal })
            .height(42).layoutWeight(1).fontSize(13).fontColor(NativeTone.onAction).backgroundColor(NativeTone.action)
            .enabled(this.archiveSupport && !this.busy && this.selectedArchive().completed.length > 0)
            .onClick(() => { this.setArchived(this.selectedArchive().completed.map((task: Todo) => task.id), true); })
          Button('恢复本月归档', { type: ButtonType.Normal }).height(42).fontSize(13)
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .enabled(this.archiveSupport && !this.busy && this.selectedArchive().archived.length > 0)
            .onClick(() => { this.setArchived(this.selectedArchive().archived.map((task: Todo) => task.id), false); })
        }.width('100%')
        List({ space: 8 }) {
          Repeat<Todo>(this.selectedArchive().archived).each((entry: RepeatItem<Todo>) => {
            ListItem() {
              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  Text(entry.item.title).fontSize(16).fontColor(NativeTone.ink).maxLines(2).width('100%')
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text('完成于 ' + dateKey(new Date(entry.item.completedAt ?? ''))).fontSize(12).fontColor(NativeTone.secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Button('恢复', { type: ButtonType.Normal }).height(40).fontSize(13).fontColor(NativeTone.accent)
                  .backgroundColor(NativeTone.quiet).enabled(this.archiveSupport && !this.busy)
                  .accessibilityText('恢复归档 ' + entry.item.title)
                  .onClick(() => { this.setArchived([entry.item.id], false); })
              }.width('100%').padding(12).borderRadius(12).backgroundColor(NativeTone.surface)
            }
          }).key((task: Todo) => this.taskRowKey(task)).virtualScroll()
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
      }
    }.width('100%').layoutWeight(1)
  }

  private showRecentlyDeleted(): void {
    this.deletedError = '';
    this.deletedTasks = this.store?.recentlyDeleted() ?? [];
    this.screen = AppSection.RecentlyDeleted;
  }

  private restoreRecentTask(taskId: string): void {
    const store = this.store;
    if (!store || this.busy) { return; }
    this.deletedError = '';
    try {
      if (!store.restoreDeleted(taskId)) {
        this.deletedError = '这条记录已过期或已恢复。';
      } else {
        if (this.undoKind === 'delete' && this.undoTask?.id === taskId) {
          this.undoTask = null;
          clearTimeout(this.undoTimer);
        }
        this.display(store, true);
      }
      this.deletedTasks = store.recentlyDeleted();
    } catch (_) {
      this.deletedError = '无法在本机保存恢复操作，待办仍在最近删除中。';
    }
  }

  private deletedLabel(at: number): string {
    const d = new Date(at);
    return (d.getMonth() + 1).toString() + ' 月 ' + d.getDate().toString() + ' 日删除';
  }

  @Builder
  private recentlyDeletedPage() {
    Column({ space: 9 }) {
      Text('仅显示在此设备删除的待办，保留 7 天。').fontSize(13).fontColor(NativeTone.secondary).width('100%')
      if (this.deletedError) { Text(this.deletedError).fontSize(12).fontColor(NativeTone.danger).width('100%') }
      if (!this.deletedTasks.length) {
        Text('没有最近删除的待办').fontSize(15).fontColor(NativeTone.secondary).margin({ top: 18 }).width('100%')
      } else {
        List({ space: 8 }) {
          ForEach(this.deletedTasks, (entry: DeletedTask) => {
            ListItem() {
              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  Text(entry.task.title).fontSize(16).fontColor(NativeTone.ink).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                  Text(this.deletedLabel(entry.deletedAt)).fontSize(12).fontColor(NativeTone.secondary).width('100%')
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Button('恢复', { type: ButtonType.Normal }).height(36).fontSize(13).fontColor(NativeTone.accent)
                  .backgroundColor(NativeTone.quiet).enabled(!this.busy)
                  .accessibilityText('恢复待办 ' + entry.task.title)
                  .onClick(() => { this.restoreRecentTask(entry.task.id); })
              }.width('100%').padding(12).borderRadius(12).backgroundColor(NativeTone.surface)
            }
          }, (entry: DeletedTask) => entry.task.id)
        }.width('100%').layoutWeight(1)
      }
    }.width('100%').layoutWeight(1)
  }

  private syncStatusHeading(): string {
    if (this.syncAuthRequired) { return '需要重新登录'; }
    if (this.syncNowRunning) { return '正在同步'; }
    if (this.lastSyncProblem) { return this.lastSyncProblem; }
    if (this.failed > 0) { return '有待办需要处理'; }
    if (this.pending > 0) { return '有待办等待上传'; }
    return this.syncLabel();
  }

  private async syncFromSettings(): Promise<void> {
    if (this.syncAuthRequired) { this.screen = AppSection.Account; return; }
    if (this.syncNowRunning || this.busy) { return; }
    this.syncNowRunning = true;
    try { await this.refresh(true); } finally { this.syncNowRunning = false; }
  }

  @Builder
  private syncStatusSettings() {
    Scroll() {
      Column({ space: 12 }) {
        Column({ space: 10 }) {
          Text(this.syncStatusHeading()).fontSize(22).fontWeight(FontWeight.Bold)
            .fontColor(this.lastSyncProblem && !this.syncNowRunning ? NativeTone.danger : NativeTone.ink).width('100%')
          if (this.syncAuthRequired) {
            Text('本机待办已保留，登录后继续同步。').fontSize(13).fontColor(NativeTone.secondary).width('100%')
          } else if (this.lastSyncProblem && !this.syncNowRunning) {
            Text('本机待办可继续使用，应用会自动重试。').fontSize(13).fontColor(NativeTone.secondary).width('100%')
          }
          if (this.syncStatusHeading() !== this.syncLabel()) {
            Text(this.syncLabel()).fontSize(13).fontColor(NativeTone.secondary).width('100%')
          }
          Text('上次成功同步 · ' + (this.localTimeLabel(this.lastSyncAt) || '暂无记录'))
            .fontSize(13).fontColor(NativeTone.secondary).width('100%')
          Button(this.syncAuthRequired ? '重新登录' : '立即同步', { type: ButtonType.Normal })
            .width('100%').height(42).borderRadius(10).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
            .enabled(!this.syncNowRunning && !this.busy).onClick(() => { this.syncFromSettings(); });
        }.width('100%').padding(16).borderRadius(12).backgroundColor(NativeTone.surface)
        Row({ space: 14 }) {
          this.syncCount('待上传', Math.max(0, this.pending - this.failed), NativeTone.ink)
          this.syncCount('上传失败', this.failed, this.failed > 0 ? NativeTone.danger : NativeTone.ink)
        }.width('100%')
        if (this.failed > 0) {
          Column({ space: 10 }) {
            Text('待处理的待办').fontSize(16).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
            this.syncFailureRows()
          }.width('100%').padding(14).borderRadius(12).backgroundColor(NativeTone.surface)
        }
        if (this.lastSyncDiagnostic && !this.syncAuthRequired) {
          Column({ space: 4 }) {
            Button({ type: ButtonType.Normal }) {
              Row() {
                Text('诊断详情').fontSize(13).fontColor(NativeTone.secondary).layoutWeight(1)
                Text(this.showSyncDiagnostic ? '收起' : '展开').fontSize(12).fontColor(NativeTone.accent)
              }.width('100%')
            }.width('100%').padding(8).backgroundColor(NativeTone.subduedSurface)
              .onClick(() => { this.showSyncDiagnostic = !this.showSyncDiagnostic; })
            if (this.showSyncDiagnostic) {
              Text('错误代码 · ' + this.lastSyncDiagnostic).fontSize(12).fontColor(NativeTone.secondary).width('100%').padding(8)
            }
          }.width('100%')
        }
      }.width('100%')
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  @Builder
  private syncCount(label: string, count: number, color: ResourceColor) {
    Column({ space: 4 }) {
      Text(count.toString() + ' 项').fontSize(20).fontWeight(FontWeight.Medium).fontColor(color)
      Text(label).fontSize(12).fontColor(NativeTone.secondary)
    }.layoutWeight(1).alignItems(HorizontalAlign.Start).padding(13).borderRadius(10).backgroundColor(NativeTone.quiet)
  }

  @Builder
  private settings() {
    Scroll() {
      Column({ space: 8 }) {
        Text('账号与同步').fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent).width('100%').padding({ left: 4, top: 6 })
        this.settingRow('账号管理', this.syncAuthRequired ? '云端需要重新登录' :
          this.signedIn ? this.username : '登录或注册随身待办', AppSection.Account)
        if (this.signedIn) {
          this.settingRow('同步状态', this.syncStatusHeading(), AppSection.SyncStatus)
          Text('数据管理').fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent).width('100%').padding({ left: 4, top: 10 })
          this.settingRow('最近删除', '恢复本机 7 天内删除的待办', AppSection.RecentlyDeleted)
          if (this.archiveSupport || this.archivedTasks.length) { this.settingRow('完成归档', '按月整理与恢复已完成待办', AppSection.Archive) }
          this.settingRow('联动系统日历', this.calendarSharing ? '已共享到 Windows' :
            this.calendarDisplay ? '已在手机显示' : '选择日历和显示范围',
            AppSection.CalendarShare)
        }
        if (this.signedIn) { this.settingRow('备份与恢复', '导出清单与待办，预览后恢复', AppSection.Backup) }
        Text('应用与版本').fontSize(13).fontWeight(FontWeight.Medium).fontColor(NativeTone.accent).width('100%').padding({ left: 4, top: 10 })
        this.settingRow('负一屏卡片', '三种尺寸预览、显示与隐私', AppSection.WidgetSettings)
        this.settingRow('版本更新', this.versionLabel ? '当前版本 ' + this.versionLabel : '检查 GitHub 更新', AppSection.Updates)
      }.width('100%')
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  @Builder
  private account() {
    Column({ space: 12 }) {
      if (this.signedIn && !this.syncAuthRequired) {
        Text(this.username).fontSize(21).fontWeight(FontWeight.Medium).width('100%')
        Button('退出登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.busy).onClick(() => { this.disconnect(); })
      } else {
        Text(this.syncAuthRequired ? '重新连接云端' : '登录随身待办')
          .fontSize(22).fontWeight(FontWeight.Medium).width('100%')
        Text('使用 Windows 上的同一个账号').fontSize(13).fontColor(NativeTone.secondary).width('100%')
        TextInput({ placeholder: '用户名', text: this.username }).maxLength(32).height(44)
          .enabled(!this.busy && !this.syncAuthRequired).onChange((text: string) => { this.username = text; })
        TextInput({ placeholder: '密码', text: this.password }).type(InputType.Password).maxLength(128).height(44)
          .enabled(!this.busy).onChange((text: string) => { this.password = text; })
          .onSubmit(() => { this.connect(false); })
        if (this.message) {
          Text(this.message).fontSize(13).fontColor(NativeTone.danger).width('100%')
        }
        Button('登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
          .backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.busy).onClick(() => { this.connect(false); })
        if (this.syncAuthRequired) {
          Button('退出登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .enabled(!this.busy).onClick(() => { this.disconnect(); })
        } else {
          Button('注册账号', { type: ButtonType.Normal }).borderRadius(10).width('100%')
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .enabled(!this.busy).onClick(() => { this.connect(true); })
        }
      }
    }.width('100%').padding(16).backgroundColor(NativeTone.surface).borderRadius(15)
  }

  private monthDays(): SelectOption[] {
    const items: SelectOption[] = [];
    for (let day = 1; day <= 31; day++) { items.push({ value: day.toString() + ' 日' }); }
    return items;
  }

  private firstWorkday(key: string): string {
    const date = fromDateKey(key);
    if (date.getDay() === 6) { date.setDate(date.getDate() + 2); }
    else if (date.getDay() === 0) { date.setDate(date.getDate() + 1); }
    return dateKey(date);
  }

  private repeatAt(index: number): RepeatRule {
    switch (index) {
      case 1: return 'daily';
      case 2: return 'weekly';
      case 3: return 'monthly';
      case 4: return 'daily';
      default: return 'none';
    }
  }

  private stopFocusTicker(): void {
    if (this.focusClock >= 0) { clearInterval(this.focusClock); this.focusClock = -1; }
  }

  private ensureFocusTicker(): void {
    if (this.focusClock < 0 && this.focus.status() === 'running') {
      this.focusClock = setInterval(() => { this.tickFocus(); }, 1000);
    }
  }

  private loadFocus(directory: string, accountId: string): void {
    this.stopFocusTicker();
    this.focus = new FocusTimer();
    this.focusTaskId = '';
    this.focusStorage = new FocusStorage(directory, accountId);
    this.focusError = '';
    try {
      const saved = this.focusStorage.load();
      if (saved && this.focus.restore(saved.timer)) { this.focusTaskId = saved.taskId; }
    } catch (_) { this.focusError = '未能读取本机计时记录。'; }
    this.configuredFocusMinutes = this.focus.focusMinutes();
    this.focusMinutesInput = this.configuredFocusMinutes.toString();
    this.restMinutesInput = this.focus.restMinutes().toString();
    this.tickFocus();
    this.ensureFocusTicker();
  }

  private saveFocus(): void {
    try {
      this.focusStorage?.save(this.focusTaskId, this.focus.snapshot());
      this.focusError = '';
    } catch (_) { this.focusError = '计时仍可使用，但未保存到本机。'; }
  }

  private tickFocus(): void {
    const now = Date.now();
    const completed = this.focus.takeCompletion(now);
    const status = this.focus.status();
    const seconds = Math.ceil(this.focus.remainingMs(now) / 1000);
    if (this.focusStatus !== status) { this.focusStatus = status; }
    if (this.focusSeconds !== seconds) { this.focusSeconds = seconds; }
    if (this.focusMode !== this.focus.mode()) { this.focusMode = this.focus.mode(); }
    if (status !== 'running') { this.stopFocusTicker(); }
    if (completed) {
      this.saveFocus();
      this.getUIContext().getPromptAction().showToast({
        message: this.focusMode === 'rest' ? '专注结束，休息可手动开始。' : '休息结束，专注可手动开始。'
      });
    }
  }

  private resetFocus(): void {
    this.focus.releaseTask();
    this.focusTaskId = '';
    this.tickFocus();
    this.saveFocus();
  }

  private toggleFocus(taskId: string): void {
    const wasRunning = this.focus.status() === 'running';
    this.tickFocus();
    if (wasRunning && this.focus.status() === 'idle') { return; }
    if (this.focusTaskId !== taskId && this.focusStatus !== 'idle') { return; }
    if (this.focusTaskId !== taskId) { this.focus.releaseTask(); }
    this.focusTaskId = taskId;
    if (this.focusStatus === 'running') { this.focus.pause(); }
    else { this.focus.start(); }
    this.tickFocus();
    this.saveFocus();
    this.ensureFocusTicker();
  }

  private saveFocusDurations(): void {
    if (!/^[0-9]{1,3}$/.test(this.focusMinutesInput) || !/^[0-9]{1,3}$/.test(this.restMinutesInput) ||
      !this.focus.configure(Number(this.focusMinutesInput), Number(this.restMinutesInput))) {
      this.focusError = '专注和休息请填写 1–180 分钟，暂停或计时中不可改。';
      return;
    }
    this.configuredFocusMinutes = this.focus.focusMinutes();
    this.focusMinutesInput = this.configuredFocusMinutes.toString();
    this.restMinutesInput = this.focus.restMinutes().toString();
    this.tickFocus();
    this.saveFocus();
  }

  private openActiveFocus(): void {
    const task = this.tasks.find((item: Todo) => item.id === this.focusTaskId);
    if (task) { this.focusPanelTask = task; }
    else { this.getUIContext().getPromptAction().showToast({ message: '原待办已不在清单中，可结束这次计时。' }); }
  }

  private focusTime(): string {
    return Math.floor(this.focusSeconds / 60).toString().padStart(2, '0') + ':' +
      (this.focusSeconds % 60).toString().padStart(2, '0');
  }

  @Builder
  private focusPanel(task: Todo) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(this.focusTaskId === task.id ?
          ((this.focusMode === 'rest' ? '休息 · ' : '专注 · ') + this.focusTime()) :
          ('专注 ' + this.configuredFocusMinutes.toString() + ' 分钟'))
          .fontSize(14).fontColor(NativeTone.ink).layoutWeight(1)
        if (!this.focusTaskId || this.focusTaskId === task.id || this.focusStatus === 'idle') {
          Button(this.focusTaskId !== task.id || this.focusStatus === 'idle' ? '开始' :
            this.focusStatus === 'running' ? '暂停' : '继续',
            { type: ButtonType.Normal }).height(32).fontSize(12).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
            .onClick(() => { this.toggleFocus(task.id); })
        }
        if (this.focusTaskId) {
          Button(this.focusTaskId === task.id ? '重置' : '结束旧计时', { type: ButtonType.Normal })
            .height(32).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.surface).onClick(() => { this.resetFocus(); })
        }
      }.width('100%')
      if (this.focusStatus === 'idle') {
        Row({ space: 6 }) {
          Text('专注').fontSize(11).fontColor(NativeTone.secondary)
          TextInput({ text: this.focusMinutesInput }).type(InputType.Number).maxLength(3).height(32).layoutWeight(1)
            .accessibilityText('专注分钟数').onChange((value: string) => { this.focusMinutesInput = value; })
          Text('休息').fontSize(11).fontColor(NativeTone.secondary)
          TextInput({ text: this.restMinutesInput }).type(InputType.Number).maxLength(3).height(32).layoutWeight(1)
            .accessibilityText('休息分钟数').onChange((value: string) => { this.restMinutesInput = value; })
          Button('保存分钟', { type: ButtonType.Normal }).height(32).fontSize(11).fontColor(NativeTone.accent)
            .backgroundColor(NativeTone.surface).onClick(() => { this.saveFocusDurations(); })
        }.width('100%')
      }
      if (this.focusError) { Text(this.focusError).fontSize(11).fontColor(NativeTone.danger).width('100%') }
    }.width('100%').padding(10).borderRadius(10).backgroundColor(NativeTone.quiet)
  }

  @Builder
  private focusScreen(task: Todo) {
    Row({ space: 8 }) {
      Text('专注计时').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
      Button('返回', { type: ButtonType.Normal }).height(36).borderRadius(9)
        .backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent).onClick(() => { this.focusPanelTask = null; })
    }.width('100%')
    Text(task.title).fontSize(16).fontColor(NativeTone.ink).width('100%')
    this.focusPanel(task)
  }

  @Builder
  private editor() {
    Row({ space: 8 }) {
      Text(this.editorCopy ? '复制为新待办' : this.original ? '编辑待办' : '新待办').fontSize(25).fontWeight(FontWeight.Medium)
        .fontColor(NativeTone.ink).layoutWeight(1)
      if (!this.original) {
        Button('智能整理', { type: ButtonType.Normal }).borderRadius(9).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
          .enabled(!this.busy).onClick(() => { this.smartOpen = true; })
      }
      Button('取消', { type: ButtonType.Normal }).borderRadius(9).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
        .enabled(!this.busy).onClick(() => { this.cancelEditor(); })
    }.width('100%')
    Scroll() {
      Column({ space: 12 }) {
        if (this.editorCopy) {
          Text('只复制内容和归类，不复制完成状态、重复设置或提醒。').fontSize(12).fontColor(NativeTone.secondary).width('100%')
        }
        Text('标题').fontSize(13).fontColor(NativeTone.secondary).width('100%')
        TextInput({ placeholder: '写下要做的事', text: this.editorTitle }).id('repair-title').maxLength(160).constraintSize({ minHeight: 48 }).fontSize(16)
          .onChange((value: string) => { this.editorTitle = value; })
        Text('备注').fontSize(13).fontColor(NativeTone.secondary).width('100%')
        TextArea({ placeholder: '补充细节', text: this.editorNotes }).id('repair-notes').maxLength(1000).constraintSize({ minHeight: 100 }).fontSize(15)
          .onChange((value: string) => { this.editorNotes = value; })
        if (this.tagsSupport) {
          Text('标签（可多个，逗号分隔）').fontSize(13).fontColor(NativeTone.secondary).width('100%')
          TextInput({ placeholder: '如：工作，学习，重要', text: this.editorTags }).maxLength(167).height(42)
            .onChange((value: string) => { this.editorTags = value; })
        }
        if (this.listSupport) {
          Text('重复 · 完成后安排下次；提醒仍只针对本次').fontSize(13).fontColor(NativeTone.secondary).width('100%')
          Row({ space: 5 }) {
            ForEach(this.repeatWorkdaysSupport ? ['不重复', '每天', '每周', '每月', '工作日'] : ['不重复', '每天', '每周', '每月'], (label: string, index: number) => {
              Button(label, { type: ButtonType.Normal }).id(index === 0 ? 'repair-repeat' : 'repeat-' + index).height(34).layoutWeight(1).fontSize(12)
                .backgroundColor(this.editorRepeat === this.repeatAt(index) && this.editorWorkdays === (index === 4) ? NativeTone.action : NativeTone.quiet)
                .fontColor(this.editorRepeat === this.repeatAt(index) && this.editorWorkdays === (index === 4) ? NativeTone.onAction : NativeTone.accent)
                .onClick(() => {
                  if (this.editorRepeat !== 'monthly' && index === 3) { this.editorMonthAnchor = fromDateKey(this.editorDate || this.today).getDate(); }
                  this.editorRepeat = this.repeatAt(index);
                  this.editorWorkdays = index === 4;
                  if (this.editorRepeat !== 'none' && !this.editorDate) { this.editorDate = this.today; }
                  if (this.editorWorkdays && this.editorDate) { this.editorDate = this.firstWorkday(this.editorDate); }
                })
            }, (label: string) => label)
          }.width('100%')
          if (this.editorRepeat === 'weekly') {
            Text('指定星期 · 首次到期 ' + (this.editorDate || this.today)).fontSize(12).fontColor(NativeTone.secondary).width('100%')
            Row({ space: 4 }) {
              ForEach([1, 2, 3, 4, 5, 6, 0], (weekday: number) => {
                Button('日一二三四五六'.charAt(weekday), { type: ButtonType.Normal }).height(32).layoutWeight(1).fontSize(12)
                  .fontColor(fromDateKey(this.editorDate || this.today).getDay() === weekday ? NativeTone.onAction : NativeTone.accent)
                  .backgroundColor(fromDateKey(this.editorDate || this.today).getDay() === weekday ? NativeTone.action : NativeTone.quiet)
                  .onClick(() => { this.editorDate = nextRepeatWeekday(this.editorDate || this.today, weekday); })
              }, (weekday: number) => weekday.toString())
            }.width('100%')
          } else if (this.editorRepeat === 'monthly') {
            Row({ space: 8 }) {
              Text('指定每月日期').layoutWeight(1).fontSize(12).fontColor(NativeTone.secondary)
              Select(this.monthDays()).selected(this.editorMonthAnchor - 1)
                .value(this.editorMonthAnchor.toString() + ' 日')
                .onSelect((index: number) => {
                  const old = this.editorMonthAnchor;
                  this.editorMonthAnchor = index + 1;
                  const base = this.editorDate || this.today;
                  this.editorDate = nextRepeatMonthDay(base, index + 1, old !== index + 1 && this.original?.repeat === 'monthly' && this.original?.dueDate === base);
                })
            }.width('100%')
            Text('首次到期 ' + (this.editorDate || this.today) + ' · 短月取月底').fontSize(12).fontColor(NativeTone.secondary).width('100%')
          } else if (this.editorWorkdays) {
            Text('每周一至周五；不按法定节假日调休。').fontSize(12).fontColor(NativeTone.secondary).width('100%')
          }
        }
        Text('优先级').fontSize(13).fontColor(NativeTone.secondary).width('100%')
        Row({ space: 7 }) {
          ForEach(['普通', '重要', '紧急'], (label: string, index: number) => {
            Button(label, { type: ButtonType.Normal }).id(index === 0 ? 'repair-priority' : 'priority-' + index).layoutWeight(1).height(38).borderRadius(9)
              .fontColor(this.editorPriority === index ? NativeTone.onAction : NativeTone.accent)
              .backgroundColor(this.editorPriority === index ? NativeTone.action : NativeTone.quiet)
              .onClick(() => { this.editorPriority = index; })
          }, (label: string) => label)
        }.width('100%')
        Row({ space: 8 }) {
          Text('到期日期').fontSize(13).fontColor(NativeTone.secondary).layoutWeight(1)
          Button(this.editorDate || '选择日期', { type: ButtonType.Normal }).id('repair-dueDate').height(36).borderRadius(9)
            .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .onClick(() => {
              if (!this.showDatePicker && !this.editorDate) { this.editorDate = this.today; }
              this.showDatePicker = !this.showDatePicker;
            })
          if (this.editorDate) {
            Button('清除', { type: ButtonType.Normal }).fontColor(NativeTone.secondary).backgroundColor(NativeTone.surface)
              .onClick(() => { this.editorDate = ''; this.editorReminder = ''; this.showDatePicker = false; this.pickerReminder = false; })
          }
        }.width('100%')
        if (this.showDatePicker) {
          DatePicker({ selected: fromDateKey(this.editorDate || this.today) })
            .onDateChange((date: Date) => { this.editorDate = dateKey(date); this.editorMonthAnchor = date.getDate(); })
        }
        if (!this.original?.completedAt) {
          Row({ space: 8 }) {
            Text('到点提醒').layoutWeight(1).fontSize(13).fontColor(NativeTone.secondary)
            Button(this.editorReminder || '不提醒', { type: ButtonType.Normal }).height(36)
              .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!!this.editorDate && !this.busy)
              .onClick(() => {
                this.showDatePicker = false;
                this.pickerReminder = !this.pickerReminder;
              })
            if (this.editorReminder) {
              Button('取消提醒', { type: ButtonType.Normal }).fontSize(12).backgroundColor(NativeTone.surface)
                .fontColor(NativeTone.secondary).onClick(() => { this.editorReminder = ''; this.pickerReminder = false; })
            }
          }.width('100%')
          Text(this.editorDate ? '仅这台手机提醒一次，经系统日历发出。' : '先选择到期日期，再设置提醒时间。')
            .fontColor(NativeTone.secondary).fontSize(12).width('100%')
          if (this.original && this.editorReminder && this.editorDate === this.original.dueDate) {
            Row({ space: 6 }) {
              ForEach(['10 分钟后', '1 小时后', '今晚 21:00'], (label: string, index: number) => {
                Button(label, { type: ButtonType.Normal }).layoutWeight(1).height(35).fontSize(11)
                  .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
                  .onClick(() => { this.snoozeReminder(index); })
              }, (label: string) => label)
            }.width('100%')
            if (this.snoozeMessage) {
              Text(this.snoozeMessage).fontSize(12).fontColor(NativeTone.secondary).width('100%')
            }
          }
          if (this.pickerReminder) {
            TimePicker({ selected: this.pickerDate(this.editorReminder) })
              .useMilitaryTime(true).height(150)
              .onChange((value: TimePickerResult) => {
                this.editorReminder = (value.hour ?? 9).toString().padStart(2, '0') + ':' +
                  (value.minute ?? 0).toString().padStart(2, '0');
              })
            Button('确认时间', { type: ButtonType.Normal }).height(36).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
              .onClick(() => {
                if (!this.editorReminder) { this.editorReminder = '09:00'; }
                this.pickerReminder = false;
              })
          }
        }
        if (this.editorError) {
          Text(this.editorError).fontSize(13).fontColor(NativeTone.danger).width('100%')
        }
      }.width('100%').padding(16).borderRadius(15).backgroundColor(NativeTone.surface)
    }.width('100%').layoutWeight(1).align(Alignment.Top)
    Button('保存待办', { type: ButtonType.Normal }).width('100%').constraintSize({ minHeight: 48 })
      .borderRadius(12).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.busy).onClick(() => { this.saveTask(); })
  }

  @Builder
  private quickEntry() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        TextInput({ placeholder: '输入待办，回车保存', text: this.quickTitle }).id('quick-task-title')
          .layoutWeight(1).height(42).borderRadius(20).backgroundColor(NativeTone.quiet).fontSize(14).maxLength(160).defaultFocus(true).enterKeyType(EnterKeyType.Done)
          .onChange((value: string) => { this.changeQuickInput(value); })
          .onSubmit(() => { this.saveQuick(); })
        Button('从模板', { type: ButtonType.Normal }).height(42).fontSize(13).borderRadius(10)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
          .accessibilityText('从模板添加待办').onClick(() => { this.openTaskTemplates(); })
        Button('保存', { type: ButtonType.Normal }).height(42).borderRadius(10).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
          .enabled(this.quickTitle.trim().length > 0 && !this.quickSaving).onClick(() => { this.saveQuick(); })
      }.width('100%')
      Row({ space: 8 }) {
        Text(this.newTaskDate() ? '到期 ' + dayTitle(this.newTaskDate() ?? this.today) : '不设到期日')
          .fontSize(12).fontColor(NativeTone.secondary).layoutWeight(1)
        if (this.newTaskList()) {
          Text(this.listName(this.newTaskList())).fontSize(12).fontColor(NativeTone.secondary).maxLines(1)
        }
        Button(this.quickContinuous ? '连续✓' : '连续添加', { type: ButtonType.Normal }).height(33).fontSize(12).borderRadius(8)
          .padding({ left: 7, right: 7 })
          .fontColor(this.quickContinuous ? NativeTone.onAction : NativeTone.accent)
          .backgroundColor(this.quickContinuous ? NativeTone.action : NativeTone.quiet)
          .accessibilityText('连续添加' + (this.quickContinuous ? '，已开启' : '，已关闭'))
          .enabled(!this.quickSaving).onClick(() => { this.quickContinuous = !this.quickContinuous; })
        Button('更多', { type: ButtonType.Normal }).height(33).fontSize(12).borderRadius(8)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.expandQuick(); })
        Button('智能整理', { type: ButtonType.Normal }).height(33).fontSize(12).borderRadius(8)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.smartOpen = true; })
        Button('关闭', { type: ButtonType.Normal }).height(33).fontSize(12).borderRadius(8)
          .fontColor(NativeTone.secondary).backgroundColor(NativeTone.surface).onClick(() => { this.closeQuickEntry(); })
      }.width('100%')
      if (this.quickError) {
        Text(this.quickError).fontSize(12).fontColor(NativeTone.danger).width('100%')
      }
    }.width('100%').padding(8).borderRadius(16).backgroundColor(NativeTone.surface)
  }

  @Builder
  private navigation() {
    Row({ space: 3 }) {
      ForEach(['清单', '日历', '浏览'], (label: string) => {
        Button({ type: ButtonType.Normal }) {
          Column({ space: 2 }) {
            this.lineIcon(label === '清单' ? 'list' : label === '日历' ? 'calendar' : 'browse',
              this.page === label ? NativeTone.accent : NativeTone.secondary)
            Text(label).fontSize(12).fontWeight(this.page === label ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(this.page === label ? NativeTone.accent : NativeTone.secondary)
          }.width('100%').height('100%').alignItems(HorizontalAlign.Center).justifyContent(FlexAlign.Center)
        }.layoutWeight(1).height(48).borderRadius(12).padding(0)
          .backgroundColor(this.page === label ? NativeTone.selected : Color.Transparent)
          .accessibilityText(label + (this.page === label ? '，当前页面' : ''))
          .onClick(() => { this.changePage(label); })
      }, (label: string) => label)
    }.width('100%').padding(4).backgroundColor(NativeTone.subduedSurface).borderRadius(17).border({ width: 1, color: NativeTone.border })
  }

  onBackPress(): boolean {
    if (this.quickRescheduleTask) { this.quickRescheduleTask = null; return true; }
    if (this.bulkMoveTarget) { this.bulkMoveTarget = ''; return true; }
    if (this.bulkOpen) {
      if (this.bulkConfirmed.length > 0) { this.bulkConfirmed = []; }
      else { this.closeBulkReschedule(); }
      return true;
    }
    if (this.journalOpen) { this.closeJournal(); return true; }
    if (this.focusPanelTask) { this.focusPanelTask = null; return true; }
    if (this.drawerOpen) { this.drawerOpen = false; return true; }
    if (this.templatesOpen) {
      if (this.templateSelection) { this.templateSelection = ''; }
      else { this.templatesOpen = false; }
      return true;
    }
    if (this.smartOpen) { this.smartOpen = false; return true; }
    if (this.quickOpen && this.screen === AppSection.Main) {
      this.closeQuickEntry();
      return true;
    }
    if (this.editorOpen && !this.busy) {
      this.cancelEditor();
      return true;
    }
    if (this.screen === AppSection.CalendarShare || this.screen === AppSection.SyncStatus ||
      this.screen === AppSection.WidgetSettings || this.screen === AppSection.RecentlyDeleted ||
      this.screen === AppSection.Backup || this.screen === AppSection.Updates || this.screen === AppSection.Archive) {
      this.screen = AppSection.Settings;
      return true;
    }
    if (this.screen === AppSection.Account && !this.busy) {
      this.screen = AppSection.Settings;
      return true;
    }
    if (this.screen === AppSection.Settings) {
      this.screen = AppSection.Main;
      return true;
    }
    return this.editorOpen;
  }

  private headerTitle(): string {
    if (this.screen === AppSection.Settings) {
      return '设置';
    }
    if (this.screen === AppSection.CalendarShare) { return '联动系统日历'; }
    if (this.screen === AppSection.SyncStatus) { return '同步状态'; }
    if (this.screen === AppSection.WidgetSettings) { return '负一屏卡片'; }
    if (this.screen === AppSection.RecentlyDeleted) { return '最近删除'; }
    if (this.screen === AppSection.Backup) { return '备份与恢复'; }
    if (this.screen === AppSection.Archive) { return '完成归档'; }
    if (this.screen === AppSection.Account) {
      return '账号管理';
    }
    if (this.signedIn && this.page === '日历') { return '待办日历'; }
    if (this.signedIn && this.page === '浏览') { return '浏览待办'; }
    return '随身待办';
  }

  private showDrawerFilter(value: string): void {
    this.changePage('清单');
    this.selectedList = value.startsWith('list:') ? value.slice(5) : '';
    this.filter = this.selectedList ? '全部' : value;
    this.query = '';
    this.drawerOpen = false;
  }

  private openJournal(): void {
    const store = this.journal;
    if (!store || this.busy) { return; }
    this.drawerOpen = false;
    this.journalOpen = true;
    try {
      this.journalText = store.load();
      this.journalAvailable = true;
      this.journalStatus = '仅保存在这台手机，不同步。';
    } catch (_) {
      this.journalAvailable = false;
      this.journalStatus = '无法读取随记，请返回后重试。';
    }
  }

  private scheduleJournalSave(value: string): void {
    this.journalText = value;
    this.journalStatus = '正在保存到本机…';
    if (this.journalSaveTimer >= 0) { clearTimeout(this.journalSaveTimer); }
    this.journalSaveTimer = setTimeout(() => { this.flushJournal(); }, 300);
  }

  private flushJournal(): boolean {
    if (this.journalSaveTimer >= 0) { clearTimeout(this.journalSaveTimer); this.journalSaveTimer = -1; }
    if (!this.journal || !this.journalOpen || !this.journalAvailable) { return true; }
    try {
      this.journal.save(this.journalText);
      this.journalStatus = '已保存到本机，不同步。';
      return true;
    } catch (_) {
      this.journalStatus = '保存失败，内容仍在编辑框。退出前请重试。';
      return false;
    }
  }

  private closeJournal(): void {
    if (this.flushJournal()) { this.journalOpen = false; }
  }

  @Builder
  private journalScreen() {
    Row({ space: 8 }) {
      Text('随记').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
      Button('返回', { type: ButtonType.Normal }).borderRadius(9).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
        .onClick(() => { this.closeJournal(); })
    }.width('100%')
    if (this.journalAvailable) {
      TextArea({ placeholder: '随手写点什么…', text: this.journalText }).width('100%').layoutWeight(1)
        .maxLength(50000).padding(14).backgroundColor(NativeTone.surface).borderRadius(12)
        .onChange((value: string) => { this.scheduleJournalSave(value); })
    }
    Row({ space: 8 }) {
      Text(this.journalStatus).fontSize(12).fontColor(NativeTone.secondary).layoutWeight(1)
      if (this.journalAvailable && this.journalStatus.startsWith('保存失败')) {
        Button('重试保存', { type: ButtonType.Normal }).height(32).fontSize(12).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
          .onClick(() => { this.flushJournal(); })
      }
    }.width('100%')
  }

  private openBulkReschedule(overdue: boolean = false, mode: string = 'date'): void {
    if (this.busy || !this.store) { return; }
    if (this.page === '清单') { this.rememberOffset(this.listScroller, this.page); }
    this.quickOpen = false;
    this.bulkOpen = true;
    this.bulkMode = mode;
    this.bulkTargetList = this.selectedList || this.lists[0]?.id || '';
    this.bulkOverdue = overdue;
    this.bulkIds = [];
    this.bulkConfirmed = [];
    this.bulkQuery = '';
    this.bulkError = '';
    this.setBulkDay(1);
  }

  private closeBulkReschedule(): void {
    this.bulkOpen = false;
    this.bulkIds = [];
    this.bulkConfirmed = [];
    this.bulkQuery = '';
    this.bulkError = '';
  }

  private setBulkDay(choice: number): void {
    this.bulkDayChoice = choice;
    this.bulkDate = choice === 3 ? null : quickRescheduleDate(dateKey(new Date()), choice);
    this.bulkConfirmed = [];
    this.bulkError = '';
  }

  private bulkRows(): Todo[] {
    const key = JSON.stringify([this.bulkQuery, this.bulkOverdue, this.today, this.selectedList, this.bulkMode]);
    if (this.bulkSource !== this.tasks || this.bulkFilter !== key) {
      this.bulkSource = this.tasks;
      this.bulkFilter = key;
      const candidates = this.bulkOverdue ? this.tasks.filter((task: Todo) => isOverdue(task, this.today) &&
        (!this.selectedList || task.listId === this.selectedList)) : this.tasks;
      const query = this.bulkQuery.trim().toLowerCase();
      this.bulkVisible = this.bulkMode === 'move' ? candidates.filter((task: Todo) =>
        !query || task.title.toLowerCase().includes(query) || (task.notes ?? '').toLowerCase().includes(query)) :
        bulkSearch(candidates, this.bulkQuery);
    }
    return this.bulkVisible;
  }

  private bulkEligible(task: Todo): boolean {
    if (this.bulkMode === 'move') {
      return !!this.bulkTargetList && this.lists.some((list: TodoList) => list.id === this.bulkTargetList) && task.listId !== this.bulkTargetList;
    }
    return !task.completedAt && (this.bulkMode === 'complete' || task.dueDate !== this.bulkDate);
  }

  private bulkSelection(): Todo[] {
    const selected = new Set<string>(this.bulkIds);
    return this.tasks.filter((task: Todo) => selected.has(task.id) && this.bulkEligible(task));
  }

  private bulkCount(): number { return this.bulkSelection().length; }

  private bulkActionLabel(): string {
    return this.bulkMode === 'move' ? '移动' : this.bulkMode === 'complete' ? '完成' : '改期';
  }

  private bulkListOptions(): SelectOption[] {
    return this.lists.map((list: TodoList): SelectOption => ({ value: list.name }));
  }

  private toggleBulkTask(id: string, checked: boolean): void {
    if (checked && !this.bulkIds.includes(id)) { this.bulkIds = this.bulkIds.concat(id); }
    else if (!checked) { this.bulkIds = this.bulkIds.filter((value: string) => value !== id); }
    this.bulkError = '';
  }

  private prepareBulkReschedule(): void {
    this.bulkError = '';
    this.bulkConfirmed = this.bulkSelection().map((row: Todo) => row.id);
  }

  private async saveBulkReschedule(): Promise<void> {
    const store = this.store;
    if (!store || this.busy || this.bulkConfirmed.length === 0) { return; }
    this.busy = true;
    let count: number = 0;
    const action = this.bulkActionLabel();
    try {
      await this.localSaveTail;
      if (this.store !== store) { return; }
      if (this.bulkMode === 'move') { count = store.bulkMoveToList(this.bulkConfirmed, this.bulkTargetList); }
      else if (this.bulkMode === 'complete') { count = store.bulkComplete(this.bulkConfirmed); }
      else { count = store.bulkReschedule(this.bulkConfirmed, this.bulkDate); }
    } catch (_) {
      this.bulkError = '保存失败，未提交任何批量操作。请重试。';
      return;
    } finally { this.busy = false; }
    if (count === 0) {
      this.bulkConfirmed = [];
      this.bulkError = '待办状态已变化，请重新核对确认。';
      return;
    }
    this.closeBulkReschedule();
    this.display(store, true);
    this.getUIContext().getPromptAction().showToast({ message: action + '已保存 ' + count.toString() + ' 项。' });
  }

  @Builder
  private bulkReschedulePage() {
    Row({ space: 8 }) {
      Text('批量操作').fontSize(26).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
      Button('返回', { type: ButtonType.Normal }).borderRadius(9).backgroundColor(NativeTone.quiet).fontColor(NativeTone.accent)
        .enabled(!this.busy).onClick(() => {
          if (this.bulkConfirmed.length > 0) { this.bulkConfirmed = []; this.bulkError = ''; }
          else { this.closeBulkReschedule(); }
        })
    }.width('100%')
    if (this.bulkConfirmed.length > 0) {
      Column({ space: 9 }) {
        Text('确认' + this.bulkActionLabel() + ' ' + this.bulkConfirmed.length.toString() + ' 项待办' +
          (this.bulkMode === 'move' ? '至「' + this.listName(this.bulkTargetList) + '」' :
          this.bulkMode === 'date' ? '至 ' + (this.bulkDate ? dayTitle(this.bulkDate) : '无到期日') : '') + '？')
          .fontSize(18).fontColor(NativeTone.ink).width('100%')
        Text(this.bulkMode === 'complete' ? '完成重复待办会按原规则生成下一次任务。' :
          this.bulkMode === 'date' && !this.bulkDate ? '清除日期后涉及的重复任务将停止重复，提醒也会取消。' : '先保存在本地，再按原同步队列上传。')
          .fontSize(13).fontColor(NativeTone.secondary).width('100%')
      }.width('100%').padding(14).borderRadius(12).backgroundColor(NativeTone.surface)
      Blank().layoutWeight(1)
    } else {
      Row({ space: 6 }) {
        ForEach(['date', 'move', 'complete'], (mode: string) => {
          Button(mode === 'date' ? '改期' : mode === 'move' ? '移动' : '完成', { type: ButtonType.Normal })
            .layoutWeight(1).height(35).fontColor(this.bulkMode === mode ? NativeTone.onAction : NativeTone.accent)
            .backgroundColor(this.bulkMode === mode ? NativeTone.action : NativeTone.quiet)
            .enabled(mode !== 'move' || this.listSupport)
            .onClick(() => { this.bulkMode = mode; this.bulkIds = []; this.bulkError = ''; })
        }, (mode: string) => mode)
      }.width('100%')
      if (this.bulkMode === 'move') {
        if (this.lists.length) {
          Select(this.bulkListOptions()).selected(Math.max(0, this.lists.findIndex((list: TodoList) => list.id === this.bulkTargetList)))
            .value(this.bulkTargetList ? this.listName(this.bulkTargetList) : '选择目标清单')
            .onSelect((index: number) => { this.bulkTargetList = this.lists[index]?.id ?? ''; this.bulkIds = []; })
        } else { Text('请先创建目标清单').fontSize(13).fontColor(NativeTone.secondary) }
      }
      if (this.bulkMode === 'date') {
        Row({ space: 8 }) {
          ForEach(['今天', '明天', '下周一', '清除日期'], (label: string, index: number) => {
            Button(label, { type: ButtonType.Normal }).height(36).fontSize(13)
              .fontColor(this.bulkDayChoice === index ? NativeTone.onAction : NativeTone.accent)
              .backgroundColor(this.bulkDayChoice === index ? NativeTone.action : NativeTone.quiet)
              .onClick(() => { this.setBulkDay(index); })
          }, (label: string) => label)
        }.width('100%')
      }
      Row({ space: 8 }) {
        Button('全选当前结果', { type: ButtonType.Normal }).height(32).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
          .onClick(() => { this.bulkIds = Array.from(new Set<string>(this.bulkIds.concat(this.bulkRows().filter((task: Todo) => this.bulkEligible(task)).map((task: Todo) => task.id)))); })
        Button('清空选择', { type: ButtonType.Normal }).height(32).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).onClick(() => { this.bulkIds = []; })
      }.width('100%')
      TextInput({ placeholder: '搜索待办', text: this.bulkQuery }).height(41).backgroundColor(NativeTone.surface)
        .onChange((value: string) => { this.bulkQuery = value; })
      if (this.bulkRows().length === 0) {
        Text('没有符合条件的待办').fontSize(13).fontColor(NativeTone.secondary).padding(10)
      }
      List({ space: 6 }) {
        Repeat<Todo>(this.bulkRows()).each((entry: RepeatItem<Todo>) => {
          ListItem() {
            Row({ space: 8 }) {
              Checkbox({ name: 'bulk:' + entry.item.id }).select(this.bulkIds.includes(entry.item.id))
                .enabled(this.bulkEligible(entry.item)).selectedColor(NativeTone.action)
                .accessibilityText('选择 ' + entry.item.title)
                .onChange((checked: boolean) => { this.toggleBulkTask(entry.item.id, checked); })
              Column({ space: 4 }) {
                Text(entry.item.title).fontSize(15).fontColor(NativeTone.ink).width('100%').maxLines(2)
                Text(!this.bulkEligible(entry.item) ? '无需操作' : entry.item.dueDate ? dueLabel(entry.item, this.today) : '无截止日期')
                  .fontSize(12).fontColor(NativeTone.secondary).width('100%')
              }.layoutWeight(1).onClick(() => {
                if (this.bulkEligible(entry.item)) { this.toggleBulkTask(entry.item.id, !this.bulkIds.includes(entry.item.id)); }
              })
            }.width('100%').padding(8).borderRadius(10).backgroundColor(NativeTone.surface)
          }
        }).key((task: Todo) => task.id + ':' + task.updatedAt).virtualScroll()
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
    }
    if (this.bulkError) { Text(this.bulkError).fontSize(13).fontColor(NativeTone.danger).width('100%') }
    Button(this.bulkConfirmed.length > 0 ? '确认' + this.bulkActionLabel() + ' ' + this.bulkConfirmed.length.toString() + ' 项' :
      '下一步 · 已选 ' + this.bulkCount().toString() + ' 项', { type: ButtonType.Normal })
      .width('100%').height(44).borderRadius(10).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
      .enabled(!this.busy && (this.bulkConfirmed.length > 0 || this.bulkCount() > 0)).onClick(() => {
        if (this.bulkConfirmed.length > 0) { this.saveBulkReschedule(); }
        else { this.prepareBulkReschedule(); }
      })
  }

  private async pickBackup(writing: boolean): Promise<void> {
    const store = this.store;
    if (!store || this.busy) { return; }
    this.busy = true;
    this.backupPlan = null;
    this.backupDocument = null;
    this.backupMessage = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      if (writing) {
        if (await exportBackup(context, makeBackup(store.visible(), store.lists))) {
          this.backupMessage = '已导出。备份包含待办标题和备注，请妥善保存。';
        }
      } else {
        const backup = await openBackup(context);
        if (backup && this.store === store) {
          this.backupPlan = planBackup(backup, store.visible(), store.lists);
          this.backupDocument = backup;
        }
      }
    } catch (error) {
      const message = (error as Error).message ?? '';
      this.backupMessage = /[一-鿿]/.test(message) ? message : '无法读取或写入备份文件。';
    } finally {
      this.busy = false;
    }
  }

  private confirmBackup(): void {
    const store = this.store;
    const backup = this.backupDocument;
    if (!store || !backup || !this.backupPlan || this.busy) { return; }
    try {
      const current = planBackup(backup, store.visible(), store.lists);
      if (JSON.stringify(current) !== JSON.stringify(this.backupPlan)) {
        this.backupPlan = current;
        this.backupMessage = '待办已发生变化，请核对新的预览。';
        return;
      }
      if (!store.archiveSupport && current.tasks.some((task: Todo) => !!task.archivedAt)) {
        throw new Error('当前服务不支持归档备份恢复，请更新后重试。');
      }
      store.importBackup(current.lists, current.tasks, current.skipped);
      this.backupBatchId = '';
      this.backupFilter = '全部';
      this.backupDetail = '';
      this.backupPlan = null;
      this.backupDocument = null;
      this.backupMessage = current.lists.length || current.tasks.length ?
        '恢复内容已保存到本机，可在明细核对同步进度。' : '本次未新增项目，可在明细查看重复和冲突。';
      this.display(store, true);
    } catch (error) {
      this.backupMessage = (error as Error).message || '无法恢复备份。';
    }
  }

  @Builder
  private backupPanel() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Button('导出备份').layoutWeight(1).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.busy)
          .onClick(() => { this.pickBackup(true); })
        Button('选择备份文件').layoutWeight(1).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
          .onClick(() => { this.pickBackup(false); })
      }.width('100%')
      if (this.backupPlan) {
        Text('新增 ' + this.backupPlan.lists.length.toString() + ' 个清单、' +
          this.backupPlan.tasks.length.toString() + ' 条待办').fontSize(16).fontColor(NativeTone.ink).width('100%')
        Text('跳过重复 ' + this.backupPlan.duplicates.toString() + ' 条，保留当前冲突 ' +
          this.backupPlan.conflicts.length.toString() + ' 条').fontSize(13).fontColor(NativeTone.secondary).width('100%')
        if (this.backupPlan.conflicts.length) {
          Text('冲突示例：' + this.backupPlan.conflicts.slice(0, 5).join('、'))
            .fontSize(13).fontColor(NativeTone.danger).width('100%')
        }
        Button('确认并记录恢复结果').width('100%').backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).enabled(!this.busy)
          .onClick(() => { this.confirmBackup(); })
      }
      if (this.backupMessage) {
        Text(this.backupMessage).fontSize(13).fontColor(NativeTone.secondary).width('100%')
      }
      if (!this.backupPlan && this.backupBatches.length) {
        Text('恢复历史').fontSize(17).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.backupBatches, (batch: BackupBatch) => {
              Button(batch.createdAt ? new Date(batch.createdAt).toLocaleString() : '旧版恢复记录',
                { type: ButtonType.Normal }).height(32).fontSize(11)
                .backgroundColor(this.backupBatchId === batch.id ? NativeTone.action : NativeTone.quiet)
                .fontColor(this.backupBatchId === batch.id ? NativeTone.onAction : NativeTone.accent)
                .onClick(() => { this.selectBackupBatch(batch.id); })
            }, (batch: BackupBatch) => batch.id)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%')
        Text('新增 ' + this.backupCount('新增') + ' · 重复 ' + this.backupCount('跳过重复') +
          ' · 冲突 ' + this.backupCount('保留冲突') + ' · 待上传 ' + this.backupCount('待上传') + ' · 失败 ' + this.backupCount('同步失败'))
          .fontSize(12).fontColor(NativeTone.secondary).width('100%')
        Scroll() {
          Row({ space: 6 }) {
            ForEach(['全部','新增','跳过重复','保留冲突','待上传','同步失败','云端已接收','Windows 已确认','待核对'], (label: string) => {
              Button(label, { type: ButtonType.Normal }).height(32).fontSize(11)
                .backgroundColor(this.backupFilter === label ? NativeTone.action : NativeTone.quiet)
                .fontColor(this.backupFilter === label ? NativeTone.onAction : NativeTone.accent)
                .onClick(() => { this.backupFilter = label; this.backupDetail = ''; })
            }, (label: string) => label)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%')
        if (this.backupDetail) {
          Text(this.backupDetail).fontSize(13).fontColor(NativeTone.secondary).width('100%').maxLines(4)
        }
        List({ space: 4 }) {
          Repeat<BackupReceiptRow>(this.filteredBackupRows())
            .each((entry: RepeatItem<BackupReceiptRow>) => {
              ListItem() {
                Button(entry.item.status + ' · ' + (entry.item.entry.kind === 'list' ? '清单 · ' : '待办 · ') +
                  entry.item.entry.title, { type: ButtonType.Normal })
                  .width('100%').fontSize(12).fontColor(NativeTone.ink).backgroundColor(NativeTone.subduedSurface)
                  .onClick(() => { this.selectBackupRow(entry.item); })
              }
            }).key((row: BackupReceiptRow) => row.entry.kind + ':' + row.entry.id + ':' + row.entry.outcome).virtualScroll()
        }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
      }
    }.width('100%').layoutWeight(1).padding(12).backgroundColor(NativeTone.surface).borderRadius(12)
  }

  private loadBackupHistory(store: TaskStore): void {
    this.backupBatches = store.backupBatches();
    if (!this.backupBatches.some((batch: BackupBatch) => batch.id === this.backupBatchId)) {
      this.backupBatchId = this.backupBatches[0]?.id ?? '';
    }
    this.backupRows = store.backupReceiptRows(this.syncState, this.backupBatchId);
  }

  private selectBackupBatch(id: string): void {
    this.backupBatchId = id;
    this.backupDetail = '';
    this.backupFilter = '全部';
    if (this.store) { this.loadBackupHistory(this.store); }
  }

  private backupCount(status: string): string {
    return this.backupRows.filter((row: BackupReceiptRow) =>
      status === '新增' ? row.entry.outcome === 'added' : row.status === status).length.toString();
  }

  private filteredBackupRows(): BackupReceiptRow[] {
    return this.backupRows.filter((row: BackupReceiptRow) => this.backupFilter === '全部' ||
      (this.backupFilter === '新增' ? row.entry.outcome === 'added' : row.status === this.backupFilter));
  }

  private selectBackupRow(row: BackupReceiptRow): void {
    const task = row.entry.kind === 'task' ? this.tasks.find((item: Todo) => item.id === row.entry.id) : undefined;
    this.backupDetail = (task?.title ?? row.entry.title) + (task?.dueDate ? ' · 到期 ' + task.dueDate : '') + ' · ' + row.status +
      (row.note ? '\n' + row.note : '');
  }

  @Builder
  private mainContent() {
    Column({ space: 8 }) {
      if (this.bulkMoveTarget && this.signedIn) {
        BulkMovePanel({ tasks: this.tasks, lists: this.lists, destination: this.bulkMoveTarget,
          onClose: () => { this.bulkMoveTarget = ''; }, onMove: (ids: string[]): string => this.moveIntoSelectedList(ids) })
      } else if (this.bulkOpen && this.signedIn) {
        this.bulkReschedulePage()
      } else if (this.journalOpen && this.signedIn) {
        this.journalScreen()
      } else if (this.focusPanelTask && this.signedIn) {
        this.focusScreen(this.focusPanelTask)
      } else if (this.screen === AppSection.Updates) {
        UpdatePanel({ onClose: () => { this.screen = AppSection.Settings; } })
      } else if (this.templatesOpen && this.signedIn) {
        TaskTemplatePanel({ templates: this.availableTemplates, tasks: this.tasks, selectedId: this.templateSelection,
          onClose: () => { this.templatesOpen = false; }, onSelect: (id: string) => { this.templateSelection = id; },
          onSave: (name: string, ids: string[]): string => this.saveTaskTemplate(name, ids),
          onApply: (id: string, due: string | null) => { this.applyTaskTemplate(id, due); } })
      } else if (this.smartOpen && this.signedIn) {
        SmartTaskPanel({ initialText: this.editorOpen ? this.editorTitle : this.quickTitle,
          initialDate: this.editorOpen ? this.editorDate : this.newTaskDate() ?? '', initialNotes: this.editorOpen ? this.editorNotes : '',
          initialPriority: this.editorOpen ? this.editorPriority : 0,
          showScheduleHint: this.editorOpen && (this.editorRepeat !== 'none' || !!this.editorReminder),
          onClose: () => { this.smartOpen = false; },
          onSave: (drafts: SmartTaskDraft[]): string => this.saveSmartDrafts(drafts) })
      } else if (this.editorOpen && this.signedIn) {
        this.editor()
      } else {
        Row({ space: 8 }) {
          if (this.signedIn && this.screen === AppSection.Main) {
            Button({ type: ButtonType.Normal }) { this.lineIcon('menu', NativeTone.ink) }
              .width(44).height(44).padding(0).borderRadius(22)
              .backgroundColor(NativeTone.selected).accessibilityText('打开待办筛选')
              .enabled(!this.busy).onClick(() => { this.drawerOpen = true; })
          }
          Text(this.headerTitle()).fontSize(25).fontWeight(FontWeight.Medium)
            .fontColor(NativeTone.ink).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.screen === AppSection.Main) {
            Button({ type: ButtonType.Normal }) { this.lineIcon('settings', NativeTone.ink) }
              .width(44).height(44).padding(0).borderRadius(22).backgroundColor(NativeTone.selected)
              .accessibilityText('设置').enabled(!this.busy).onClick(() => { this.screen = AppSection.Settings; })
          } else {
            Button('返回', { type: ButtonType.Normal }).height(44).borderRadius(22)
              .fontSize(14).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
              .enabled(!this.busy).onClick(() => {
                this.screen = this.screen === AppSection.Settings ? AppSection.Main : AppSection.Settings;
              })
          }
        }.width('100%')
        if (this.screen === AppSection.Settings) {
          this.settings()
        } else if (this.screen === AppSection.CalendarShare) {
          this.calendarSharingSettings()
        } else if (this.screen === AppSection.SyncStatus && this.signedIn) {
          this.syncStatusSettings()
        } else if (this.screen === AppSection.WidgetSettings) {
          WidgetSettings()
        } else if (this.screen === AppSection.RecentlyDeleted && this.signedIn) {
          this.recentlyDeletedPage()
        } else if (this.screen === AppSection.Archive && this.signedIn) {
          this.archivePage()
        } else if (this.screen === AppSection.Backup && this.signedIn) {
          this.backupPanel()
        } else if (this.screen === AppSection.Account || !this.signedIn) {
          Scroll() { this.account() }.width('100%').layoutWeight(1).align(Alignment.Top)
        } else {
          if (showMainSyncWarning(this.syncAuthRequired, this.failed, this.uploadError)) {
            this.syncBar()
          }
          if (this.page === '清单' && this.filter === '逾期' && !this.query.trim()) {
            Button('整理逾期待办', { type: ButtonType.Normal }).height(34)
              .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet).enabled(!this.busy)
              .onClick(() => { this.openBulkReschedule(true); })
          }
          if (this.focusTaskId && (this.focusStatus === 'running' || this.focusStatus === 'paused' || this.focusMode === 'rest')) {
            Row({ space: 6 }) {
              Button((this.focusMode === 'rest' ? '休息 ' : '专注 ') + this.focusTime() + ' · 查看计时',
                { type: ButtonType.Normal }).height(30).fontSize(12).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
                .enabled(!this.busy).onClick(() => { this.openActiveFocus(); })
              Button('结束', { type: ButtonType.Normal }).height(30).fontSize(12).fontColor(NativeTone.secondary)
                .backgroundColor(NativeTone.surface).onClick(() => { this.resetFocus(); })
            }.width('100%')
          }
          if (this.reminderMessage) {
            Row({ space: 6 }) {
              Text(this.reminderMessage).fontSize(12).fontColor(NativeTone.danger).layoutWeight(1)
              Button('知道了', { type: ButtonType.Normal }).height(29).fontSize(11)
                .backgroundColor(NativeTone.surface).fontColor(NativeTone.secondary).onClick(() => { this.reminderMessage = ''; })
            }.width('100%')
          }
          if (this.undoTask) {
            Row({ space: 8 }) {
              Text(this.undoKind === 'delete' ? '已删除待办' : this.undoKind === 'date' ? '已修改到期日' : '已更改完成状态').fontSize(13).fontColor(NativeTone.ink).layoutWeight(1)
              Button('撤销', { type: ButtonType.Normal }).height(32).fontSize(13)
                .fontColor(NativeTone.accent).backgroundColor(NativeTone.surface).borderRadius(8)
                .enabled(!this.busy).onClick(() => { this.undoLastChange(); })
            }.width('100%').padding(6).borderRadius(8).backgroundColor(NativeTone.quiet)
          }
          Stack({ alignContent: Alignment.BottomEnd }) {
            Column({ space: 8 }) {
              if (this.page === '浏览') {
                this.browseContent()
              } else if (this.page === '日历') {
                this.workList('日历', this.calendarScroller)
              } else {
                this.workList('清单', this.listScroller)
              }
            }.height('100%').width('100%')
            if (!this.quickOpen) {
              Button({ type: ButtonType.Circle }) {
                Stack({ alignContent: Alignment.Center }) {
                  Row().width(19).height(2.5).borderRadius(1.25).backgroundColor(NativeTone.onAction)
                  Row().width(2.5).height(19).borderRadius(1.25).backgroundColor(NativeTone.onAction)
                }.width('100%').height('100%')
              }.width(55).height(55).padding(0).backgroundColor(NativeTone.action)
                .margin({ right: 4, bottom: 8 }).accessibilityText('快速新建待办')
                .enabled(!this.busy && !this.quickSaving).onClick(() => { this.quickError = ''; this.quickOpen = true; })
            }
          }.width('100%').layoutWeight(1).constraintSize({ minHeight: 0 }).clip(true)
          // Keep both composer rows and navigation in the resized viewport.
          // Only the scrollable task area gives up height as the IME opens.
          if (this.quickOpen) {
            this.quickEntry()
          }
          this.navigation()
        }
      }
    }.width('100%').height('100%').padding({ top: 10, bottom: 8, left: 14, right: 14 })
      .backgroundColor(NativeTone.background).alignItems(HorizontalAlign.Start)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { this.syncCadence.noteActivity(Date.now()); } })
      .accessibilityLevel(this.drawerOpen || this.quickRescheduleTask ? 'no-hide-descendants' : 'auto')
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      this.mainContent()
      if (this.drawerOpen) {
        Row().width('100%').height('100%').backgroundColor(NativeTone.overlay)
          .onClick(() => { this.drawerOpen = false; }).accessibilityText('关闭待办筛选')
        TodoDrawer({
          selected: this.selectedList ? 'list:' + this.selectedList : this.filter,
          lists: this.lists,
          listSupport: this.listSupport,
          tagsSupport: this.tagsSupport,
          tagRows: this.viewCache.tags(this.tasks),
          tasks: this.tasks,
          onChangeList: (id: string, name: string, removing: boolean): Promise<string> => this.changeList(id, name, removing),
          allCount: pendingFilterCount(this.tasks, '全部', this.today),
          todayCount: pendingFilterCount(this.tasks, '今天', this.today),
          overdueCount: pendingFilterCount(this.tasks, '逾期', this.today),
          importantCount: pendingFilterCount(this.tasks, '重要', this.today),
          onSelect: (value: string) => { this.showDrawerFilter(value); },
          onTemplates: () => { this.openTaskTemplates(); },
          onJournal: () => { this.openJournal(); },
          onClose: () => { this.drawerOpen = false; }
        }).width('78%').height('100%').constraintSize({ maxWidth: 340 })
      }
      if (this.quickRescheduleTask) {
        Stack({ alignContent: Alignment.Bottom }) {
          Row().width('100%').height('100%').backgroundColor(NativeTone.overlay)
            .onClick(() => { this.quickRescheduleTask = null; }).accessibilityText('关闭改期面板')
          Column() {
            this.quickReschedulePanel(this.quickRescheduleTask)
          }.width('100%').padding({ left: 15, right: 15, bottom: 14 })
        }.width('100%').height('100%')
      }
    }.width('100%').height('100%')
  }
}
