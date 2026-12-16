import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FocusSnapshot } from './FocusTimer';

export interface SavedFocus {
  version: number;
  taskId: string;
  timer: FocusSnapshot;
}

export class FocusStorage {
  private path: string;
  constructor(dir: string, accountId: string) {
    this.path = dir + '/focus-' + encodeURIComponent(accountId) + '.json';
  }
  load(): SavedFocus | null {
    try {
      if (!fileIo.accessSync(this.path)) { return null; }
      const value = JSON.parse(fileIo.readTextSync(this.path, { encoding: 'utf-8' })) as SavedFocus;
      if (!value || value.version !== 1 || typeof value.taskId !== 'string' || !value.timer ||
        (value.timer.state !== 'idle' && !value.taskId)) { return null; }
      return value;
    } catch (err) {
      if ((err as BusinessError).code === 13900002) { return null; }
      throw new Error('Cannot read timer state');
    }
  }
  save(taskId: string, timer: FocusSnapshot): void {
    const value: SavedFocus = { version: 1, taskId: taskId, timer: timer };
    const temp = this.path + '.tmp';
    const file = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, JSON.stringify(value));
      fileIo.fsyncSync(file.fd);
    } finally { fileIo.closeSync(file); }
    fileIo.renameSync(temp, this.path);
  }
}
