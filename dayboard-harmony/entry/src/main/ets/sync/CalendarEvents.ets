import { dateKey, fromDateKey } from '../pages/TaskViews';

export interface SharedCalendarEvent {
  id: string;
  title: string;
  startMs: number;
  endMs: number;
  allDay: boolean;
  allDayStart?: string;
  allDayEnd?: string;
}

export interface CalendarSnapshot {
  events: SharedCalendarEvent[];
  updatedAt: string | null;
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

export function calendarWindow(now: Date): CalendarWindow {
  const y = now.getFullYear();
  const m = now.getMonth();
  const d = now.getDate();
  return { start: new Date(y, m, d - 7).getTime(), end: new Date(y, m, d + 61).getTime() };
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

function hourMinute(date: Date): string {
  return date.getHours().toString().padStart(2, '0') + ':' + date.getMinutes().toString().padStart(2, '0');
}
