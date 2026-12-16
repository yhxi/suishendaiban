import { SharedCalendarEvent } from '../sync/CalendarEvents';
import { dateKey, dayTitle } from './TaskViews';

export function nextTimedEvent(events: SharedCalendarEvent[], now: number): SharedCalendarEvent | null {
  let next: SharedCalendarEvent | null = null;
  for (const event of events) {
    if (event.allDay || !Number.isSafeInteger(event.startMs) || event.startMs <= now) { continue; }
    if (!next || event.startMs < next.startMs ||
      (event.startMs === next.startMs && event.id < next.id)) { next = event; }
  }
  return next;
}

export function eventCountdown(start: number, now: number): string {
  const remaining = Math.ceil((start - now) / 60000);
  if (remaining <= 0) { return '现在开始'; }
  if (start - now < 60000) { return '不到 1 分钟后'; }
  const days = Math.floor(remaining / 1440);
  const hours = Math.floor(remaining % 1440 / 60);
  const minutes = remaining % 60;
  if (days > 0) { return days.toString() + ' 天' + (hours > 0 ? ' ' + hours.toString() + ' 小时' : '') + '后'; }
  if (hours > 0) { return hours.toString() + ' 小时' + (minutes > 0 ? ' ' + minutes.toString() + ' 分钟' : '') + '后'; }
  return minutes.toString() + ' 分钟后';
}

export function upcomingTime(start: number, now: number): string {
  const when = new Date(start);
  const hour = when.getHours().toString().padStart(2, '0');
  const minute = when.getMinutes().toString().padStart(2, '0');
  const day = dateKey(when);
  return (day === dateKey(new Date(now)) ? '今天' : dayTitle(day)) + ' ' + hour + ':' + minute;
}
