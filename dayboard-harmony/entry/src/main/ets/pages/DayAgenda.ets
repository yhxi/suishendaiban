import { Todo } from '../sync/Cloud';
import { SharedCalendarEvent } from '../sync/CalendarEvents';
import { dateKey, fromDateKey } from './TaskViews';

export interface AgendaRow {
  id: string;
  date: string;
  key: string;
  stamp: number;
  timeLabel: string;
  task?: Todo;
  event?: SharedCalendarEvent;
}

export function dayAgenda(tasks: Todo[], events: SharedCalendarEvent[], date: string,
  reminders: Record<string, number>): AgendaRow[] {
  const rows: AgendaRow[] = [];
  const start = fromDateKey(date).getTime();
  for (const event of events) {
    rows.push({ id: 'event:' + date + ':' + event.id, date: date, key: JSON.stringify([event, date]),
      stamp: event.allDay ? -2 : Math.max(start, event.startMs), timeLabel: '', event: event });
  }
  for (const task of tasks) {
    const reminder = reminders[task.id] ?? 0;
    const timed = reminder > 0 && dateKey(new Date(reminder)) === date;
    const dateTime = new Date(reminder);
    const timeLabel = timed ? dateTime.getHours().toString().padStart(2, '0') + ':' +
      dateTime.getMinutes().toString().padStart(2, '0') : '';
    rows.push({ id: 'task:' + date + ':' + task.id, date: date, key: JSON.stringify([task, timeLabel]),
      stamp: timed ? reminder : -1, timeLabel: timeLabel, task: task });
  }
  return rows.sort((a: AgendaRow, b: AgendaRow) => a.stamp - b.stamp);
}

export class AgendaRowsSource implements IDataSource {
  private rows: AgendaRow[] = [];
  private listeners: DataChangeListener[] = [];
  totalCount(): number { return this.rows.length; }
  getData(index: number): AgendaRow { return this.rows[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  private sameRows(left: AgendaRow[], right: AgendaRow[]): boolean {
    return left.length === right.length && left.every((row: AgendaRow, index: number) =>
      row.id === right[index].id && row.key === right[index].key);
  }

  private moveOne(previous: AgendaRow[], next: AgendaRow[], from: number, to: number): boolean {
    if (from < 0 || to < 0) { return false; }
    const oldRow = previous[from];
    const newRow = next[to];
    const sameId = oldRow.id === newRow.id;
    // Week agenda uses date in its identity; a task rescheduled to another
    // day retains the underlying task ID, but its agenda key changes.
    if (!sameId && (!oldRow.task || !newRow.task || oldRow.task.id !== newRow.task.id)) { return false; }
    if (sameId && from === to) { return false; }
    const before = previous.slice(0, from).concat(previous.slice(from + 1));
    const after = next.slice(0, to).concat(next.slice(to + 1));
    if (!this.sameRows(before, after)) { return false; }
    if (sameId && oldRow.key === newRow.key) {
      this.rows = next;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataMove(from, to); });
    } else {
      this.rows = before;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataDelete(from); });
      this.rows = next;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataAdd(to); });
    }
    return true;
  }

  replace(next: AgendaRow[], force: boolean = false): void {
    const previous = this.rows;
    if (!force && this.sameRows(previous, next)) { return; }
    const sameOrder = previous.length === next.length &&
      previous.every((row: AgendaRow, index: number) => row.id === next[index].id);
    if (!force && Math.abs(previous.length - next.length) === 1) {
      const longer = next.length > previous.length ? next : previous;
      const shorter = next.length > previous.length ? previous : next;
      const at = shorter.findIndex((row: AgendaRow, index: number) => row.id !== longer[index].id);
      const index = at < 0 ? shorter.length : at;
      if (this.sameRows(shorter, longer.slice(0, index).concat(longer.slice(index + 1)))) {
        this.rows = next;
        this.listeners.forEach((listener: DataChangeListener) => {
          if (next.length > previous.length) { listener.onDataAdd(index); }
          else { listener.onDataDelete(index); }
        });
        return;
      }
    }
    if (!force && !sameOrder && previous.length === next.length && previous.length > 0) {
      const at = previous.findIndex((row: AgendaRow, index: number) => row.id !== next[index].id);
      const from = previous.findIndex((row: AgendaRow) => row.id === next[at].id);
      const to = next.findIndex((row: AgendaRow) => row.id === previous[at].id);
      if (this.moveOne(previous, next, from, at) || this.moveOne(previous, next, at, to)) { return; }
      const oldIds = new Set<string>(previous.map((row: AgendaRow) => row.id));
      const newIds = new Set<string>(next.map((row: AgendaRow) => row.id));
      const removed = previous.findIndex((row: AgendaRow) => !newIds.has(row.id));
      const added = next.findIndex((row: AgendaRow) => !oldIds.has(row.id));
      if (this.moveOne(previous, next, removed, added)) { return; }
    }
    this.rows = next;
    if (force || !sameOrder) {
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataReloaded(); });
      return;
    }
    next.forEach((row: AgendaRow, index: number) => {
      if (row.key !== previous[index].key) {
        this.listeners.forEach((listener: DataChangeListener) => { listener.onDataChange(index); });
      }
    });
  }
}
