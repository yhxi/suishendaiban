import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { Snapshot, Todo, TaskFields, TodoList } from './Cloud';
import { bulkCandidates, validBulkDate } from './BulkReschedule';

export interface PendingChange {
  kind: 'add' | 'edit' | 'complete' | 'remove' | 'restore' | 'list-add' | 'import';
  taskId: string;
  time: string;
  fields: TaskFields;
  completed?: boolean;
  restored?: Todo;
  imported?: Todo[];
  rejectionStatus?: number;
}

export interface FailedTaskChange {
  taskId: string;
  title: string;
  kind: string;
  status: number;
  time: string;
}

export const DELETED_TASK_RETENTION_MS: number = 7 * 24 * 60 * 60 * 1000;

export interface DeletedTask {
  task: Todo;
  deletedAt: number;
}

interface TaskDocument {
  version: number;
  tasks: Todo[];
  lists?: TodoList[];
  pending: PendingChange[];
  lastSyncAt?: string;
  revision?: number;
  deleted?: DeletedTask[];
}

export class TaskStore {
  private path: string;
  private document: TaskDocument = { version: 1, tasks: [], pending: [] };

  constructor(directory: string, accountId: string) {
    if (!/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(accountId)) {
      throw new Error('无法识别本机账号。');
    }
    this.path = directory + '/tasks-' + accountId + '.json';
    let exists: boolean;
    try {
      exists = fileIo.accessSync(this.path);
    } catch (error) {
      if ((error as BusinessError).code !== 13900002) {
        throw new Error('无法访问本机待办文件。');
      }
      exists = false;
    }
    if (exists) {
      const document = JSON.parse(fileIo.readTextSync(this.path, { encoding: 'utf-8' })) as TaskDocument;
      if (document.version !== 1 || !Array.isArray(document.tasks) || !Array.isArray(document.pending)) {
        throw new Error('无法读取本机待办。');
      }
      this.document = document;
    }
  }

  get lists(): TodoList[] {
    const lists = new Map<string, TodoList>();
    (this.document.lists ?? []).forEach((list: TodoList) => { lists.set(list.id, list); });
    for (const change of this.document.pending) {
      if (change.kind === 'list-add' && !lists.has(change.taskId)) {
        lists.set(change.taskId, { id: change.taskId, name: change.fields.title ?? '' });
      }
    }
    return Array.from(lists.values());
  }

  get listSupport(): boolean { return Array.isArray(this.document.lists); }

  get pendingCount(): number {
    return this.document.pending.length;
  }

  get lastSyncAt(): string {
    return this.document.lastSyncAt ?? '';
  }

  get failedCount(): number {
    return this.document.pending.filter((change: PendingChange) => change.rejectionStatus !== undefined).length;
  }

  failedDetails(): FailedTaskChange[] {
    return this.document.pending.filter((change: PendingChange) => change.rejectionStatus !== undefined)
      .map((change: PendingChange): FailedTaskChange => {
        const task = this.document.tasks.find((row: Todo) => row.id === change.taskId);
        const initial = this.document.pending.find((row: PendingChange) => row.taskId === change.taskId && !!row.fields.title);
        return {
          taskId: change.taskId, title: change.fields.title ?? change.restored?.title ?? task?.title ??
            initial?.fields.title ?? '本机待办', kind: change.kind, status: change.rejectionStatus ?? 400, time: change.time
        };
      });
  }

  get revision(): number {
    return this.document.revision ?? -1;
  }

  next(): PendingChange | undefined {
    const blocked = new Set<string>();
    for (const change of this.document.pending) {
      const targets = change.imported?.map((task: Todo) => task.id) ?? [change.taskId];
      const listIds = change.imported?.map((task: Todo) => task.listId ?? '') ?? [change.fields.listId ?? ''];
      if (change.rejectionStatus !== undefined || targets.some((id: string) => blocked.has(id)) ||
        listIds.some((id: string) => !!id && blocked.has(id))) {
        targets.forEach((id: string) => { blocked.add(id); });
      } else {
        return change;
      }
    }
    return undefined;
  }

  reject(change: PendingChange, status: number): void {
    if (this.next() !== change) {
      throw new Error('Queue changed');
    }
    const rejected: PendingChange = {
      kind: change.kind, taskId: change.taskId, time: change.time, fields: change.fields,
      completed: change.completed, restored: change.restored, imported: change.imported, rejectionStatus: status
    };
    const pending = this.document.pending.map((item: PendingChange) => item === change ? rejected : item);
    this.persist(this.document.tasks, pending);
  }

  retryFailed(failure?: FailedTaskChange, fields?: TaskFields): void {
    let changed = false;
    const pending: PendingChange[] = [];
    for (const change of this.document.pending) {
      if (changed && failure && fields && change.taskId === failure.taskId && change.kind === 'edit') {
        const old = change.fields;
        const remaining: TaskFields = {
          title: fields.title === undefined ? old.title : undefined,
          notes: fields.notes === undefined ? old.notes : undefined,
          dueDate: fields.dueDate === undefined ? old.dueDate : undefined,
          priority: fields.priority === undefined ? old.priority : undefined,
          repeat: fields.repeat === undefined ? old.repeat : undefined,
          listId: fields.listId === undefined ? old.listId : undefined
        };
        if (remaining.title !== undefined || remaining.notes !== undefined || remaining.dueDate !== undefined ||
          remaining.priority !== undefined || remaining.repeat !== undefined || remaining.listId !== undefined) {
          pending.push({ kind: change.kind, taskId: change.taskId, time: change.time, fields: remaining });
        }
        continue;
      }
      if (change.rejectionStatus !== undefined && (!failure || (!changed && change.taskId === failure.taskId &&
        change.kind === failure.kind && change.time === failure.time))) {
        changed = true;
        pending.push({
          kind: change.kind, taskId: change.taskId, time: change.time, fields: fields ?? change.fields,
          completed: change.completed, restored: change.restored, imported: change.imported
        });
      } else {
        pending.push(change);
      }
    }
    if (!changed && failure) { throw new Error('此同步项已经变化，请重新打开。'); }
    if (changed) { this.persist(this.document.tasks, pending); }
  }

  enqueue(change: PendingChange): void {
    this.persist(this.document.tasks, this.document.pending.concat(change));
  }

  importBackup(lists: TodoList[], tasks: Todo[]): void {
    const time = new Date().toISOString();
    const pending = this.document.pending.slice();
    lists.forEach((list: TodoList) => {
      pending.push({ kind: 'list-add', taskId: list.id, time: time, fields: { title: list.name } });
    });
    for (let index = 0; index < tasks.length; index += 40) {
      const batch = tasks.slice(index, index + 40);
      pending.push({ kind: 'import', taskId: batch[0].id, time: time, fields: {}, imported: batch });
    }
    this.persist(this.document.tasks, pending);
  }

  bulkReschedule(confirmedIds: string[], dueDate: string | null): number {
    if ((dueDate !== null && !validBulkDate(dueDate)) || confirmedIds.length === 0) { return 0; }
    const rows = bulkCandidates(this.visible(), confirmedIds, dueDate);
    // An intervening completion/deletion/no-op requires confirmation again, never a partial local write.
    if (rows.length !== confirmedIds.length) { return 0; }
    const time = new Date().toISOString();
    const changes = rows.map((task: Todo): PendingChange => ({
      kind: 'edit', taskId: task.id, time: time, fields: dueDate === null && task.repeat && task.repeat !== 'none' ? { dueDate: null, repeat: 'none' } : { dueDate: dueDate }
    }));
    this.persist(this.document.tasks, this.document.pending.concat(changes));
    return changes.length;
  }

  private retainDeleted(now: number): DeletedTask[] {
    const rows = Array.isArray(this.document.deleted) ? this.document.deleted : [];
    return rows.filter((entry: DeletedTask) => !!entry && !!entry.task && typeof entry.task.id === 'string' &&
      Number.isFinite(entry.deletedAt) && entry.deletedAt > now - DELETED_TASK_RETENTION_MS);
  }

  recentlyDeleted(now: number = Date.now()): DeletedTask[] {
    const live = new Set<string>(this.visible().map((row: Todo) => row.id));
    return this.retainDeleted(now).filter((entry: DeletedTask) => !live.has(entry.task.id))
      .sort((a: DeletedTask, b: DeletedTask) => b.deletedAt - a.deletedAt);
  }

  removeTasks(tasks: Todo[], at: number = Date.now()): void {
    if (!tasks.length) { return; }
    const visible = new Map<string, Todo>();
    this.visible().forEach((task: Todo) => { visible.set(task.id, task); });
    const affected = new Set<string>();
    const newRows: DeletedTask[] = [];
    const removes: PendingChange[] = [];
    const time = new Date(at).toISOString();
    for (const candidate of tasks) {
      const task = visible.get(candidate.id);
      if (!task || affected.has(task.id)) { continue; }
      affected.add(task.id);
      newRows.push({ task: task, deletedAt: at });
      removes.push({ kind: 'remove', taskId: task.id, time: time, fields: {} });
    }
    if (!removes.length) { return; }
    const rows = this.retainDeleted(at).filter((row: DeletedTask) => !affected.has(row.task.id)).concat(newRows);
    this.persist(this.document.tasks, this.document.pending.concat(removes), this.lastSyncAt,
      this.revision, this.document.lists, rows);
  }

  restoreDeleted(taskId: string, at: number = Date.now()): boolean {
    const rows = this.retainDeleted(at);
    const entry = rows.find((row: DeletedTask) => row.task.id === taskId);
    if (!entry) { return false; }
    const visible = this.visible().some((task: Todo) => task.id === taskId);
    const pending = this.document.pending.slice();
    if (!visible) {
      pending.push({ kind: 'restore', taskId: taskId, time: new Date(at).toISOString(), fields: {}, restored: entry.task });
    }
    this.persist(this.document.tasks, pending, this.lastSyncAt, this.revision, this.document.lists,
      rows.filter((row: DeletedTask) => row.task.id !== taskId));
    return true;
  }

  accept(snapshot: Snapshot, confirmed?: PendingChange): void {
    if (!Array.isArray(snapshot.tasks) || !Number.isInteger(snapshot.revision) || snapshot.revision < 0 || snapshot.revision < this.revision) {
      throw new Error('服务器数据格式有误。');
    }
    if (confirmed && this.next() !== confirmed) {
      throw new Error('本机上传队列已变化。');
    }
    const pending = confirmed ? this.document.pending.filter((item: PendingChange) => item !== confirmed)
      : this.document.pending;
    // A newer server snapshot may show the item restored from another device.
    // Keep a locally queued deletion, but retire older trash after a confirmed remote restoration.
    const live = new Set<string>(snapshot.tasks.map((task: Todo) => task.id));
    const removing = new Set<string>(pending.filter((change: PendingChange) => change.kind === 'remove')
      .map((change: PendingChange) => change.taskId));
    const deleted = this.retainDeleted(Date.now()).filter((entry: DeletedTask) =>
      !live.has(entry.task.id) || removing.has(entry.task.id));
    this.persist(snapshot.tasks, pending, new Date().toISOString(), snapshot.revision, snapshot.lists ?? this.document.lists,
      deleted);
  }

  visible(): Todo[] {
    const tasks = new Map<string, Todo>();
    for (const task of this.document.tasks) {
      tasks.set(task.id, task);
    }
    for (const change of this.document.pending) {
      if (change.kind === 'list-add') { continue; }
      if (change.kind === 'import') {
        (change.imported ?? []).forEach((task: Todo) => {
          if (!tasks.has(task.id)) { tasks.set(task.id, task); }
        });
        continue;
      }
      if (change.kind === 'remove') {
        tasks.delete(change.taskId);
        continue;
      }
      if (change.kind === 'restore') {
        if (!tasks.has(change.taskId) && change.restored) { tasks.set(change.taskId, change.restored); }
        continue;
      }
      const original = tasks.get(change.taskId);
      const fields = change.fields;
      if (!original && change.kind === 'add') {
        tasks.set(change.taskId, {
          id: change.taskId, title: fields.title ?? '', completedAt: null, createdAt: change.time,
          updatedAt: change.time, dueDate: fields.dueDate ?? null, notes: fields.notes ?? '',
          priority: fields.priority ?? 0, listId: fields.listId ?? null, repeat: fields.repeat ?? 'none'
        });
      } else if (original && change.kind !== 'add') {
        const completedAt = change.kind === 'complete'
          ? change.completed ? original.completedAt ?? change.time : null
          : original.completedAt;
        tasks.set(original.id, {
          id: original.id, createdAt: original.createdAt, updatedAt: change.time, completedAt: completedAt,
          title: fields.title ?? original.title, notes: fields.notes ?? original.notes,
          dueDate: fields.dueDate === undefined ? original.dueDate : fields.dueDate,
          priority: fields.priority ?? original.priority,
          listId: fields.listId === undefined ? original.listId : fields.listId,
          repeat: fields.repeat ?? original.repeat
        });
      }
    }
    return Array.from(tasks.values()).sort((first: Todo, second: Todo) =>
      Date.parse(second.createdAt) - Date.parse(first.createdAt));
  }

  private persist(tasks: Todo[], pending: PendingChange[], lastSyncAt: string = this.lastSyncAt,
    revision: number = this.revision, lists: TodoList[] | undefined = this.document.lists,
    deleted: DeletedTask[] = this.retainDeleted(Date.now())): void {
    const document: TaskDocument = { version: 1, tasks: tasks, pending: pending, lastSyncAt: lastSyncAt,
      lists: lists, revision: revision >= 0 ? revision : undefined, deleted: deleted.length ? deleted : undefined };
    const temporary = this.path + '.tmp';
    const bytes = new util.TextEncoder().encodeInto(JSON.stringify(document));
    const file = fileIo.openSync(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (fileIo.writeSync(file.fd, bytes.buffer) !== bytes.byteLength) {
        throw new Error('本机待办未能完整写入。');
      }
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(temporary, this.path);
    this.document = document;
  }
}
