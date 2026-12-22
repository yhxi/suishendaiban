import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { fileIo as fs } from '@kit.CoreFileKit';

class Snapshot {
  day: string = '';
  lines: string = '';
  taskIds: string = '';
  total: number = 0;
  pendingByDate: Record<string, number> = {};
}

export interface WidgetOptions {
  countOnly: boolean;
  showOverdue: boolean;
  showEmptyMessage: boolean;
}

export class TodoWidget {
  static onQuickEntry: (() => void) | null = null;
  private static quick: boolean = false;
  private static overdue: boolean = false;
  private static taskId: string = '';
  private static last: string = '';
  private static updates: Promise<boolean> = Promise.resolve(true);
  private static retryTimer: number = -1;
  private static retryCount: number = 0;
  private static generation: number = 0;

  static requestQuickEntry(): void {
    TodoWidget.taskId = '';
    TodoWidget.quick = true;
    TodoWidget.overdue = false;
    TodoWidget.onQuickEntry?.();
  }
  static requestOverdue(): void {
    TodoWidget.taskId = '';
    TodoWidget.overdue = true;
    TodoWidget.quick = false;
    TodoWidget.onQuickEntry?.();
  }
  static requestTask(id: string): void {
    TodoWidget.quick = false;
    TodoWidget.overdue = false;
    TodoWidget.taskId = /^[a-zA-Z0-9_-]{1,100}$/.test(id) ? id : '';
    TodoWidget.onQuickEntry?.();
  }
  static takeTask(): string {
    const id = TodoWidget.taskId;
    TodoWidget.taskId = '';
    return id;
  }
  static takeOverdue(): boolean {
    const open = TodoWidget.overdue;
    TodoWidget.overdue = false;
    return open;
  }
  static takeQuickEntry(): boolean {
    const quick = TodoWidget.quick;
    TodoWidget.quick = false;
    return quick;
  }
  private static dir(context: common.Context): string {
    return context.filesDir + '/todo-widget';
  }
  private static ensure(context: common.Context): string {
    const dir = TodoWidget.dir(context);
    try { fs.mkdirSync(dir); } catch (_) {}
    return dir;
  }
  static rowsForForm(name: string): number {
    return name === 'today_todo_2' ? 2 : name === 'today_todo_4' ? 4 : 3;
  }
  static options(context: common.Context): WidgetOptions {
    const path = TodoWidget.dir(context) + '/options.json';
    try {
      if (!fs.accessSync(path)) { return { countOnly: false, showOverdue: true, showEmptyMessage: false }; }
      const saved = JSON.parse(fs.readTextSync(path)) as WidgetOptions;
      return { countOnly: saved.countOnly !== false, showOverdue: saved.showOverdue !== false,
        showEmptyMessage: saved.showEmptyMessage === true };
    } catch (_) {
      return { countOnly: true, showOverdue: true, showEmptyMessage: false };
    }
  }

  static saveOptions(context: common.Context, options: WidgetOptions): Promise<boolean> {
    TodoWidget.writeJson(TodoWidget.ensure(context), 'options', JSON.stringify(options));
    return TodoWidget.refreshForms(context);
  }

  private static writeJson(dir: string, name: string, data: string): void {
    const tmp = dir + '/' + name + '.tmp';
    const file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(file.fd, data); } finally { fs.closeSync(file.fd); }
    fs.renameSync(tmp, dir + '/' + name + '.json');
  }

  static refreshForms(context: common.Context): Promise<boolean> {
    TodoWidget.updates = TodoWidget.updates.then(async () => {
      try {
        const names = fs.listFileSync(TodoWidget.dir(context)).filter((name: string) => /^f-\d+$/.test(name));
        const results = await Promise.all(names.map(async (name: string) => {
          const id = name.slice(2);
          try {
            await formProvider.updateForm(id, TodoWidget.binding(context, TodoWidget.rowsForId(context, id)));
            return true;
          } catch (_) { return false; }
        }));
        return results.every((success: boolean) => success);
      } catch (_) { return false; }
    });
    return TodoWidget.updates;
  }

  static rowsForId(context: common.Context, id: string): number {
    if (!/^\d+$/.test(id)) { return 3; }
    try {
      const rows = fs.readTextSync(TodoWidget.dir(context) + '/f-' + id).trim();
      return rows === '2' ? 2 : rows === '4' ? 4 : 3;
    } catch (_) { return 3; }
  }
  static binding(context: common.Context, rows: number = 3): formBindingData.FormBindingData {
    let snapshot = new Snapshot();
    try {
      snapshot = JSON.parse(fs.readTextSync(TodoWidget.dir(context) + '/snapshot.json')) as Snapshot;
    } catch (_) {}
    const options = TodoWidget.options(context);
    const current = snapshot.day === new Date().toDateString();
    const lines = current && typeof snapshot.lines === 'string' ? snapshot.lines : '';
    const available = lines ? lines.split('\n') : [];
    const total = current && Number.isInteger(snapshot.total) ? Math.max(available.length, snapshot.total) : available.length;
    const now = new Date();
    const today = now.getFullYear().toString() + '-' + (now.getMonth() + 1).toString().padStart(2, '0') +
      '-' + now.getDate().toString().padStart(2, '0');
    const counts = snapshot.pendingByDate ?? {};
    let overdue = 0;
    for (const day of Object.keys(counts)) {
      if (options.showOverdue && /^\d{4}-\d{2}-\d{2}$/.test(day) && day < today && Number.isInteger(counts[day]) && counts[day] > 0) {
        overdue += counts[day];
      }
    }
    return formBindingData.createFormBindingData({
      lines: options.countOnly ? '' : available.slice(0, rows).join('\n'),
      taskIds: options.countOnly || !current || !snapshot.taskIds ? '' : snapshot.taskIds.split('\n').slice(0, rows).join('\n'),
      extra: options.countOnly ? 0 : Math.max(0, total - rows),
      overdue: overdue,
      rows: rows,
      total: total,
      countOnly: options.countOnly,
      emptyLabel: options.showEmptyMessage && current ? '今天没有待办' : '打开应用查看'
    });
  }
  static register(context: common.Context, id: string, rows: number = 3): void {
    if (!/^\d+$/.test(id)) { return; }
    const file = fs.openSync(TodoWidget.ensure(context) + '/f-' + id,
      fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(file.fd, rows.toString()); } finally { fs.closeSync(file); }
  }
  static remove(context: common.Context, id: string): void {
    if (!/^\d+$/.test(id)) { return; }
    try { fs.unlinkSync(TodoWidget.dir(context) + '/f-' + id); } catch (_) {}
  }
  private static retryLatest(context: common.Context, data: string, generation: number): void {
    if (TodoWidget.generation !== generation || TodoWidget.retryCount >= 3) { return; }
    TodoWidget.retryCount++;
    TodoWidget.retryTimer = setTimeout(async () => {
      // A new local edit may have superseded this snapshot; never restore stale data.
      try {
        if (TodoWidget.generation !== generation || fs.readTextSync(TodoWidget.dir(context) + '/snapshot.json') !== data) { return; }
        const sent = await TodoWidget.refreshForms(context);
        if (TodoWidget.generation !== generation) { return; }
        if (sent) { TodoWidget.last = data; }
        else { TodoWidget.retryLatest(context, data, generation); }
      } catch (_) { TodoWidget.retryLatest(context, data, generation); }
    }, 800 * TodoWidget.retryCount);
  }

  static async update(context: common.Context, titles: string[], pendingDates: string[] = [], ids: string[] = []): Promise<void> {
    const snapshot = new Snapshot();
    snapshot.day = new Date().toDateString();
    snapshot.total = titles.length;
    snapshot.taskIds = titles.slice(0, 4).map((_title: string, index: number) => /^[a-zA-Z0-9_-]{1,100}$/.test(ids[index] ?? '') ? ids[index] : '').join('\n');
    for (const day of pendingDates) { snapshot.pendingByDate[day] = (snapshot.pendingByDate[day] ?? 0) + 1; }
    snapshot.lines = titles.slice(0, 4).map((title: string) => '• ' + title.replace(/\s+/g, ' ').slice(0, 25)).join('\n');
    const data = JSON.stringify(snapshot);
    if (TodoWidget.last === data) { return; }
    clearTimeout(TodoWidget.retryTimer);
    TodoWidget.retryCount = 0;
    const generation = ++TodoWidget.generation;
    try {
      TodoWidget.writeJson(TodoWidget.ensure(context), 'snapshot', data);
      TodoWidget.last = data;
      if (!await TodoWidget.refreshForms(context) && TodoWidget.generation === generation && TodoWidget.last === data) {
        TodoWidget.last = '';
        TodoWidget.retryLatest(context, data, generation);
      }
    } catch (_) { if (TodoWidget.last === data) { TodoWidget.last = ''; } }
  }
}
