import { Todo } from '../sync/Cloud';
import { sameVisibleTasks } from './TaskViews';

// LazyForEach receives explicit notifications instead of relying on re-evaluation
// of a method returning a cached array during a virtual Repeat update.
export class TaskRowsSource implements IDataSource {
  private rows: Todo[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.rows.length; }
  getData(index: number): Todo { return this.rows[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }

  replace(next: Todo[], force: boolean = false): void {
    const previous = this.rows;
    if (!force && sameVisibleTasks(previous, next)) { return; }
    const sameOrder = previous.length === next.length &&
      previous.every((task: Todo, index: number) => task.id === next[index].id);
    this.rows = next;
    // For a single added/removed row with no other changes, let LazyForEach
    // retain the rest of its materialized items and scroll position.
    if (!force && Math.abs(previous.length - next.length) === 1) {
      const longer = next.length > previous.length ? next : previous;
      const shorter = next.length > previous.length ? previous : next;
      const at = shorter.findIndex((row: Todo, index: number) => row.id !== longer[index].id);
      const index = at < 0 ? shorter.length : at;
      if (sameVisibleTasks(shorter, longer.slice(0, index).concat(longer.slice(index + 1)))) {
        this.listeners.forEach((listener: DataChangeListener) => {
          if (next.length > previous.length) { listener.onDataAdd(index); }
          else { listener.onDataDelete(index); }
        });
        return;
      }
    }
    if (force || !sameOrder) {
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataReloaded(); });
      return;
    }
    next.forEach((task: Todo, index: number) => {
      if (!sameVisibleTasks([previous[index]], [task])) {
        this.listeners.forEach((listener: DataChangeListener) => { listener.onDataChange(index); });
      }
    });
  }
}
