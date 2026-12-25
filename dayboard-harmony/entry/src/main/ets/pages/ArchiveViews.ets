import { Todo } from '../sync/Cloud';
import { dateKey } from './TaskViews';

export interface ArchiveMonth {
  key: string;
  completed: Todo[];
  archived: Todo[];
}

// Completion date rather than archive time keeps historical groups stable.
export function archiveMonths(active: Todo[], archived: Todo[]): ArchiveMonth[] {
  const groups = new Map<string, ArchiveMonth>();
  for (const task of active.concat(archived)) {
    if (!task.completedAt || !Number.isFinite(Date.parse(task.completedAt))) { continue; }
    const key = dateKey(new Date(task.completedAt)).slice(0, 7);
    let group = groups.get(key);
    if (!group) { group = { key: key, completed: [], archived: [] }; groups.set(key, group); }
    if (task.archivedAt) { group.archived.push(task); }
    else { group.completed.push(task); }
  }
  const result = Array.from(groups.values()).sort((a: ArchiveMonth, b: ArchiveMonth) => b.key.localeCompare(a.key));
  for (const group of result) {
    group.archived.sort((a: Todo, b: Todo) => Date.parse(b.completedAt ?? '') - Date.parse(a.completedAt ?? ''));
  }
  return result;
}
