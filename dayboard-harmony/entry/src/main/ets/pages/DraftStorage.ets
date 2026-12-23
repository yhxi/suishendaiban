import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { RepeatRule } from '../sync/Cloud';

// Drafts are merely unsaved form content. They are never a sync operation.
// The original task identity and revision allow the caller to check for conflicts.
export interface EditorDraft {
  taskId: string;
  baseUpdatedAt: string;
  title: string;
  notes: string;
  tags: string;
  priority: number;
  date: string;
  listId: string;
  repeat: RepeatRule;
  workdays: boolean;
  monthAnchor: number;
  reminder: string;
  copy: boolean;
}

interface QuickDraftFile {
  version: number;
  title: string;
}

interface EditorDraftFile {
  version: number;
  draft: EditorDraft | null;
}

export class DraftStorage {
  private quickPath: string;
  private editorPath: string;
  private savedQuick: string | null = null;
  private savedEditor: string | null = null;

  constructor(directory: string, accountId: string) {
    const suffix = encodeURIComponent(accountId) + '.json';
    this.quickPath = directory + '/quick-draft-' + suffix;
    this.editorPath = directory + '/editor-draft-' + suffix;
  }

  // Ignore absence or invalid JSON. Other filesystem errors must be surfaced,
  // rather than implicitly treating unreadable storage as a blank draft.
  private read(path: string): string | null {
    try {
      return fs.readTextSync(path, { encoding: 'utf-8' });
    } catch (error) {
      if ((error as BusinessError).code === 13900002) { return null; }
      throw new Error('Unable to read local task draft');
    }
  }

  private write(path: string, content: string): void {
    const temp = path + '.tmp';
    const bytes = new util.TextEncoder().encodeInto(content);
    const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      if (bytes.byteLength > 0 && fs.writeSync(file.fd, bytes.buffer) !== bytes.byteLength) {
        throw new Error('Incomplete task draft write');
      }
      fs.fsyncSync(file.fd);
    } finally {
      fs.closeSync(file);
    }
    // A partially written temp file is never used on restore.
    fs.renameSync(temp, path);
  }

  loadQuick(): string {
    this.savedQuick = null;
    const raw = this.read(this.quickPath);
    if (raw === null) { return ''; }
    try {
      const value = JSON.parse(raw) as QuickDraftFile;
      if (value && value.version === 1 && typeof value.title === 'string') {
        this.savedQuick = JSON.stringify(value);
        return value.title;
      }
    } catch (_) {}
    return '';
  }

  saveQuick(title: string): void {
    const value: QuickDraftFile = { version: 1, title: title };
    const content = JSON.stringify(value);
    if (this.savedQuick === content) { return; }
    this.write(this.quickPath, content);
    this.savedQuick = content;
  }

  clearQuick(): void {
    this.saveQuick('');
  }

  loadEditor(): EditorDraft | null {
    this.savedEditor = null;
    const raw = this.read(this.editorPath);
    if (raw === null) { return null; }
    try {
      const value = JSON.parse(raw) as EditorDraftFile;
      if (value && value.version === 1 && (value.draft === null || this.validEditor(value.draft))) {
        this.savedEditor = JSON.stringify(value);
        return value.draft;
      }
    } catch (_) {}
    return null;
  }

  private validEditor(draft: EditorDraft): boolean {
    return !!draft && typeof draft.taskId === 'string' && typeof draft.baseUpdatedAt === 'string' &&
      (!draft.taskId || !!draft.baseUpdatedAt) &&
      typeof draft.title === 'string' && typeof draft.notes === 'string' && typeof draft.tags === 'string' &&
      Number.isInteger(draft.priority) && draft.priority >= 0 && draft.priority <= 2 &&
      typeof draft.date === 'string' && (!draft.date || /^\d{4}-\d{2}-\d{2}$/.test(draft.date)) &&
      typeof draft.listId === 'string' &&
      (draft.repeat === 'none' || draft.repeat === 'daily' || draft.repeat === 'weekly' || draft.repeat === 'monthly') &&
      typeof draft.workdays === 'boolean' &&
      Number.isInteger(draft.monthAnchor) && draft.monthAnchor >= 1 && draft.monthAnchor <= 31 &&
      typeof draft.reminder === 'string' && (!draft.reminder || /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(draft.reminder)) &&
      typeof draft.copy === 'boolean';
  }

  saveEditor(draft: EditorDraft): void {
    if (!this.validEditor(draft)) { throw new Error('Invalid local task draft'); }
    this.writeEditor(draft);
  }

  clearEditor(): void {
    this.writeEditor(null);
  }

  private writeEditor(draft: EditorDraft | null): void {
    const value: EditorDraftFile = { version: 1, draft: draft };
    const content = JSON.stringify(value);
    if (this.savedEditor === content) { return; }
    this.write(this.editorPath, content);
    this.savedEditor = content;
  }
}
