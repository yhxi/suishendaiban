import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo, picker } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Todo, TodoList } from './Cloud';
import { validBulkDate } from './BulkReschedule';

export interface BackupDocument {
  format: string;
  version: number;
  lists: TodoList[];
  tasks: Todo[];
}

export interface BackupReceiptEntry {
  id: string;
  kind: 'task' | 'list';
  title: string;
  outcome: 'added' | 'duplicate' | 'conflict';
  listId?: string | null;
}

export interface BackupPlan {
  skipped: BackupReceiptEntry[];
  lists: TodoList[];
  tasks: Todo[];
  duplicates: number;
  conflicts: string[];
}

const MAX_BYTES = 12 * 1024 * 1024;

function validId(id: string): boolean {
  return typeof id === 'string' && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id);
}

function validStamp(value: string): boolean {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$/.test(value) &&
    Number.isFinite(Date.parse(value));
}

export function backupId(kind: string, id: string): string {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: new util.TextEncoder().encodeInto('suishen-backup-v1:' + kind + ':' + id.toLowerCase()) });
  const hex = Array.from(md.digestSync().data).map((byte: number) => byte.toString(16).padStart(2, '0')).join('');
  return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-4' + hex.slice(13, 16) +
    '-8' + hex.slice(17, 20) + '-' + hex.slice(20, 32);
}

function copyTask(task: Todo, id: string, listId: string | null): Todo {
  return {
    id: id, title: task.title.trim(), notes: task.notes ?? '', priority: task.priority ?? 0,
    dueDate: task.dueDate ?? null, completedAt: task.completedAt ?? null, listId: listId,
    createdAt: task.createdAt, updatedAt: task.updatedAt, repeat: task.repeat ?? 'none', repeatWorkdays: task.repeatWorkdays, repeatAnchor: task.repeatAnchor, tags: task.tags, archivedAt: task.archivedAt ?? null
  };
}

export function makeBackup(tasks: Todo[], lists: TodoList[]): BackupDocument {
  const known = new Set(lists.map((list: TodoList) => list.id));
  return {
    format: 'suishendaiban-backup', version: 1,
    lists: lists.map((list: TodoList): TodoList => ({ id: list.id, name: list.name })),
    tasks: tasks.map((task: Todo) => copyTask(task, task.id, task.listId && known.has(task.listId) ? task.listId : null))
  };
}

export function planBackup(backup: BackupDocument, tasks: Todo[], lists: TodoList[]): BackupPlan {
  if (!backup || backup.format !== 'suishendaiban-backup' || backup.version !== 1 ||
    !Array.isArray(backup.lists) || !Array.isArray(backup.tasks) || backup.lists.length > 100 || backup.tasks.length > 3000) {
    throw new Error('备份格式或版本无效。');
  }
  const plan: BackupPlan = { lists: [], tasks: [], duplicates: 0, conflicts: [], skipped: [] };
  const mapped = new Map<string, TodoList>();
  const source = new Map<string, TodoList>();
  const destination = new Map<string, TodoList>();
  lists.forEach((list: TodoList) => { destination.set(list.id.toLowerCase(), list); });
  for (const list of backup.lists) {
    if (!list || !validId(list.id) || source.has(list.id.toLowerCase()) || typeof list.name !== 'string' ||
      !list.name.trim() || list.name.length > 40) { throw new Error('备份中的清单无效。'); }
    const id = list.id.toLowerCase();
    const name = list.name.trim();
    const restored = backupId('list', id);
    let match = lists.concat(plan.lists).find((candidate: TodoList) => candidate.name.trim().toLowerCase() === name.toLowerCase());
    if (!match) {
      if (destination.has(restored)) { throw new Error('目标账号中的同一清单已改名，请先核对该清单。'); }
      match = { id: restored, name: name };
      plan.lists.push(match);
      destination.set(restored, match);
    }
    source.set(id, list);
    mapped.set(id, match);
  }
  const live = new Map<string, Todo>();
  tasks.forEach((task: Todo) => { live.set(task.id.toLowerCase(), task); });
  const seen = new Set<string>();
  for (const task of backup.tasks) {
    if (!task || !validId(task.id) || seen.has(task.id.toLowerCase()) || typeof task.title !== 'string' ||
      !task.title.trim() || task.title.length > 160 || typeof task.notes !== 'string' || task.notes.length > 1000 ||
      ![0, 1, 2].includes(task.priority) || !['none','daily','weekly','monthly'].includes(task.repeat ?? '') ||
      (task.repeatAnchor !== undefined && task.repeatAnchor !== null && (!Number.isInteger(task.repeatAnchor) || task.repeatAnchor < 1 || task.repeatAnchor > 31 || task.repeat !== 'monthly')) ||
      (task.repeatWorkdays !== undefined && (typeof task.repeatWorkdays !== 'boolean' || (task.repeatWorkdays && task.repeat !== 'daily'))) ||
      (task.archivedAt !== undefined && task.archivedAt !== null && (!task.completedAt || !validStamp(task.archivedAt))) ||
      (task.dueDate !== null && !validBulkDate(task.dueDate)) || (task.repeat !== 'none' && !task.dueDate) ||
      (task.listId !== null && (!task.listId || !validId(task.listId) || !source.has(task.listId.toLowerCase()))) ||
      !validStamp(task.createdAt) || !validStamp(task.updatedAt) || (task.completedAt !== null && !validStamp(task.completedAt))) {
      throw new Error('备份中的待办无效。');
    }
    if (task.tags !== undefined && (!Array.isArray(task.tags) || task.tags.length > 8 ||
      task.tags.some((tag: string) => typeof tag !== 'string' || !tag.trim() || tag.trim().length > 20) ||
      new Set<string>(task.tags.map((tag: string) => tag.trim().toLowerCase())).size !== task.tags.length)) {
      throw new Error('备份中的标签无效。');
    }
    const id = task.id.toLowerCase();
    seen.add(id);
    const restoredId = backupId('task', id);
    const current = live.get(id) ?? live.get(restoredId);
    const list = task.listId ? mapped.get(task.listId.toLowerCase()) : undefined;
    if (current) {
      const currentList = current.listId ? destination.get(current.listId.toLowerCase())?.name ?? '' : '';
      const backupList = task.listId ? source.get(task.listId.toLowerCase())?.name ?? '' : '';
      if (current.title === task.title && (current.notes ?? '') === task.notes && current.dueDate === task.dueDate &&
        !!current.completedAt === !!task.completedAt && current.priority === task.priority &&
        (current.repeat ?? 'none') === task.repeat && !!current.repeatWorkdays === !!task.repeatWorkdays &&
        (current.repeatAnchor ?? (current.repeat === 'monthly' ? Number(current.dueDate?.slice(8, 10)) : 0)) ===
        (task.repeatAnchor ?? (task.repeat === 'monthly' ? Number(task.dueDate?.slice(8, 10)) : 0)) &&
        !!current.archivedAt === !!task.archivedAt && currentList === backupList &&
        JSON.stringify(current.tags ?? []) === JSON.stringify(task.tags ?? [])) {
        plan.duplicates++;
        plan.skipped.push({ id: current.id, kind: 'task', title: task.title, outcome: 'duplicate' });
      } else {
        plan.conflicts.push(task.title);
        plan.skipped.push({ id: current.id, kind: 'task', title: task.title, outcome: 'conflict' });
      }
    } else {
      plan.tasks.push(copyTask(task, restoredId, list?.id ?? null));
    }
  }
  if (lists.length + plan.lists.length > 100 || tasks.length + plan.tasks.length > 3000) {
    throw new Error('恢复后将超过 100 个清单或 3000 条待办。');
  }
  return plan;
}

export async function exportBackup(context: common.UIAbilityContext, backup: BackupDocument): Promise<boolean> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = ['随身待办备份.json'];
  const locations = await new picker.DocumentViewPicker(context).save(options);
  if (!locations.length) { return false; }
  const bytes = new util.TextEncoder().encodeInto(JSON.stringify(backup));
  const file = fileIo.openSync(locations[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    if (fileIo.writeSync(file.fd, bytes.buffer) !== bytes.byteLength) { throw new Error('备份文件未能完整写入。'); }
  } finally {
    fileIo.closeSync(file);
  }
  return true;
}

export async function openBackup(context: common.UIAbilityContext): Promise<BackupDocument | null> {
  const options = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 1;
  const locations = await new picker.DocumentViewPicker(context).select(options);
  if (!locations.length) { return null; }
  const file = fileIo.openSync(locations[0], fileIo.OpenMode.READ_ONLY);
  try {
    const size = fileIo.statSync(file.fd).size;
    if (size <= 0 || size > MAX_BYTES) { throw new Error('备份文件大小无效。'); }
    const bytes = new Uint8Array(size);
    const buffer = new ArrayBuffer(Math.min(size, 65536));
    const chunk = new Uint8Array(buffer);
    let offset = 0;
    while (offset < size) {
      const read = fileIo.readSync(file.fd, buffer, { length: Math.min(buffer.byteLength, size - offset) });
      if (read <= 0) { throw new Error('备份文件读取不完整。'); }
      bytes.set(chunk.subarray(0, read), offset);
      offset += read;
    }
    const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    return JSON.parse(decoder.decodeToString(bytes).replace(/^\uFEFF/, '')) as BackupDocument;
  } finally {
    fileIo.closeSync(file);
  }
}
