import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { calendarManager } from '@kit.CalendarKit';
import { fileIo as fs } from '@kit.CoreFileKit';

export interface ReminderTask {
  id: string;
  title: string;
  dueDate: string | null;
  completedAt: string | null;
}

interface ReminderRecord {
  id: string;
  time: string;
  title: string;
  date: string;
  suspended?: boolean;
  pending?: boolean;
  snoozeUntil?: number;
}

const REQUIRED_PERMISSIONS: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];

export class LocalReminders {
  private context: common.UIAbilityContext;
  private file: string;
  private calendarName: string;
  private records: ReminderRecord[] = [];
  private busy: Promise<void> = Promise.resolve();
  private unreadable: boolean = false;

  constructor(context: common.UIAbilityContext, accountId: string) {
    this.context = context;
    const account = encodeURIComponent(accountId);
    this.file = context.filesDir + '/todo-reminders-' + account + '.json';
    this.calendarName = 'xyz.yhxi.suishendaiban.reminders.' + account;
    try {
      if (fs.accessSync(this.file)) {
        const records = JSON.parse(fs.readTextSync(this.file)) as ReminderRecord[];
        if (!Array.isArray(records)) { throw new Error('Invalid reminder records'); }
        this.records = records;
      }
    } catch (error) {
      this.unreadable = (error as BusinessError).code !== 13900002;
    }
  }

  timeFor(taskId: string): string {
    return this.records.find((item: ReminderRecord) => item.id === taskId)?.time ?? '';
  }

  nextReminderFor(taskId: string, now: number = Date.now()): number {
    const record = this.records.find((item: ReminderRecord) => item.id === taskId);
    if (!record || record.suspended || record.pending) { return 0; }
    try {
      const time = record.snoozeUntil ?? this.eventDate(record.date, record.time);
      return time > now ? time : 0;
    } catch (_) {
      return 0;
    }
  }

  snoozeFor(taskId: string): number {
    const until = this.records.find((item: ReminderRecord) => item.id === taskId)?.snoozeUntil ?? 0;
    return until > Date.now() ? until : 0;
  }

  snooze(taskId: string, title: string, dueDate: string, choice: number, now: number = Date.now()): Promise<void> {
    return this.run(async () => {
      const existing = this.records.find((item: ReminderRecord) => item.id === taskId);
      if (!existing) { throw new Error('请先设置到点提醒。'); }
      const evening = new Date(now);
      evening.setHours(21, 0, 0, 0);
      const until = choice === 0 ? now + 600000 : choice === 1 ? now + 3600000 : evening.getTime();
      if (until <= Date.now()) { throw new Error('今晚 21:00 已过，请选择 10 分钟或 1 小时。'); }
      await this.install({ id: taskId, title: title, date: dueDate, time: existing.time, snoozeUntil: until }, until, true);
    });
  }

  taskIds(): string[] {
    return this.records.map((item: ReminderRecord) => item.id);
  }

  private save(records: ReminderRecord[]): void {
    try {
      const temporary = this.file + '.tmp';
      const fd = fs.openSync(temporary, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(fd.fd, JSON.stringify(records)); } finally { fs.closeSync(fd); }
      fs.renameSync(temporary, this.file);
      this.records = records;
    } catch (_) {
      throw new Error('无法保存手机提醒设置，请稍后重试。');
    }
  }

  private run(operation: () => Promise<void>): Promise<void> {
    const result = this.busy.then(async () => {
      if (this.unreadable) { throw new Error('无法读取手机提醒设置，请稍后重试。'); }
      await operation();
    });
    this.busy = result.catch(() => {});
    return result;
  }

  private async openCalendar(explicit: boolean): Promise<calendarManager.Calendar | null> {
    if (explicit) {
      const permission = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, REQUIRED_PERMISSIONS);
      if (permission.authResults.length !== REQUIRED_PERMISSIONS.length ||
        permission.authResults.some((result: number) => result !== 0)) {
        throw new Error('没有日历权限。请在系统设置中允许随身待办读取和写入日历。');
      }
    }
    try {
      const manager = calendarManager.getCalendarManager(this.context);
      const calendars = await manager.getAllCalendars();
      const match = calendars.find((item: calendarManager.Calendar) =>
        item.getAccount().name === this.calendarName && item.getAccount().type === calendarManager.CalendarType.LOCAL);
      if (match || !explicit) { return match ?? null; }
      const calendar = await manager.createCalendar({
        name: this.calendarName, type: calendarManager.CalendarType.LOCAL, displayName: '随身待办提醒'
      });
      await calendar.setConfig({ enableReminder: true });
      return calendar;
    } catch (_) {
      throw new Error('无法访问系统日历，请确认随身待办有日历读写权限后重试。');
    }
  }

  private marker(taskId: string): string {
    return '[SuishenTodo reminder] ' + this.calendarName + '/' + encodeURIComponent(taskId);
  }

  private eventDate(date: string | null, time: string): number {
    if (!date || !/^\d{4}-\d{2}-\d{2}$/.test(date) || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(time)) {
      throw new Error('请先选到期日，再设置提醒时间（HH:mm）。');
    }
    const day = date.split('-').map(Number);
    const clock = time.split(':').map(Number);
    const local = new Date(day[0], day[1] - 1, day[2], clock[0], clock[1], 0, 0);
    if (local.getFullYear() !== day[0] || local.getMonth() !== day[1] - 1 || local.getDate() !== day[2] ||
      local.getHours() !== clock[0] || local.getMinutes() !== clock[1]) {
      throw new Error('这个日期或时间在当前时区无效。');
    }
    return local.getTime();
  }

  private async events(calendar: calendarManager.Calendar, taskId: string): Promise<calendarManager.Event[]> {
    const marker = this.marker(taskId);
    const events = await calendar.getEvents(undefined, ['id', 'description']);
    return events.filter((event: calendarManager.Event) => event.description === marker && (event.id ?? 0) > 0);
  }

  private async install(record: ReminderRecord, start: number, explicit: boolean): Promise<void> {
    const calendar = await this.openCalendar(explicit);
    if (!calendar) { throw new Error('系统中的随身待办日历已移除，请重新设置提醒。'); }
    this.save(this.records.filter((old: ReminderRecord) => old.id !== record.id).concat({
      id: record.id, time: record.time, title: record.title, date: record.date, snoozeUntil: record.snoozeUntil, pending: true
    }));
    try {
      const existing = await this.events(calendar, record.id);
      const event: calendarManager.Event = {
        type: calendarManager.EventType.NORMAL,
        title: record.title,
        startTime: start,
        endTime: start + 60000,
        isAllDay: false,
        reminderTime: [0],
        description: this.marker(record.id)
      };
      if (existing.length > 0) {
        event.id = existing[0].id;
        await calendar.updateEvent(event);
        for (let i = 1; i < existing.length; i++) {
          await calendar.deleteEvent(existing[i].id as number);
        }
      } else {
        const id = await calendar.addEvent(event);
        if (id <= 0) { throw new Error('Invalid calendar event ID'); }
      }
    } catch (_) {
      throw new Error('系统日历未能创建或更新这条提醒。请检查权限后重试。');
    }
    this.save(this.records.filter((old: ReminderRecord) => old.id !== record.id).concat(record));
  }

  set(taskId: string, title: string, dueDate: string | null, time: string): Promise<void> {
    return this.run(async () => {
      if (!time) { await this.remove([taskId]); return; }
      const start = this.eventDate(dueDate, time);
      if (start <= Date.now()) { throw new Error('提醒时间必须晚于现在。'); }
      await this.install({ id: taskId, title: title, date: dueDate as string, time: time }, start, true);
    });
  }

  private async reconcileOne(taskId: string, title: string, dueDate: string | null, active: boolean): Promise<void> {
    const existing = this.records.find((record: ReminderRecord) => record.id === taskId);
    if (!existing) { return; }
    if (!active || !dueDate) { await this.remove([taskId], true); return; }
    const start = existing.snoozeUntil ?? this.eventDate(dueDate, existing.time);
    if (start <= Date.now()) { await this.remove([taskId], true); return; }
    if (!existing.suspended && !existing.pending && existing.date === dueDate && existing.title === title) { return; }
    await this.install({ id: taskId, title: title, date: dueDate, time: existing.time, snoozeUntil: existing.snoozeUntil }, start, false);
  }

  reconcile(taskId: string, title: string, dueDate: string | null, active: boolean): Promise<void> {
    return this.run(() => this.reconcileOne(taskId, title, dueDate, active));
  }

  reconcileAll(tasks: ReminderTask[]): Promise<void> {
    return this.run(async () => {
      let firstError: Error | null = null;
      for (const id of this.taskIds()) {
        const task = tasks.find((candidate: ReminderTask) => candidate.id === id);
        try {
          await this.reconcileOne(id, task?.title ?? '', task?.dueDate ?? null, !!task && !task.completedAt);
        } catch (error) {
          if (!firstError) { firstError = error as Error; }
        }
      }
      if (firstError) { throw firstError; }
    });
  }

  private async remove(taskIds: string[], retain: boolean = false): Promise<void> {
    const affected = this.records.filter((record: ReminderRecord) => taskIds.includes(record.id));
    const active = affected.filter((record: ReminderRecord) => !record.suspended);
    if (!affected.length || (retain && !active.length)) { return; }
    if (active.length) {
      const calendar = await this.openCalendar(false);
      if (calendar) {
        try {
          for (const record of active) {
            for (const event of await this.events(calendar, record.id)) {
              await calendar.deleteEvent(event.id as number);
            }
          }
        } catch (_) {
          throw new Error('系统日历未能取消提醒，请稍后重试。');
        }
      }
    }
    if (retain) {
      this.save(this.records.map((record: ReminderRecord) => taskIds.includes(record.id) ?
        { id: record.id, time: record.time, title: record.title, date: record.date, snoozeUntil: record.snoozeUntil, suspended: true } : record));
    } else {
      this.save(this.records.filter((item: ReminderRecord) => !taskIds.includes(item.id)));
    }
  }

  clear(taskId: string): Promise<void> {
    return this.run(() => this.remove([taskId]));
  }
  clearAll(): Promise<void> {
    return this.run(() => this.remove(this.taskIds()));
  }
}
