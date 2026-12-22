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
