import { Todo } from './Cloud';

export function validBulkDate(date: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) { return false; }
  const ms = Date.parse(date + 'T00:00:00.000Z');
  return Number.isFinite(ms) && new Date(ms).toISOString().slice(0, 10) === date;
}

export function bulkCandidates(tasks: Todo[], ids: string[], date: string | null): Todo[] {
  const selected = new Set<string>(ids);
  return tasks.filter((task: Todo) => selected.has(task.id) && !task.completedAt && task.dueDate !== date);
}

export function bulkSearch(tasks: Todo[], query: string): Todo[] {
  const keyword = query.trim().toLowerCase();
  return tasks.filter((row: Todo) => !row.completedAt && (!keyword ||
    row.title.toLowerCase().includes(keyword) || (row.notes ?? '').toLowerCase().includes(keyword)));
}
