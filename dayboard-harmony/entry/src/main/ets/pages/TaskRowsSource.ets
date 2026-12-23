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

  // Accept a move only when all other rows are unchanged. ArkUI keys include
  // display fields, so replacing an edited row requires delete/add instead
  // of moving a node with the old key.
  private moveOne(previous: Todo[], next: Todo[], from: number, to: number): boolean {
    if (from < 0 || to < 0 || from === to || previous[from].id !== next[to].id) { return false; }
    const before = previous.slice(0, from).concat(previous.slice(from + 1));
    const after = next.slice(0, to).concat(next.slice(to + 1));
    if (!sameVisibleTasks(before, after)) { return false; }
    if (sameVisibleTasks([previous[from]], [next[to]]) && previous[from].updatedAt === next[to].updatedAt) {
      this.rows = next;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataMove(from, to); });
    } else {
      // Each native callback observes the already-updated data source.
      this.rows = before;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataDelete(from); });
      this.rows = next;
      this.listeners.forEach((listener: DataChangeListener) => { listener.onDataAdd(to); });
    }
    return true;
  }

  replace(next: Todo[], force: boolean = false): void {
    const previous = this.rows;
    if (!force && sameVisibleTasks(previous, next)) { return; }
    const sameOrder = previous.length === next.length &&
      previous.every((task: Todo, index: number) => task.id === next[index].id);
    // For one added or removed row, retain the remaining materialized rows.
    if (!force && Math.abs(previous.length - next.length) === 1) {
      const longer = next.length > previous.length ? next : previous;
      const shorter = next.length > previous.length ? previous : next;
      const at = shorter.findIndex((row: Todo, index: number) => row.id !== longer[index].id);
      const index = at < 0 ? shorter.length : at;
      if (sameVisibleTasks(shorter, longer.slice(0, index).concat(longer.slice(index + 1)))) {
        this.rows = next;
        this.listeners.forEach((listener: DataChangeListener) => {
          if (next.length > previous.length) { listener.onDataAdd(index); }
          else { listener.onDataDelete(index); }
        });
        return;
      }
    }
    // The first mismatch identifies at most two candidates for a single move.
    if (!force && !sameOrder && previous.length === next.length && previous.length > 0) {
      const at = previous.findIndex((task: Todo, index: number) => task.id !== next[index].id);
      const from = previous.findIndex((task: Todo) => task.id === next[at].id);
      const to = next.findIndex((task: Todo) => task.id === previous[at].id);
      if (this.moveOne(previous, next, from, at) || this.moveOne(previous, next, at, to)) { return; }
    }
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
