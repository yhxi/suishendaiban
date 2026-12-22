import { dateKey, fromDateKey, TaskDay } from '../pages/TaskViews';

export interface SharedCalendarEvent {
  id: string;
  title: string;
  startMs: number;
  endMs: number;
  allDay: boolean;
  allDayStart?: string;
  allDayEnd?: string;
}

export interface CalendarDelivery {
  updatedAt: string | null;
  snapshotId?: string | null;
  windowsReceivedAt?: string | null;
}

export interface CalendarSnapshot extends CalendarDelivery {
  events: SharedCalendarEvent[];
}

export interface EventCandidate {
  id?: number;
  title: string;
  startTime: number;
  endTime: number;
  isAllDay?: boolean;
  instanceStartTime?: number;
  instanceEndTime?: number;
}

export interface CalendarWindow {
  start: number;
  end: number;
}

export interface CalendarCoverage extends CalendarWindow {
  first: string;
  last: string;
}

export function calendarWindow(now: Date, pastDays: number = 7, futureDays: number = 60): CalendarCoverage {
  const y = now.getFullYear();
  const m = now.getMonth();
  const d = now.getDate();
  const start = new Date(y, m, d - pastDays);
  const end = new Date(y, m, d + futureDays + 1);
  return { start: start.getTime(), end: end.getTime(), first: dateKey(start), last: dateKey(end) };
}

export function calendarUploadConfirmed(events: SharedCalendarEvent[], snapshot: CalendarSnapshot,
  window?: CalendarCoverage): boolean {
  if (!Array.isArray(snapshot?.events) || typeof snapshot.updatedAt !== 'string' || !snapshot.updatedAt) { return false; }
  const uploaded = new Set(events.map((event: SharedCalendarEvent) => event.id));
  const stored = new Set(snapshot.events.map((event: SharedCalendarEvent) => event.id));
  if (events.some((event: SharedCalendarEvent) => !stored.has(event.id))) { return false; }
  if (!window) { return true; }
  return snapshot.events.every((event: SharedCalendarEvent) => {
    const overlaps = event.allDayStart && event.allDayEnd ?
      event.allDayStart < window.last && event.allDayEnd > window.first :
      event.startMs < window.end && event.endMs > window.start;
    return !overlaps || uploaded.has(event.id);
  });
}

// Calendar providers commonly encode an all-day edge as UTC midnight; do not shift it into the prior local day.
function allDayKey(ms: number): string {
  const date = new Date(ms);
  if (!date.getUTCHours() && !date.getUTCMinutes() && !date.getUTCSeconds() && !date.getUTCMilliseconds()) {
    return date.toISOString().slice(0, 10);
  }
  return dateKey(date);
}

export function toSharedEvent(event: EventCandidate, window: CalendarWindow,
  getId: (origin: number, start: number) => string): SharedCalendarEvent | null {
  const origin = event.id ?? -1;
  const start = event.instanceStartTime ?? event.startTime;
  const rawEnd = event.instanceEndTime ?? event.endTime;
  if (!Number.isSafeInteger(origin) || origin < 0 || !Number.isSafeInteger(start) ||
    !Number.isSafeInteger(rawEnd) || rawEnd < start || start < 0 || rawEnd > 4102444800000) { return null; }
  const allDay = event.isAllDay === true;
  const allDayStart = allDay ? allDayKey(start) : undefined;
  let end = Math.max(start + 1, rawEnd);
  let allDayEnd = allDay ? allDayKey(end) : undefined;
  if (allDayStart && allDayEnd && allDayEnd <= allDayStart) {
    const following = fromDateKey(allDayStart);
    following.setDate(following.getDate() + 1);
    allDayEnd = dateKey(following);
    end = Math.max(end, following.getTime());
  }
  const outside = allDay && allDayStart && allDayEnd ?
    allDayEnd <= dateKey(new Date(window.start)) || allDayStart >= dateKey(new Date(window.end)) :
    start >= window.end || end <= window.start;
  if (outside) { return null; }
  const title = Array.from((event.title ?? '').trim()).slice(0, 160).join('') || '无标题日程';
  return { id: getId(origin, start), title: title, startMs: start, endMs: end,
    allDay: allDay, allDayStart: allDayStart, allDayEnd: allDayEnd };
}

export function eventsForDay(events: SharedCalendarEvent[], day: string): SharedCalendarEvent[] {
  const from = fromDateKey(day);
  const next = new Date(from.getTime());
  next.setDate(next.getDate() + 1);
  return events.filter((event: SharedCalendarEvent) => {
    if (event.allDay && event.allDayStart && event.allDayEnd) {
      return event.allDayStart <= day && day < event.allDayEnd;
    }
    return event.startMs < next.getTime() && event.endMs > from.getTime();
  });
}

export function eventTimeLabel(event: SharedCalendarEvent, day: string): string {
  if (event.allDay) { return '全天'; }
  const start = new Date(event.startMs);
  const end = new Date(event.endMs);
  const a = dateKey(start) < day ? '00:00' : hourMinute(start);
  const b = dateKey(end) > day ? '24:00' : hourMinute(end);
  return a + '–' + b;
}

export interface BrowseDay extends TaskDay {
  events: SharedCalendarEvent[];
}

export function browseCalendarDays(days: TaskDay[], events: SharedCalendarEvent[], today: string,
  query: string, range: CalendarCoverage = calendarWindow(fromDateKey(today))): BrowseDay[] {
  const byDay = new Map<string, BrowseDay>();
  for (const day of days) {
    byDay.set(day.key, { key: day.key, tasks: day.tasks, completed: day.completed, events: [] });
  }
  const keyword = query.trim().toLowerCase();
  for (const event of events) {
    if (keyword && !event.title.toLowerCase().includes(keyword)) { continue; }
    const starts = event.allDayStart ?? dateKey(new Date(event.startMs));
    const ends = event.allDayEnd ?? dateKey(new Date(event.endMs - 1));
    const date = fromDateKey(starts > range.first ? starts : range.first);
    for (; date.getTime() < range.end; date.setDate(date.getDate() + 1)) {
      const key = dateKey(date);
      if (event.allDayEnd ? key >= ends : key > ends) { break; }
      let day = byDay.get(key);
      if (!day) {
        day = { key: key, tasks: [], completed: 0, events: [] };
        byDay.set(key, day);
      }
      day.events.push(event);
    }
  }
  return Array.from(byDay.values()).sort((a: BrowseDay, b: BrowseDay) =>
    a.key === '~' ? 1 : b.key === '~' ? -1 : a.key.localeCompare(b.key));
}

function hourMinute(date: Date): string {
  return date.getHours().toString().padStart(2, '0') + ':' + date.getMinutes().toString().padStart(2, '0');
}
