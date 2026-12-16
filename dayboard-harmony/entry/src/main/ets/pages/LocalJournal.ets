import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';

export class LocalJournal {
  private file: string;
  private saved: string | null = null;

  constructor(directory: string, accountId: string) {
    this.file = directory + '/journal-' + encodeURIComponent(accountId) + '.txt';
  }

  load(): string {
    if (this.saved !== null) { return this.saved; }
    try {
      this.saved = fs.readTextSync(this.file, { encoding: 'utf-8' });
    } catch (error) {
      if ((error as BusinessError).code !== 13900002) { throw new Error('无法读取本机随记。'); }
      this.saved = '';
    }
    return this.saved;
  }

  save(value: string): void {
    if (this.load() === value) { return; }
    const path = this.file + '.tmp';
    const bytes = new util.TextEncoder().encodeInto(value);
    const fd = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      if (bytes.byteLength > 0 && fs.writeSync(fd.fd, bytes.buffer) !== bytes.byteLength) {
        throw new Error('写入不完整。');
      }
      fs.fsyncSync(fd.fd);
    } finally {
      fs.closeSync(fd);
    }
    fs.renameSync(path, this.file);
    this.saved = value;
  }
}
