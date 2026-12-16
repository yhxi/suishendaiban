import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { Snapshot, Todo, TaskFields, TodoList } from './Cloud';

export interface PendingChange {
  kind: 'add' | 'edit' | 'complete' | 'remove' | 'restore';
  taskId: string;
  time: string;
  fields: TaskFields;
  completed?: boolean;
  restored?: Todo;
  rejectionStatus?: number;
}

export interface FailedTaskChange {
  taskId: string;
  title: string;
  kind: string;
  status: number;
  time: string;
}

interface TaskDocument {
  version: number;
  tasks: Todo[];
  lists?: TodoList[];
  pending: PendingChange[];
  lastSyncAt?: string;
  revision?: number;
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

  get lists(): TodoList[] { return this.document.lists ?? []; }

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
      if (change.rejectionStatus !== undefined) {
        blocked.add(change.taskId);
      } else if (!blocked.has(change.taskId)) {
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
      completed: change.completed, restored: change.restored, rejectionStatus: status
    };
    const pending = this.document.pending.map((item: PendingChange) => item === change ? rejected : item);
    this.persist(this.document.tasks, pending);
  }

  retryFailed(): void {
    const pending = this.document.pending.map((change: PendingChange): PendingChange => {
      if (change.rejectionStatus === undefined) { return change; }
      return {
        kind: change.kind, taskId: change.taskId, time: change.time, fields: change.fields,
        completed: change.completed, restored: change.restored
      };
    });
    this.persist(this.document.tasks, pending);
  }

  enqueue(change: PendingChange): void {
    this.persist(this.document.tasks, this.document.pending.concat(change));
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
    this.persist(snapshot.tasks, pending, new Date().toISOString(), snapshot.revision, snapshot.lists ?? this.document.lists);
  }

  visible(): Todo[] {
    const tasks = new Map<string, Todo>();
    for (const task of this.document.tasks) {
      tasks.set(task.id, task);
    }
    for (const change of this.document.pending) {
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
    revision: number = this.revision, lists: TodoList[] | undefined = this.document.lists): void {
    const document: TaskDocument = { version: 1, tasks: tasks, pending: pending, lastSyncAt: lastSyncAt,
      lists: lists, revision: revision >= 0 ? revision : undefined };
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
