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
  replace(next: AgendaRow[], force: boolean = false): void {
    const previous = this.rows;
    const sameOrder = previous.length === next.length &&
      previous.every((row: AgendaRow, index: number) => row.id === next[index].id);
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
