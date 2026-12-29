import { BrowseDay, CalendarCoverage, SharedCalendarEvent, browseCalendarDays, eventsForDay } from '../sync/CalendarEvents';
import { CalendarDay, TaskDay, calendarWeeks, sameVisibleTasks } from './TaskViews';
import { nextTimedEvent } from './UpcomingEvent';

export type CalendarLocalPhase = 'unread' | 'reading' | 'ready' | 'partial' | 'failed';

export function calendarLocalCaption(phase: CalendarLocalPhase, hasEvent: boolean, incompleteRepeats: boolean): string {
  switch (phase) {
    case 'reading': return '正在读取系统日历…';
    case 'partial': return incompleteRepeats ? '重复日程未读全' : '部分日程未读全';
    case 'failed': return '系统日历读取失败';
    case 'ready': return hasEvent ? '' : '所选范围内没有下一条定时日程';
    default: return '尚未读取系统日历';
  }
}

export class CalendarReadView {
  private source: SharedCalendarEvent[] | null = null;
  private dayRows: Map<string, SharedCalendarEvent[]> = new Map<string, SharedCalendarEvent[]>();
  private now: number = -1;
  private upcoming: SharedCalendarEvent | null = null;
  private month: string = '';
  private weeks: CalendarDay[][] = [];
  private browseTasks: TaskDay[] | null = null;
  private browseSource: SharedCalendarEvent[] | null = null;
  private browseKey: string = '';
  private grouped: BrowseDay[] = [];

  invalidateEvents(): void {
    this.source = null;
    this.browseSource = null;
  }

  private ensureSource(events: SharedCalendarEvent[]): void {
    if (events === this.source) { return; }
    this.source = events;
    this.dayRows.clear();
    this.now = -1;
    this.upcoming = null;
  }

  day(events: SharedCalendarEvent[], key: string): SharedCalendarEvent[] {
    this.ensureSource(events);
    let rows = this.dayRows.get(key);
    if (rows === undefined) {
      rows = eventsForDay(events, key);
      if (this.dayRows.size >= 100) {
        for (const old of this.dayRows.keys()) { this.dayRows.delete(old); break; }
      }
      this.dayRows.set(key, rows);
    }
    return rows;
  }

  // The main task list shows only today's system calendar events as a separate read-only section.
  listToday(events: SharedCalendarEvent[], today: string, display: boolean,
    page: string, filter: string, selectedList: string, query: string): SharedCalendarEvent[] {
    if (!display || page !== '清单' || selectedList || query.trim() ||
      (filter !== '全部' && filter !== '今天')) { return []; }
    return this.day(events, today);
  }

  next(events: SharedCalendarEvent[], now: number): SharedCalendarEvent | null {
    this.ensureSource(events);
    if (this.now !== now) {
      this.now = now;
      this.upcoming = nextTimedEvent(events, now);
    }
    return this.upcoming;
  }

  monthWeeks(date: string): CalendarDay[][] {
    const key = date.slice(0, 7);
    if (key !== this.month) {
      this.month = key;
      this.weeks = calendarWeeks(date);
    }
    return this.weeks;
  }

  browse(tasks: TaskDay[], events: SharedCalendarEvent[], today: string, query: string,
    range: CalendarCoverage | undefined): BrowseDay[] {
    const key = JSON.stringify([today, query, range?.first, range?.last]);
    if (tasks !== this.browseTasks || events !== this.browseSource || this.browseKey !== key) {
      this.browseTasks = tasks;
      this.browseSource = events;
      this.browseKey = key;
      const previous = new Map<string, BrowseDay>();
      this.grouped.forEach((day: BrowseDay) => { previous.set(day.key, day); });
      this.grouped = browseCalendarDays(tasks, events, today, query, range).map((day: BrowseDay) => {
        const old = previous.get(day.key);
        return old && old.completed === day.completed && sameVisibleTasks(old.tasks, day.tasks) &&
          JSON.stringify(old.events) === JSON.stringify(day.events) ? old : day;
      });
    }
    return this.grouped;
  }
}
