import { Todo } from '../sync/Cloud';

export interface CalendarDay {
  date: string;
  number: number;
  thisMonth: boolean;
}

export interface TaskDay {
  key: string;
  tasks: Todo[];
  completed: number;
}

export function taskDays(tasks: Todo[], today: string): TaskDay[] {
  const days = new Map<string, TaskDay>();
  days.set(today, { key: today, tasks: [], completed: 0 });
  for (const task of tasks) {
    const key = task.dueDate ?? '~';
    let day = days.get(key);
    if (!day) {
      day = { key: key, tasks: [], completed: 0 };
      days.set(key, day);
    }
    day.tasks.push(task);
    if (task.completedAt) { day.completed++; }
  }
  return Array.from(days.values()).sort((first: TaskDay, second: TaskDay) =>
    first.key === '~' ? 1 : second.key === '~' ? -1 : first.key.localeCompare(second.key));
}

export function taskDayTitle(key: string): string {
  if (key === '~') { return '未设到期日'; }
  return monthTitle(key) + ' ' + fromDateKey(key).getDate().toString() + '日';
}

export function dateKey(date: Date): string {
  const month = (date.getMonth() + 1).toString().padStart(2, '0');
  const day = date.getDate().toString().padStart(2, '0');
  return date.getFullYear().toString() + '-' + month + '-' + day;
}

export function fromDateKey(key: string): Date {
  const parts = key.split('-').map((part: string) => Number(part));
  return new Date(parts[0], parts[1] - 1, parts[2]);
}

export function dayTitle(key: string): string {
  const day = fromDateKey(key);
  return (day.getMonth() + 1).toString() + '月' + day.getDate().toString() + '日';
}

export function monthTitle(key: string): string {
  const month = fromDateKey(key);
  return month.getFullYear().toString() + '年 ' + (month.getMonth() + 1).toString() + '月';
}

export function moveMonth(key: string, direction: number): string {
  const month = fromDateKey(key);
  return dateKey(new Date(month.getFullYear(), month.getMonth() + direction, 1));
}

export function calendarWeeks(key: string): CalendarDay[][] {
  const month = fromDateKey(key);
  const first = new Date(month.getFullYear(), month.getMonth(), 1);
  const lead = (first.getDay() + 6) % 7;
  const days = new Date(month.getFullYear(), month.getMonth() + 1, 0).getDate();
  const weeks: CalendarDay[][] = [];
  for (let offset = 0; offset < lead + days; offset += 7) {
    const week: CalendarDay[] = [];
    for (let col = 0; col < 7; col++) {
      const date = new Date(month.getFullYear(), month.getMonth(), 1 - lead + offset + col);
      week.push({ date: dateKey(date), number: date.getDate(), thisMonth: date.getMonth() === month.getMonth() });
    }
    weeks.push(week);
  }
  return weeks;
}

export function isOverdue(task: Todo, today: string): boolean {
  return !task.completedAt && !!task.dueDate && task.dueDate < today;
}

export function dueLabel(task: Todo, today: string): string {
  if (!task.dueDate) {
    return '';
  }
  if (task.dueDate === today) {
    return '今天到期';
  }
  return (isOverdue(task, today) ? '已逾期 · ' : '到期 · ') + dayTitle(task.dueDate);
}

export function quickRescheduleDate(today: string, choice: number): string {
  const day = fromDateKey(today);
  const offset = choice === 2 ? ((8 - day.getDay()) % 7 || 7) : choice;
  day.setDate(day.getDate() + offset);
  return dateKey(day);
}

export function matchingTasks(tasks: Todo[], filter: string, query: string, today: string): Todo[] {
  const keyword = query.trim().toLowerCase();
  return tasks.filter((task: Todo) => {
    if (keyword && !task.title.toLowerCase().includes(keyword) && !(task.notes ?? '').toLowerCase().includes(keyword)) {
      return false;
    }
    switch (filter) {
      case '今天': return task.dueDate === today;
      case '未分类': return !task.listId;
      case '待完成': return !task.completedAt;
      case '逾期': return isOverdue(task, today);
      case '紧急': return task.priority === 2 && !task.completedAt;
      case '重要': return task.priority > 0 && !task.completedAt;
      case '已完成': return !!task.completedAt;
      default: return true;
    }
  });
}

export function pendingFilterCount(tasks: Todo[], filter: string, today: string): number {
  return matchingTasks(tasks, filter, '', today).filter((task: Todo) => !task.completedAt).length;
}

export function cardDateLabel(key: string, today: string): string {
  if (key === '~') { return '未设到期日'; }
  const day = fromDateKey(key);
  const weekday = '日一二三四五六'.charAt(day.getDay());
  return (key === today ? '今天 · ' : '') + '周' + weekday + ' · ' + day.getFullYear().toString() + '年';
}

export function browseCardHeight(count: number): number {
  return count === 0 ? 165 : 132 + Math.min(count, 5) * 74;
}

export function compareTasks(first: Todo, second: Todo): number {
  return second.priority - first.priority || (first.dueDate ?? '9999').localeCompare(second.dueDate ?? '9999');
}
