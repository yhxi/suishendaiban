import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { calendarManager } from '@kit.CalendarKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { calendarWindow, EventCandidate, SharedCalendarEvent, toSharedEvent } from './CalendarEvents';

const READ: Permissions = 'ohos.permission.READ_CALENDAR';
const REMINDERS_PREFIX = 'xyz.yhxi.suishendaiban.reminders.';
const LIMIT = 2000;

export interface CalendarSource {
  name: string;
  type: calendarManager.CalendarType;
  label: string;
}

interface ShareConfig {
  enabled: boolean;
  display?: boolean;
  shared?: boolean;
  source?: CalendarSource;
  salt?: string;
  pendingClear?: boolean;
}

export class SystemCalendar {
  private context: common.UIAbilityContext;
  private file: string;
  private config: ShareConfig = { enabled: false };
  private attemptedAt: number = 0;

  constructor(context: common.UIAbilityContext, accountId: string) {
    this.context = context;
    this.file = context.filesDir + '/calendar-share-' + encodeURIComponent(accountId) + '.json';
    try {
      if (fs.accessSync(this.file)) {
        const saved = JSON.parse(fs.readTextSync(this.file)) as ShareConfig;
        if (saved.enabled === true && saved.source && saved.salt &&
          !saved.source.name.startsWith(REMINDERS_PREFIX)) { this.config = saved; }
        else if (saved.pendingClear === true) { this.config = { enabled: false, pendingClear: true }; }
      }
    } catch (_) {
      // Fail closed: invalid local state never starts reading or sharing.
    }
  }

  get display(): boolean { return this.config.display ?? this.config.enabled; }
  get shared(): boolean { return this.config.shared ?? this.config.enabled; }
  get enabled(): boolean { return this.display || this.shared; }
  get pendingClear(): boolean { return this.config.pendingClear === true; }
  get label(): string { return this.config.source?.label ?? ''; }
  get canExpand(): boolean { return deviceInfo.sdkApiVersion >= 23; }

  dueForRefresh(): boolean { return this.enabled && Date.now() - this.attemptedAt >= 15 * 60000; }

  private save(value: ShareConfig): void {
    const temp = this.file + '.tmp';
    const handle = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(handle.fd, JSON.stringify(value)); fs.fsyncSync(handle.fd); } finally { fs.closeSync(handle); }
    fs.renameSync(temp, this.file);
    this.config = value;
  }

  async sources(): Promise<CalendarSource[]> {
    const grant = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, [READ]);
    if (grant.authResults[0] !== 0) { throw new Error('未获系统日历读取权限。'); }
    const records = await this.available();
    return records.map((calendar: calendarManager.Calendar, i: number): CalendarSource => {
      const account = calendar.getAccount();
      return { name: account.name, type: account.type, label: account.displayName || '系统日历 ' + (i + 1).toString() };
    });
  }

  enable(source: CalendarSource): void {
    if (source.name.startsWith(REMINDERS_PREFIX)) { throw new Error('不能分享本应用的提醒日历。'); }
    const previous = this.config.source;
    const sameSource = previous?.name === source.name && previous?.type === source.type;
    this.save({ enabled: true, display: true, shared: this.shared, source: source, salt: sameSource && this.config.salt ?
      this.config.salt : util.generateRandomUUID() });
    this.attemptedAt = 0;
  }

  setDisplay(display: boolean): void {
    if (!this.config.source) { throw new Error('请先选择系统日历。'); }
    this.saveOptions(display, this.shared, this.pendingClear);
    this.attemptedAt = 0;
  }

  startSharing(): void {
    if (!this.config.source || this.pendingClear) { throw new Error('请先选择系统日历。'); }
    this.saveOptions(this.display, true, false);
    this.attemptedAt = 0;
  }

  disable(): void {
    this.saveOptions(this.display, false, true);
  }

  cleared(): void { this.saveOptions(this.display, this.shared, false); }

  private saveOptions(display: boolean, shared: boolean, pendingClear: boolean): void {
    this.save({ enabled: this.config.enabled, source: this.config.source, salt: this.config.salt,
      display: display, shared: shared, pendingClear: pendingClear });
  }

  private async available(): Promise<calendarManager.Calendar[]> {
    const manager = calendarManager.getCalendarManager(this.context);
    const found = await manager.getAllCalendars();
    return found.filter((calendar: calendarManager.Calendar) => !calendar.getAccount().name.startsWith(REMINDERS_PREFIX));
  }

  async read(): Promise<SharedCalendarEvent[]> {
    const source = this.config.source;
    const salt = this.config.salt;
    if (!this.enabled || !source || !salt) { throw new Error('请先选择系统日历。'); }
    this.attemptedAt = Date.now();
    const sources = await this.available();
    const calendar = sources.find((value: calendarManager.Calendar) => {
      const account = value.getAccount();
      return account.name === source.name && account.type === source.type;
    });
    if (!calendar) { throw new Error('找不到选中的日历；未改动上次云端记录。'); }
    const window = calendarWindow(new Date());
    const keys: (keyof calendarManager.Event)[] = ['id', 'title', 'startTime', 'endTime', 'isAllDay'];
    let found: calendarManager.Event[];
    if (this.canExpand) {
      // Scope expansion to event IDs taken from the selected calendar, never an unscoped instance query.
      const origins = await calendar.getEvents(undefined, ['id']);
      if (!Array.isArray(origins) || origins.some((event: calendarManager.Event) => !Number.isSafeInteger(event.id))) {
        throw new Error('系统日历未返回有效编号。');
      }
      const ids = origins.map((event: calendarManager.Event) => event.id as number);
      keys.push('instanceStartTime', 'instanceEndTime');
      found = ids.length ? await calendar.queryEventInstances(window.start - 86400000, window.end + 86400000,
        ids, keys) : [];
    } else {
      found = await calendar.getEvents(calendarManager.EventFilter.filterByTime(window.start - 86400000,
        window.end + 86400000), keys);
    }
    if (!Array.isArray(found)) { throw new Error('系统日历未返回有效数据。'); }
    const events = new Map<string, SharedCalendarEvent>();
    for (const raw of found) {
      if (!Number.isSafeInteger(raw.id) || !Number.isSafeInteger(raw.instanceStartTime ?? raw.startTime) ||
        !Number.isSafeInteger(raw.instanceEndTime ?? raw.endTime)) {
        throw new Error('系统日历日程格式异常。');
      }
      const candidate: EventCandidate = { id: raw.id, title: raw.title ?? '', startTime: raw.startTime,
        endTime: raw.endTime, isAllDay: raw.isAllDay,
        instanceStartTime: raw.instanceStartTime, instanceEndTime: raw.instanceEndTime };
      const entry = toSharedEvent(candidate, window, (id: number, start: number) => {
        const digest = cryptoFramework.createMd('SHA256');
        digest.updateSync({ data: new util.TextEncoder().encodeInto(salt + ':' + id.toString() + ':' + start.toString()) });
        return Array.from(digest.digestSync().data).map((byte: number) => byte.toString(16).padStart(2, '0')).join('');
      });
      if (entry) { events.set(entry.id, entry); }
      if (events.size > LIMIT) { throw new Error('可共享日程超过 ' + LIMIT.toString() + ' 条；未覆盖上次记录。'); }
    }
    return Array.from(events.values()).sort((a: SharedCalendarEvent, b: SharedCalendarEvent) =>
      a.startMs - b.startMs || a.id.localeCompare(b.id));
  }
}
