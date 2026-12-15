import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { fileIo as fs } from '@kit.CoreFileKit';

class Snapshot {
  day: string = '';
  lines: string = '';
}

export class TodoWidget {
  static onQuickEntry: (() => void) | null = null;
  private static quick: boolean = false;
  private static last: string = '';

  static requestQuickEntry(): void {
    TodoWidget.quick = true;
    TodoWidget.onQuickEntry?.();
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
  static binding(context: common.Context): formBindingData.FormBindingData {
    let snapshot = new Snapshot();
    try {
      snapshot = JSON.parse(fs.readTextSync(TodoWidget.dir(context) + '/snapshot.json')) as Snapshot;
    } catch (_) {}
    const lines = snapshot.day === new Date().toDateString() && typeof snapshot.lines === 'string' ? snapshot.lines : '';
    return formBindingData.createFormBindingData({ lines: lines });
  }
  static register(context: common.Context, id: string): void {
    if (!/^\d+$/.test(id)) { return; }
    const file = fs.openSync(TodoWidget.ensure(context) + '/f-' + id, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    fs.closeSync(file);
  }
  static remove(context: common.Context, id: string): void {
    if (!/^\d+$/.test(id)) { return; }
    try { fs.unlinkSync(TodoWidget.dir(context) + '/f-' + id); } catch (_) {}
  }
  static update(context: common.Context, titles: string[]): void {
    const snapshot = new Snapshot();
    snapshot.day = new Date().toDateString();
    snapshot.lines = titles.slice(0, 3).map((title: string) => '• ' + title.replace(/\s+/g, ' ').slice(0, 25)).join('\n');
    const data = JSON.stringify(snapshot);
    if (TodoWidget.last === data) { return; }
    try {
      const dir = TodoWidget.ensure(context);
      const target = dir + '/snapshot.tmp';
      const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, data); } finally { fs.closeSync(file); }
      fs.renameSync(target, dir + '/snapshot.json');
      TodoWidget.last = data;
      const binding = TodoWidget.binding(context);
      fs.listFileSync(dir).filter((name: string) => /^f-\d+$/.test(name)).forEach((name: string) => {
        formProvider.updateForm(name.slice(2), binding).catch(() => {});
      });
    } catch (_) {}
  }
}
