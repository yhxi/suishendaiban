import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { calendarManager } from '@kit.CalendarKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { calendarWindow, CalendarCoverage, CalendarWindow, EventCandidate, SharedCalendarEvent, toSharedEvent } from './CalendarEvents';

const READ: Permissions = 'ohos.permission.READ_CALENDAR';
const READ_WHOLE: Permissions = 'ohos.permission.READ_WHOLE_CALENDAR';
export const WHOLE_CALENDAR_REQUIRED = '请先授权读取华为日历中的系统日程。';
const REMINDERS_PREFIX = 'xyz.yhxi.suishendaiban.reminders.';
const LIMIT = 2000;
const LAST_EVENT_TIME = 4102444800000;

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
  pastDays?: number;
  futureDays?: number;
}

export class SystemCalendar {
  private context: common.UIAbilityContext;
  private file: string;
  private config: ShareConfig = { enabled: false };
  private attemptedAt: number = 0;
  private partial = false;
  private incompleteRepeats = false;
  private repeatIssue = '';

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
  get needsExtendedAuthorization(): boolean { return deviceInfo.sdkApiVersion >= 21; }
  get partialRead(): boolean { return this.partial || this.incompleteRepeats; }
  get recurringReadIncomplete(): boolean { return this.incompleteRepeats; }
  get readIssue(): string {
    if (this.partial && this.repeatIssue) { return '部分日程的编号或时间无效；' + this.repeatIssue; }
    return this.partial ? '部分日程的编号或时间无效' : this.repeatIssue;
  }
  get pastDays(): number { return this.config.pastDays ?? 7; }
  get futureDays(): number { return this.config.futureDays ?? 60; }

  coverage(now: Date): CalendarCoverage { return calendarWindow(now, this.pastDays, this.futureDays); }

  setRange(pastDays: number, futureDays: number): void {
    if (!Number.isInteger(pastDays) || !Number.isInteger(futureDays) ||
      pastDays < 0 || pastDays > 365 || futureDays < 0 || futureDays > 365) {
      throw new Error('过去和未来天数均须为 0 到 365 的整数。');
    }
    this.save({ enabled: this.config.enabled, source: this.config.source, salt: this.config.salt,
      display: this.display, shared: this.shared, pendingClear: this.pendingClear,
      pastDays: pastDays, futureDays: futureDays });
    this.attemptedAt = 0;
  }

  dueForRefresh(): boolean { return this.enabled && Date.now() - this.attemptedAt >= 15 * 60000; }

  private save(value: ShareConfig): void {
    const temp = this.file + '.tmp';
    const handle = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(handle.fd, JSON.stringify(value)); fs.fsyncSync(handle.fd); } finally { fs.closeSync(handle); }
    fs.renameSync(temp, this.file);
    this.config = value;
  }

  async isAuthorized(): Promise<boolean> {
    const permission = this.needsExtendedAuthorization ? READ_WHOLE : READ;
    const status = await abilityAccessCtrl.createAtManager()
      .checkAccessToken(this.context.applicationInfo.accessTokenId, permission);
    return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  }

  async authorize(): Promise<void> {
    if (await this.isAuthorized()) { return; }
    const permission = this.needsExtendedAuthorization ? READ_WHOLE : READ;
    const grant = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, [permission]);
    if (grant.authResults[0] !== 0) {
      throw new Error(this.needsExtendedAuthorization ? WHOLE_CALENDAR_REQUIRED : '未获系统日历读取权限。');
    }
  }

  async sources(): Promise<CalendarSource[]> {
    await this.authorize();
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
    this.save({ enabled: true, display: true, shared: this.shared, source: source,
      pastDays: this.pastDays, futureDays: this.futureDays,
      salt: sameSource && this.config.salt ? this.config.salt : util.generateRandomUUID() });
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
      display: display, shared: shared, pendingClear: pendingClear, pastDays: this.pastDays, futureDays: this.futureDays });
  }

  private async available(): Promise<calendarManager.Calendar[]> {
    const manager = calendarManager.getCalendarManager(this.context);
    const found = await manager.getAllCalendars();
    return found.filter((calendar: calendarManager.Calendar) => !calendar.getAccount().name.startsWith(REMINDERS_PREFIX));
  }

  private validEventId(event: calendarManager.Event): boolean {
    return Number.isSafeInteger(event.id) && (event.id ?? -1) >= 0;
  }

  private canAffectWindow(event: calendarManager.Event, start: number, end: number): boolean {
    const begins = event.instanceStartTime ?? event.startTime;
    const ends = event.instanceEndTime ?? event.endTime;
    // Only ignore bad records when the reported edge proves the record is safely outside.
    if (Number.isSafeInteger(begins) && begins >= end) { return false; }
    if (Number.isSafeInteger(ends) && ends > 0 && ends < start &&
      (!Number.isSafeInteger(begins) || begins <= ends)) { return false; }
    return true;
  }

  private async records(calendar: calendarManager.Calendar, window: CalendarWindow): Promise<calendarManager.Event[]> {
    const start = window.start - 86400000;
    const end = window.end + 86400000;
    const keys: (keyof calendarManager.Event)[] = ['id', 'title', 'startTime', 'endTime', 'isAllDay'];
    const normal = await calendar.getEvents(calendarManager.EventFilter.filterByTime(start, end), keys);
    if (!Array.isArray(normal)) { throw new Error('系统日历未返回有效数据。'); }
    // API 12–22 has no supported instance-query path for this permission; the settings already describe this limit.
    if (!this.canExpand) { return normal; }

    try {
      // Only recurrence metadata is read outside the requested window. Never query instances without selected source IDs.
      const originKeys: (keyof calendarManager.Event)[] = ['id', 'startTime', 'recurrenceRule'];
      // Some CalendarKit versions reject an explicit undefined filter with error 401.
      const originRange = calendarManager.EventFilter.filterByTime(0, LAST_EVENT_TIME);
      const origins = await calendar.getEvents(originRange, originKeys);
      if (!Array.isArray(origins)) { throw new Error('系统日历未返回重复规则。'); }
      const knownOrigins = new Set(origins.filter((item: calendarManager.Event) => this.validEventId(item))
        .map((item: calendarManager.Event) => item.id as number));
      const missingIds = Array.from(new Set(normal.filter((item: calendarManager.Event) =>
        this.validEventId(item) && this.canAffectWindow(item, start, end) && !knownOrigins.has(item.id as number))
        .map((item: calendarManager.Event) => item.id as number)));
      const missing = new Set(missingIds);
      // The time-filtered and unfiltered provider queries can disagree. Verify missing metadata against the same calendar by ID.
      for (let offset = 0; offset < missingIds.length; offset += 50) {
        const ids = missingIds.slice(offset, offset + 50);
        try {
          const recovered = await calendar.getEvents(calendarManager.EventFilter.filterById(ids), originKeys);
          if (!Array.isArray(recovered)) { break; }
          for (const row of recovered) {
            if (this.validEventId(row) && missing.delete(row.id as number)) { origins.push(row); }
          }
        } catch (_) {
          // Keep metadata already read. IDs still missing make the snapshot partial below.
          break;
        }
      }
      const repeating = new Set<number>();
      for (const origin of origins) {
        const rule = origin.recurrenceRule;
        if (!rule) { continue; }
        if ((Number.isSafeInteger(origin.startTime) && origin.startTime >= end) ||
          (rule.expire !== undefined && Number.isSafeInteger(rule.expire) && rule.expire > 0 && rule.expire < start)) {
          continue;
        }
        if (!this.validEventId(origin)) {
          this.repeatIssue = '部分重复日程缺少有效编号';
          this.incompleteRepeats = true;
          continue;
        }
        repeating.add(origin.id as number);
      }
      if (missing.size > 0) {
        this.repeatIssue = '系统日历未返回部分日程的重复规则';
        this.incompleteRepeats = true;
      }
      if (repeating.size === 0) { return normal; }
      const instanceKeys = keys.concat('instanceStartTime', 'instanceEndTime');
      const found = await calendar.queryEventInstances(start, end, Array.from(repeating), instanceKeys);
      if (!Array.isArray(found)) { throw new Error('系统日历未返回有效的重复日程。'); }
      const valid: calendarManager.Event[] = [];
      for (const item of found) {
        if (!this.canAffectWindow(item, start, end)) { continue; }
        if (!this.validEventId(item) || !repeating.has(item.id as number)) {
          this.repeatIssue = '系统日历返回了无法核对编号的重复实例';
          this.incompleteRepeats = true;
          continue;
        }
        const from = item.instanceStartTime ?? -1;
        const to = item.instanceEndTime ?? -1;
        if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to) || from < 0 || to < from || to > LAST_EVENT_TIME) {
          this.repeatIssue = '系统日历返回了时间无效的重复实例';
          this.incompleteRepeats = true;
          continue;
        }
        valid.push(item);
      }
      // If any instance was incomplete, retain valid masters as fallback alongside known instances (dedup below).
      return normal.filter((item: calendarManager.Event) => this.incompleteRepeats ||
        !repeating.has(item.id as number)).concat(valid);
    } catch (error) {
      // Ordinary events still work; do not replace the shared snapshot if recurrence coverage is unknown.
      const code = (error as BusinessError).code;
      this.repeatIssue = '系统日历查询重复日程失败' + (Number.isInteger(code) ? '（错误 ' + code.toString() + '）' : '');
      this.incompleteRepeats = true;
      return normal;
    }
  }

  async read(window: CalendarCoverage = this.coverage(new Date())): Promise<SharedCalendarEvent[]> {
    this.partial = false;
    this.incompleteRepeats = false;
    this.repeatIssue = '';
    try {
      return await this.readSelected(window);
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === 201) { throw new Error('系统日历读取权限未授权。请在系统设置中允许随身待办读取日历。'); }
      if (Number.isInteger(code)) {
        throw new Error('系统日历读取失败（' + code.toString() + '）。请尝试重新选择日历或刷新。');
      }
      throw new Error((error as Error).message);
    }
  }

  private async readSelected(window: CalendarCoverage): Promise<SharedCalendarEvent[]> {
    const source = this.config.source;
    const salt = this.config.salt;
    if (!this.enabled || !source || !salt) { throw new Error('请先选择系统日历。'); }
    this.attemptedAt = Date.now();
    if (!await this.isAuthorized()) {
      throw new Error(this.needsExtendedAuthorization ? WHOLE_CALENDAR_REQUIRED : '未获系统日历读取权限。');
    }
    const sources = await this.available();
    const calendar = sources.find((value: calendarManager.Calendar) => {
      const account = value.getAccount();
      return account.name === source.name && account.type === source.type;
    });
    if (!calendar) { throw new Error('找不到选中的日历；未改动上次云端记录。'); }
    const found = await this.records(calendar, window);
    if (!Array.isArray(found)) { throw new Error('系统日历未返回有效数据。'); }
    const events = new Map<string, SharedCalendarEvent>();
    for (const raw of found) {
      if (!this.canAffectWindow(raw, window.start - 86400000, window.end + 86400000)) { continue; }
      const from = raw.instanceStartTime ?? raw.startTime;
      const to = raw.instanceEndTime ?? raw.endTime;
      if (!this.validEventId(raw) || !Number.isSafeInteger(from) || !Number.isSafeInteger(to) ||
        from < 0 || to < from || to > LAST_EVENT_TIME) {
        this.partial = true;
        continue;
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
