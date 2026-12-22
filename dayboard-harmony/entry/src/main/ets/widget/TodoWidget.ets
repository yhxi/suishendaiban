import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { fileIo as fs } from '@kit.CoreFileKit';

class Snapshot {
  day: string = '';
  lines: string = '';
  total: number = 0;
  pendingByDate: Record<string, number> = {};
}

export class TodoWidget {
  static onQuickEntry: (() => void) | null = null;
  private static quick: boolean = false;
  private static overdue: boolean = false;
  private static last: string = '';

  static requestQuickEntry(): void {
    TodoWidget.quick = true;
    TodoWidget.overdue = false;
    TodoWidget.onQuickEntry?.();
  }
  static requestOverdue(): void {
    TodoWidget.overdue = true;
    TodoWidget.quick = false;
    TodoWidget.onQuickEntry?.();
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
    const lines = snapshot.day === new Date().toDateString() && typeof snapshot.lines === 'string' ? snapshot.lines : '';
    const available = lines ? lines.split('\n') : [];
    const total = lines && Number.isInteger(snapshot.total) ? Math.max(available.length, snapshot.total) : available.length;
    const now = new Date();
    const today = now.getFullYear().toString() + '-' + (now.getMonth() + 1).toString().padStart(2, '0') +
      '-' + now.getDate().toString().padStart(2, '0');
    const counts = snapshot.pendingByDate ?? {};
    let overdue = 0;
    for (const day of Object.keys(counts)) {
      if (/^\d{4}-\d{2}-\d{2}$/.test(day) && day < today && Number.isInteger(counts[day]) && counts[day] > 0) {
        overdue += counts[day];
      }
    }
    return formBindingData.createFormBindingData({
      lines: available.slice(0, rows).join('\n'),
      extra: Math.max(0, total - rows),
      overdue: overdue,
      rows: rows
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
  static update(context: common.Context, titles: string[], pendingDates: string[] = []): void {
    const snapshot = new Snapshot();
    snapshot.day = new Date().toDateString();
    snapshot.total = titles.length;
    for (const day of pendingDates) { snapshot.pendingByDate[day] = (snapshot.pendingByDate[day] ?? 0) + 1; }
    snapshot.lines = titles.slice(0, 4).map((title: string) => '• ' + title.replace(/\s+/g, ' ').slice(0, 25)).join('\n');
    const data = JSON.stringify(snapshot);
    if (TodoWidget.last === data) { return; }
    try {
      const dir = TodoWidget.ensure(context);
      const target = dir + '/snapshot.tmp';
      const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, data); } finally { fs.closeSync(file); }
      fs.renameSync(target, dir + '/snapshot.json');
      TodoWidget.last = data;
      fs.listFileSync(dir).filter((name: string) => /^f-\d+$/.test(name)).forEach((name: string) => {
        const id = name.slice(2);
        const rows = TodoWidget.rowsForId(context, id);
        formProvider.updateForm(id, TodoWidget.binding(context, rows)).catch(() => { if (TodoWidget.last === data) { TodoWidget.last = ''; } });
      });
    } catch (_) { if (TodoWidget.last === data) { TodoWidget.last = ''; } }
  }
}
