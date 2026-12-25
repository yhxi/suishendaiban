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

export function shiftDay(key: string, direction: number): string {
  const date = fromDateKey(key);
  date.setDate(date.getDate() + direction);
  return dateKey(date);
}

export function nextRepeatWeekday(key: string, weekday: number): string {
  const date = fromDateKey(key);
  return shiftDay(key, (weekday - date.getDay() + 7) % 7);
}

export function nextRepeatMonthDay(key: string, day: number, forceFuture: boolean = false): string {
  const base = fromDateKey(key);
  for (let offset = 0; offset < 12; offset++) {
    const candidate = new Date(base.getFullYear(), base.getMonth() + offset, day);
    if (candidate.getDate() === day && (forceFuture ? dateKey(candidate) > key : dateKey(candidate) >= key)) {
      return dateKey(candidate);
    }
  }
  return key;
}

// Calendar week starts on Monday. Keep rollingWeek independent for "next 7 days".
export function weekMonday(key: string): string {
  return shiftDay(key, -((fromDateKey(key).getDay() + 6) % 7));
}

export function calendarWeekDays(key: string): CalendarDay[] {
  return rollingWeek(weekMonday(key));
}

export function rollingWeek(key: string): CalendarDay[] {
  const days: CalendarDay[] = [];
  for (let i = 0; i < 7; i++) {
    const day = fromDateKey(shiftDay(key, i));
    days.push({ date: dateKey(day), number: day.getDate(), thisMonth: true });
  }
  return days;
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

const QUICK_RESCHEDULE_DAYS = 3;

function dateAfterDays(today: string, offset: number): Date {
  const day = fromDateKey(today);
  day.setDate(day.getDate() + offset);
  return day;
}

export interface RescheduleDay {
  date: string;
  caption: string;
  weekday: string;
  shortDate: string;
}

export function quickRescheduleDays(today: string): RescheduleDay[] {
  return ['今天', '明天', '后天', '大后天'].map((caption: string, offset: number): RescheduleDay => {
    const day = dateAfterDays(today, offset);
    return { date: dateKey(day), caption: caption, weekday: '周' + '日一二三四五六'.charAt(day.getDay()),
      shortDate: (day.getMonth() + 1).toString() + '/' + day.getDate().toString() };
  });
}

export function canQuickReschedule(task: Todo, today: string): boolean {
  return !task.completedAt && !!task.dueDate && task.dueDate <= dateKey(dateAfterDays(today, QUICK_RESCHEDULE_DAYS));
}

export function parseTags(input: string): string[] {
  const tags: string[] = [];
  const names = new Set<string>();
  for (const part of input.split(/[,，、;；\n]/)) {
    const tag = part.trim();
    if (!tag || names.has(tag.toLowerCase())) { continue; }
    if (tag.length > 20) { throw new Error('每个标签最多 20 个字符。'); }
    names.add(tag.toLowerCase());
    tags.push(tag);
  }
  if (tags.length > 8) { throw new Error('每条待办最多 8 个标签。'); }
  return tags;
}

export function sameTags(first: string[] | undefined, second: string[] | undefined): boolean {
  const a = first ?? [];
  const b = second ?? [];
  return a.length === b.length && a.every((tag: string, index: number) => tag === b[index]);
}

export function matchingTasks(tasks: Todo[], filter: string, query: string, today: string): Todo[] {
  const keyword = query.trim().toLowerCase();
  return tasks.filter((task: Todo) => {
    const tags = task.tags ?? [];
    if (keyword.startsWith('#') && keyword.length > 1) {
      if (!tags.some((tag: string) => tag.toLowerCase() === keyword.slice(1))) { return false; }
    } else if (keyword && !task.title.toLowerCase().includes(keyword) && !(task.notes ?? '').toLowerCase().includes(keyword) &&
      !tags.some((tag: string) => tag.toLowerCase().includes(keyword))) {
      return false;
    }
    if (filter.startsWith('tag:')) {
      return tags.some((tag: string) => tag.toLowerCase() === filter.slice(4).toLowerCase());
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

export function browseRailWindow(count: number, selected: number): number {
  return Math.max(0, Math.min(Math.max(0, count - 5), Math.max(0, selected - 2)));
}

export function browseCardHeight(count: number): number {
  return count === 0 ? 165 : 132 + Math.min(count, 5) * 74;
}

export function sameVisibleTasks(left: Todo[], right: Todo[]): boolean {
  if (left.length !== right.length) { return false; }
  return left.every((a: Todo, index: number) => {
    const b = right[index];
    return a.id === b.id && a.title === b.title && a.dueDate === b.dueDate &&
      a.notes === b.notes && a.priority === b.priority && a.listId === b.listId && a.repeat === b.repeat && !!a.repeatWorkdays === !!b.repeatWorkdays && a.repeatAnchor === b.repeatAnchor &&
      a.completedAt === b.completedAt && (a.archivedAt ?? null) === (b.archivedAt ?? null) && a.createdAt === b.createdAt && sameTags(a.tags, b.tags);
  });
}

export function reuseTaskRows(previous: Todo[], next: Todo[]): Todo[] {
  const old = new Map<string, Todo>();
  previous.forEach((task: Todo) => { old.set(task.id, task); });
  return next.map((task: Todo) => {
    const prior = old.get(task.id);
    return prior && sameVisibleTasks([prior], [task]) ? prior : task;
  });
}

export function pendingDayCounts(tasks: Todo[], includeCompleted: boolean = false): Map<string, number> {
  const counts = new Map<string, number>();
  for (const task of tasks) {
    if (task.dueDate && (includeCompleted || !task.completedAt)) {
      counts.set(task.dueDate, (counts.get(task.dueDate) ?? 0) + 1);
    }
  }
  return counts;
}

function displayOrder(first: Todo, second: Todo): number {
  return Number(!!first.completedAt) - Number(!!second.completedAt) || compareTasks(first, second);
}

export interface TagSummary {
  name: string;
  pending: number;
}

export class TaskViewCache {
  private tagSource: Todo[] | null = null;
  private tagRows: TagSummary[] = [];

  tags(tasks: Todo[]): TagSummary[] {
    if (this.tagSource !== tasks) {
      const rows = new Map<string, TagSummary>();
      for (const task of tasks) {
        for (const tag of task.tags ?? []) {
          const key = tag.toLowerCase();
          const item = rows.get(key);
          if (item) { if (!task.completedAt) { item.pending++; } }
          else { rows.set(key, { name: tag, pending: task.completedAt ? 0 : 1 }); }
        }
      }
      this.tagRows = Array.from(rows.values()).sort((a: TagSummary, b: TagSummary) => a.name.localeCompare(b.name));
      this.tagSource = tasks;
    }
    return this.tagRows;
  }

  private listSource: Todo[] | null = null;
  private listKey: string = '';
  private rows: Todo[] = [];
  private browseSource: Todo[] | null = null;
  private browseQuery: string = '';
  private browseToday: string = '';
  private days: TaskDay[] = [];
  private countSource: Todo[] | null = null;
  private counts: Map<string, number> = new Map<string, number>();
  private allCounts: Map<string, number> = new Map<string, number>();
  private completedCounts: Map<string, number> = new Map<string, number>();

  invalidateList(): void { this.listSource = null; }

  invalidateTasks(): void {
    this.listSource = null;
    this.browseSource = null;
    this.countSource = null;
    this.tagSource = null;
  }

  list(tasks: Todo[], day: string, filter: string, query: string, today: string, listId: string): Todo[] {
    const key = JSON.stringify([day, filter, query, today, listId]);
    if (this.listSource !== tasks || this.listKey !== key) {
      const defaultOrder = !day && filter === '全部' && !query.trim();
      const quickDeadline = defaultOrder ? dateKey(dateAfterDays(today, QUICK_RESCHEDULE_DAYS)) : '';
      this.rows = (day ? tasks.filter((task: Todo) => task.dueDate === day) :
        matchingTasks(query.trim() || !listId ? tasks : tasks.filter((task: Todo) => task.listId === listId),
          query.trim() ? '全部' : filter, query, today)).sort((first: Todo, second: Todo) => {
            if (!day && !first.completedAt && !second.completedAt) {
              if (defaultOrder) {
                // Keep urgent and important tasks ahead of normal ones, even without a date.
                const firstGroup = first.priority > 0 ? 0 : first.dueDate && first.dueDate <= quickDeadline ? 1 : 2;
                const secondGroup = second.priority > 0 ? 0 : second.dueDate && second.dueDate <= quickDeadline ? 1 : 2;
                if (firstGroup !== secondGroup) { return firstGroup - secondGroup; }
              } else {
                const firstDue = first.dueDate && first.dueDate <= today ? 0 : 1;
                const secondDue = second.dueDate && second.dueDate <= today ? 0 : 1;
                if (firstDue !== secondDue) { return firstDue - secondDue; }
              }
            }
            return displayOrder(first, second);
          });
      this.listSource = tasks;
      this.listKey = key;
    }
    return this.rows;
  }

  browse(tasks: Todo[], query: string, today: string): TaskDay[] {
    if (this.browseSource !== tasks || this.browseQuery !== query || this.browseToday !== today) {
      const previous = new Map<string, TaskDay>();
      this.days.forEach((day: TaskDay) => { previous.set(day.key, day); });
      this.days = taskDays(matchingTasks(tasks, '全部', query, today).sort(displayOrder), today)
        .map((day: TaskDay) => {
          const old = previous.get(day.key);
          return old && old.completed === day.completed && sameVisibleTasks(old.tasks, day.tasks) ? old : day;
        });
      this.browseSource = tasks;
      this.browseQuery = query;
      this.browseToday = today;
    }
    return this.days;
  }

  private indexDayCounts(tasks: Todo[]): void {
    if (this.countSource === tasks) { return; }
    this.counts = new Map<string, number>();
    this.allCounts = new Map<string, number>();
    this.completedCounts = new Map<string, number>();
    for (const task of tasks) {
      if (task.dueDate) {
        this.allCounts.set(task.dueDate, (this.allCounts.get(task.dueDate) ?? 0) + 1);
        if (!task.completedAt) { this.counts.set(task.dueDate, (this.counts.get(task.dueDate) ?? 0) + 1); }
      }
      if (task.completedAt) {
        const date = dateKey(new Date(task.completedAt));
        this.completedCounts.set(date, (this.completedCounts.get(date) ?? 0) + 1);
      }
    }
    this.countSource = tasks;
  }

  count(tasks: Todo[], day: string, includeCompleted: boolean = false): number {
    this.indexDayCounts(tasks);
    return (includeCompleted ? this.allCounts : this.counts).get(day) ?? 0;
  }

  completedOn(tasks: Todo[], date: string): number {
    this.indexDayCounts(tasks);
    return this.completedCounts.get(date) ?? 0;
  }
}

export function compareTasks(first: Todo, second: Todo): number {
  return second.priority - first.priority || (first.dueDate ?? '9999').localeCompare(second.dueDate ?? '9999');
}
