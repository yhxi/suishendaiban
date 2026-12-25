import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { EditBasis, Snapshot, SyncState, Todo, TaskFields, TodoList } from './Cloud';
import type { BackupReceiptEntry } from './TaskBackup';
import { bulkCandidates, validBulkDate } from './BulkReschedule';
import { BUILT_IN_TASK_TEMPLATES, TaskTemplate, TaskTemplateEntry } from './TaskTemplates';

export interface PendingChange {
  kind: 'add' | 'edit' | 'complete' | 'remove' | 'restore' | 'list-add' | 'list-rename' | 'list-remove' | 'import';
  taskId: string;
  time: string;
  fields: TaskFields;
  completed?: boolean;
  restored?: Todo;
  imported?: Todo[];
  rejectionStatus?: number;
  rejectionField?: string;
  base?: EditBasis;
  conflicts?: EditBasis;
}

export interface FailedTaskChange {
  taskId: string;
  title: string;
  kind: string;
  status: number;
  time: string;
  field?: string;
  missingList?: boolean;
  conflicts?: EditBasis;
  local?: EditBasis;
  archived?: boolean;
}

export const DELETED_TASK_RETENTION_MS: number = 7 * 24 * 60 * 60 * 1000;

export interface DeletedTask {
  task: Todo;
  deletedAt: number;
}

export interface BackupReceiptRow {
  entry: BackupReceiptEntry;
  status: string;
  note: string;
}

export interface BackupBatch {
  id: string;
  createdAt: string;
  rows: BackupReceiptEntry[];
}

interface TaskDocument {
  version: number;
  tasks: Todo[];
  lists?: TodoList[];
  pending: PendingChange[];
  lastSyncAt?: string;
  revision?: number;
  deleted?: DeletedTask[];
  backupReceipt?: BackupReceiptEntry[];
  backupHistory?: BackupBatch[];
  templates?: TaskTemplate[];
  tagsSupported?: boolean;
  repeatWorkdaysSupported?: boolean;
  archiveSupported?: boolean;
  incrementalSupported?: boolean;
}

export class TaskStore {
  private path: string;
  private localWrite: Promise<void> | null = null;
  private document: TaskDocument = { version: 1, tasks: [], pending: [] };
  private projectedDocument: TaskDocument | null = null;
  private projectedRows: Todo[] = [];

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

  get lists(): TodoList[] { return this.visibleLists(); }

  visibleLists(preview?: PendingChange): TodoList[] {
    const lists = new Map<string, TodoList>();
    (this.document.lists ?? []).forEach((list: TodoList) => { lists.set(list.id, list); });
    const rejectedLists = new Set<string>();
    for (const change of (preview ? this.document.pending.concat(preview) : this.document.pending)) {
      if (change.kind === 'list-add' && change.rejectionStatus !== undefined) { rejectedLists.add(change.taskId); }
      if (change.kind === 'list-add' && !lists.has(change.taskId)) {
        const label = change.fields.title ?? '';
        lists.set(change.taskId, { id: change.taskId, name: change.rejectionStatus !== undefined ? label + '（待处理）' : label });
      } else if (change.kind === 'list-rename' && lists.has(change.taskId) && change.rejectionStatus === undefined) {
        lists.set(change.taskId, { id: change.taskId, name: change.fields.title ?? '' });
      } else if (change.kind === 'list-remove' && change.rejectionStatus === undefined && !rejectedLists.has(change.taskId)) {
        lists.delete(change.taskId);
      }
    }
    return Array.from(lists.values());
  }

  get listSupport(): boolean { return Array.isArray(this.document.lists); }
  get tagsSupport(): boolean { return this.document.tagsSupported === true; }
  get repeatWorkdaysSupport(): boolean { return this.document.repeatWorkdaysSupported === true; }
  get archiveSupport(): boolean { return this.document.archiveSupported === true; }
  get explicitAnchorSupport(): boolean { return this.document.incrementalSupported === true; }
  get deltaBase(): number | undefined { return this.document.incrementalSupported && this.revision >= 0 ? this.revision : undefined; }

  async archiveTasks(ids: string[], archived: boolean): Promise<number> {
    if (!this.archiveSupport || !ids.length || new Set<string>(ids).size !== ids.length) { return 0; }
    const selected = new Set<string>(ids);
    const rows = this.visible().filter((task: Todo) => selected.has(task.id) && !!task.completedAt && !!task.archivedAt !== archived);
    if (rows.length !== ids.length) { return 0; }
    const time = new Date().toISOString();
    const changes = rows.map((task: Todo): PendingChange => ({
      kind: 'edit', taskId: task.id, time: time, fields: { archived: archived }
    }));
    await this.persistPendingAsync(this.document.pending.concat(changes));
    return rows.length;
  }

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
            initial?.fields.title ?? '本机待办', kind: change.kind, status: change.rejectionStatus ?? 400, time: change.time,
          field: change.rejectionField, conflicts: change.conflicts, archived: change.fields.archived,
          local: { dueDate: change.fields.dueDate, notes: change.fields.notes }, missingList: !!change.fields.listId && (change.rejectionField === 'missing-list' ||
            (this.listSupport && !this.lists.some((list: TodoList) => list.id === change.fields.listId)))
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

  reject(change: PendingChange, status: number, field?: string, conflicts?: EditBasis): void {
    if (this.next() !== change) {
      throw new Error('Queue changed');
    }
    const rejected: PendingChange = {
      kind: change.kind, taskId: change.taskId, time: change.time, fields: change.fields,
      completed: change.completed, restored: change.restored, imported: change.imported, rejectionStatus: status, rejectionField: field, base: change.base, conflicts: conflicts
    };
    const pending = this.document.pending.map((item: PendingChange) => item === change ? rejected : item);
    this.persist(this.document.tasks, pending);
  }

  cancelRejectedArchive(failure: FailedTaskChange): boolean {
    const request = this.document.pending.find((change: PendingChange) => change.taskId === failure.taskId &&
      change.time === failure.time && change.kind === 'edit' && change.rejectionStatus !== undefined &&
      change.fields.archived !== undefined && Object.keys(change.fields).length === 1);
    if (!request) { return false; }
    this.persist(this.document.tasks, this.document.pending.filter((change: PendingChange) => change !== request));
    return true;
  }

  retryWithoutList(failure: FailedTaskChange): void {
    const current = this.failedDetails().find((item: FailedTaskChange) =>
      item.taskId === failure.taskId && item.kind === failure.kind && item.time === failure.time);
    if (!current?.missingList || (current.kind !== 'add' && current.kind !== 'edit')) {
      throw new Error('该同步项的清单状态已变化。');
    }
    this.retryFailed(current, { listId: null }, true);
  }

  retryFailed(failure?: FailedTaskChange, fields?: TaskFields, clearList: boolean = false): void {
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
          repeatWorkdays: fields.repeatWorkdays === undefined ? old.repeatWorkdays : undefined,
          repeatAnchor: fields.repeatAnchor === undefined ? old.repeatAnchor : undefined,
          archived: fields.archived === undefined ? old.archived : undefined,
          listId: fields.listId === undefined ? old.listId : undefined,
          tags: fields.tags === undefined ? old.tags : undefined
        };
        if (remaining.title !== undefined || remaining.notes !== undefined || remaining.dueDate !== undefined ||
          remaining.priority !== undefined || remaining.repeat !== undefined || remaining.repeatWorkdays !== undefined || remaining.repeatAnchor !== undefined || remaining.archived !== undefined || remaining.listId !== undefined || remaining.tags !== undefined) {
          pending.push({ kind: change.kind, taskId: change.taskId, time: change.time, fields: remaining,
            base: { dueDate: remaining.dueDate === undefined ? undefined : change.base?.dueDate,
              notes: remaining.notes === undefined ? undefined : change.base?.notes } });
        }
        continue;
      }
      if (change.rejectionStatus !== undefined && !change.conflicts && (!failure || (!changed && change.taskId === failure.taskId &&
        change.kind === failure.kind && change.time === failure.time))) {
        changed = true;
        const replacement: TaskFields = clearList ? {
          title: change.fields.title, notes: change.fields.notes, dueDate: change.fields.dueDate,
          priority: change.fields.priority, repeat: change.fields.repeat, repeatWorkdays: change.fields.repeatWorkdays, repeatAnchor: change.fields.repeatAnchor, archived: change.fields.archived, tags: change.fields.tags, listId: null
        } : fields ?? change.fields;
        pending.push({
          kind: change.kind, taskId: change.taskId, time: change.time, fields: replacement,
          completed: change.completed, restored: change.restored, imported: change.imported, base: change.base
        });
      } else {
        pending.push(change);
      }
    }
    if (!changed && failure) { throw new Error('此同步项已经变化，请重新打开。'); }
    if (changed) { this.persist(this.document.tasks, pending); }
  }

  resolveConflict(failure: FailedTaskChange, keepLocal: boolean): void {
    let resolved = false;
    const pending = this.document.pending.map((change: PendingChange): PendingChange => {
      if (resolved || !change.conflicts || change.taskId !== failure.taskId ||
        change.time !== failure.time || change.kind !== failure.kind) { return change; }
      const remote = change.conflicts;
      const dueDate = !keepLocal && remote.dueDate !== undefined ? remote.dueDate : change.fields.dueDate;
      const fields: TaskFields = {
        title: change.fields.title, priority: change.fields.priority, listId: change.fields.listId, tags: change.fields.tags,
        dueDate: dueDate, notes: !keepLocal && remote.notes !== undefined ? remote.notes : change.fields.notes,
        repeat: !keepLocal && remote.dueDate === null && change.fields.repeat ? 'none' : change.fields.repeat,
        repeatWorkdays: !keepLocal && remote.dueDate === null ? undefined : change.fields.repeatWorkdays,
        repeatAnchor: !keepLocal && remote.dueDate !== undefined ? undefined : change.fields.repeatAnchor, archived: change.fields.archived
      };
      const base: EditBasis = {
        dueDate: remote.dueDate !== undefined ? remote.dueDate : change.base?.dueDate,
        notes: remote.notes !== undefined ? remote.notes : change.base?.notes
      };
      resolved = true;
      return { kind: change.kind, taskId: change.taskId, time: change.time, fields: fields, base: base };
    });
    if (!resolved) { throw new Error('此冲突已发生变化，请重新打开。'); }
    this.persist(this.document.tasks, pending);
  }

  private prepareChange(change: PendingChange, requireTask: boolean = false): void {
    const needsBase = change.kind === 'edit' && (change.fields.dueDate !== undefined || change.fields.notes !== undefined);
    if (!needsBase && !requireTask) { return; }
    const prior = this.projectTasks(undefined, [], change.taskId).get(change.taskId);
    if (!prior && requireTask) { throw new Error('本机待办已变更。'); }
    if (prior && needsBase) {
      change.base = { dueDate: change.fields.dueDate === undefined ? undefined : prior.dueDate,
        notes: change.fields.notes === undefined ? undefined : prior.notes ?? '' };
    }
  }

  enqueue(change: PendingChange): void {
    this.prepareChange(change);
    this.persist(this.document.tasks, this.document.pending.concat(change));
  }

  async waitForLocalWrite(): Promise<void> {
    while (this.localWrite) { await this.localWrite.catch(() => {}); }
  }

  async enqueueAsync(change: PendingChange, requireTask: boolean = false): Promise<void> {
    if (this.localWrite) { throw new Error('本机正在保存，请稍后再试。'); }
    this.prepareChange(change, requireTask);
    await this.persistPendingAsync(this.document.pending.concat(change));
  }

  private async persistPendingAsync(pending: PendingChange[]): Promise<void> {
    if (this.localWrite) { throw new Error('本机正在保存，请稍后再试。'); }
    const doc: TaskDocument = {
      version: 1, tasks: this.document.tasks, pending: pending,
      lists: this.document.lists, lastSyncAt: this.lastSyncAt, revision: this.document.revision,
      deleted: this.document.deleted, backupReceipt: this.document.backupReceipt,
      backupHistory: this.document.backupHistory, templates: this.document.templates, tagsSupported: this.document.tagsSupported, repeatWorkdaysSupported: this.document.repeatWorkdaysSupported,
      archiveSupported: this.document.archiveSupported, incrementalSupported: this.document.incrementalSupported
    };
    const write = this.writeAsync(doc);
    this.localWrite = write;
    try { await write; } finally { this.localWrite = null; }
  }

  private async writeAsync(document: TaskDocument): Promise<void> {
    const temporary = this.path + '.tmp';
    const bytes = new util.TextEncoder().encodeInto(JSON.stringify(document));
    const file = await fileIo.open(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (await fileIo.write(file.fd, bytes.buffer) !== bytes.byteLength) {
        throw new Error('本机待办未能完整写入。');
      }
      await fileIo.fsync(file.fd);
    } finally { await fileIo.close(file); }
    await fileIo.rename(temporary, this.path);
    this.document = document;
  }

  validateListName(id: string, name: string): string {
    const title = name.trim();
    if (!title || title.length > 40) { throw new Error('清单名称须为 1–40 个字符。'); }
    if (this.lists.some((list: TodoList) => list.id !== id && list.name.trim().toLowerCase() === title.toLowerCase())) {
      throw new Error('已有同名清单，请换一个名称。');
    }
    if (!id && this.lists.length >= 100) { throw new Error('自定义清单最多 100 份。'); }
    return title;
  }

  async createList(name: string, id: string = util.generateRandomUUID()): Promise<void> {
    const title = this.validateListName('', name);
    await this.enqueueAsync({ kind: 'list-add', taskId: id,
      time: new Date().toISOString(), fields: { title: title } });
  }

  async renameList(id: string, name: string): Promise<void> {
    const title = this.validateListName(id, name);
    if (!this.lists.some((list: TodoList) => list.id === id)) { throw new Error('这份清单不存在。'); }
    // Failed name collision can be corrected in place without stranding pending tasks.
    const failed = this.document.pending.find((change: PendingChange) => change.taskId === id &&
      (change.kind === 'list-add' || change.kind === 'list-rename') && change.rejectionStatus !== undefined);
    if (failed) {
      const replacement: PendingChange = { kind: failed.kind, taskId: id, time: new Date().toISOString(), fields: { title: title } };
      await this.persistPendingAsync(this.document.pending.map((change: PendingChange) => change === failed ? replacement : change));
      return;
    }
    await this.enqueueAsync({ kind: 'list-rename', taskId: id, time: new Date().toISOString(), fields: { title: title } });
  }

  async removeList(id: string): Promise<void> {
    if (!this.lists.some((list: TodoList) => list.id === id)) { throw new Error('这份清单不存在。'); }
    const failedAdd = this.document.pending.find((change: PendingChange) => change.taskId === id &&
      change.kind === 'list-add' && change.rejectionStatus !== undefined);
    if (failedAdd) {
      // Never drop a failed offline list that may own pending tasks; rename and sync first.
      throw new Error('这份清单尚未同步成功，请先改名或重试，再删除。');
    }
    const pending = this.document.pending.filter((change: PendingChange) =>
      !(change.taskId === id && change.kind === 'list-rename' && change.rejectionStatus !== undefined));
    pending.push({ kind: 'list-remove', taskId: id, time: new Date().toISOString(), fields: { title: this.lists.find((list: TodoList) => list.id === id)?.name } });
    await this.persistPendingAsync(pending);
  }

  addTasks(fields: TaskFields[]): string[] {
    if (!fields.length) { return []; }
    if (this.visible().length + fields.length > 3000) { throw new Error('全部待办最多 3000 条。'); }
    const time = new Date().toISOString();
    const changes = fields.map((task: TaskFields): PendingChange => ({
      kind: 'add', taskId: util.generateRandomUUID(), time: time, fields: task
    }));
    this.persist(this.document.tasks, this.document.pending.concat(changes));
    return changes.map((change: PendingChange) => change.taskId);
  }

  taskTemplates(): TaskTemplate[] {
    return BUILT_IN_TASK_TEMPLATES.concat(this.document.templates ?? []);
  }

  saveTaskTemplate(name: string, ids: string[]): string {
    const title = name.trim();
    if (!title || title.length > 80) { throw new Error('模板名称须为 1–80 个字符。'); }
    if (!ids.length || ids.length > 100 || new Set<string>(ids).size !== ids.length) {
      throw new Error('请选择 1–100 条待办。');
    }
    if (this.taskTemplates().some((template: TaskTemplate) => template.name.toLowerCase() === title.toLowerCase())) {
      throw new Error('已有同名模板，请换一个名称。');
    }
    const existing = new Map<string, Todo>();
    this.visible().forEach((task: Todo) => { existing.set(task.id, task); });
    const entries = ids.map((id: string): TaskTemplateEntry => {
      const task = existing.get(id);
      if (!task) { throw new Error('选中的待办已发生变化，请重新选择。'); }
      return { title: task.title, notes: task.notes ?? '', priority: task.priority };
    });
    const template: TaskTemplate = { id: util.generateRandomUUID(), name: title, entries: entries };
    const templates = (this.document.templates ?? []).concat(template);
    this.persist(this.document.tasks, this.document.pending, undefined, undefined, undefined,
      undefined, undefined, undefined, templates);
    return template.id;
  }

  addFromTemplate(id: string, dueDate: string | null): number {
    const template = this.taskTemplates().find((item: TaskTemplate) => item.id === id);
    if (!template || !template.entries.length) { throw new Error('找不到可用的待办模板。'); }
    if (dueDate !== null && !validBulkDate(dueDate)) { throw new Error('请选择有效的到期日。'); }
    this.addTasks(template.entries.map((entry: TaskTemplateEntry): TaskFields => ({
      title: entry.title, notes: entry.notes, priority: entry.priority, dueDate: dueDate
    })));
    return template.entries.length;
  }

  importBackup(lists: TodoList[], tasks: Todo[], skipped: BackupReceiptEntry[] = []): void {
    const time = new Date().toISOString();
    const pending = this.document.pending.slice();
    lists.forEach((list: TodoList) => {
      pending.push({ kind: 'list-add', taskId: list.id, time: time, fields: { title: list.name } });
    });
    for (let index = 0; index < tasks.length; index += 40) {
      const batch = tasks.slice(index, index + 40);
      pending.push({ kind: 'import', taskId: batch[0].id, time: time, fields: {}, imported: batch });
    }
    const entries: BackupReceiptEntry[] = lists.map((list: TodoList): BackupReceiptEntry =>
      ({ id: list.id, kind: 'list', title: list.name, outcome: 'added' }));
    tasks.forEach((task: Todo) => {
      entries.push({ id: task.id, kind: 'task', title: task.title, listId: task.listId, outcome: 'added' });
    });
    const rows = entries.concat(skipped);
    const receipt: BackupBatch = { id: util.generateRandomUUID(), createdAt: time, rows: rows };
    const history = [receipt].concat(this.backupBatches()).slice(0, 5);
    this.persist(this.document.tasks, pending, undefined, undefined, this.document.lists, undefined, rows, history);
  }

  backupBatches(): BackupBatch[] {
    if (this.document.backupHistory) { return this.document.backupHistory; }
    if (this.document.backupReceipt) { return [{ id: 'legacy', createdAt: '', rows: this.document.backupReceipt }]; }
    return [];
  }

  backupReceiptRows(state: SyncState | null, id?: string): BackupReceiptRow[] {
    const queued = new Set<string>();
    const rejected = new Map<string, number>();
    for (const change of this.document.pending) {
      const targets = change.kind === 'import' ? (change.imported ?? []).map((task: Todo) => 'task:' + task.id) :
        change.kind === 'list-add' ? ['list:' + change.taskId] : [];
      for (const key of targets) {
        queued.add(key);
        if (change.rejectionStatus !== undefined) { rejected.set(key, change.rejectionStatus); }
      }
    }
    const tasks = new Set(this.document.tasks.map((task: Todo) => task.id));
    const lists = new Set((this.document.lists ?? []).map((list: TodoList) => list.id));
    const peer = !!state && state.revision === this.revision && state.windows?.revision === state.revision;
    const batches = this.backupBatches();
    const batch = id ? batches.find((entry: BackupBatch) => entry.id === id) : batches[0];
    return (batch?.rows ?? []).map((entry: BackupReceiptEntry): BackupReceiptRow => {
      const key = entry.kind + ':' + entry.id;
      const code = rejected.get(key);
      let status: string;
      let note = '';
      if (entry.outcome === 'duplicate') { status = '跳过重复'; }
      else if (entry.outcome === 'conflict') { status = '保留冲突'; }
      else if (code !== undefined) { status = '同步失败'; note = '云端拒绝此项（' + code.toString() + '）'; }
      else if (entry.listId && rejected.has('list:' + entry.listId)) {
        status = '同步失败'; note = '所属清单恢复失败，请在同步详情中核对清单。';
      } else if (queued.has(key)) { status = '待上传'; }
      else if (entry.kind === 'task' ? tasks.has(entry.id) : lists.has(entry.id)) {
        status = peer ? 'Windows 已确认' : '云端已接收';
      } else { status = '待核对'; note = '最近一次云端清单中未找到此项。'; }
      return { entry: entry, status: status, note: note };
    });
  }

  bulkReschedule(confirmedIds: string[], dueDate: string | null): number {
    if ((dueDate !== null && !validBulkDate(dueDate)) || confirmedIds.length === 0) { return 0; }
    const rows = bulkCandidates(this.visible(), confirmedIds, dueDate);
    // An intervening completion/deletion/no-op requires confirmation again, never a partial local write.
    if (rows.length !== confirmedIds.length) { return 0; }
    const time = new Date().toISOString();
    const changes = rows.map((task: Todo): PendingChange => ({
      kind: 'edit', taskId: task.id, time: time, base: { dueDate: task.dueDate }, fields: dueDate === null && task.repeat && task.repeat !== 'none' ? { dueDate: null, repeat: 'none' } : { dueDate: dueDate }
    }));
    this.persist(this.document.tasks, this.document.pending.concat(changes));
    return changes.length;
  }

  bulkComplete(ids: string[]): number {
    const selected = new Set<string>(ids);
    if (!ids.length || selected.size !== ids.length) { return 0; }
    const rows = this.visible().filter((task: Todo) => selected.has(task.id) && !task.completedAt);
    if (rows.length !== ids.length) { return 0; }
    const time = new Date().toISOString();
    const changes = rows.map((task: Todo): PendingChange => ({
      kind: 'complete', taskId: task.id, time: time, fields: {}, completed: true
    }));
    this.persist(this.document.tasks, this.document.pending.concat(changes));
    return changes.length;
  }

  bulkMoveToList(ids: string[], listId: string): number {
    const selected = new Set<string>(ids);
    if (!ids.length || selected.size !== ids.length || !this.lists.some((list: TodoList) => list.id === listId)) { return 0; }
    const rows = this.visible().filter((task: Todo) => selected.has(task.id) && task.listId !== listId);
    if (rows.length !== ids.length) { return 0; }
    const time = new Date().toISOString();
    const changes = rows.map((task: Todo): PendingChange => ({
      kind: 'edit', taskId: task.id, time: time, fields: { listId: listId }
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

  canApplyDelta(snapshot: Snapshot): boolean {
    if (!snapshot.delta) { return true; }
    if (snapshot.baseRevision !== this.revision || this.revision < 0 || !Number.isSafeInteger(snapshot.revision) ||
      snapshot.revision < this.revision || !Array.isArray(snapshot.tasks) || !Array.isArray(snapshot.removedTaskIds)) { return false; }
    const changed = new Set<string>();
    for (const row of snapshot.tasks) {
      if (!row || typeof row.id !== 'string' || changed.has(row.id)) { return false; }
      changed.add(row.id);
    }
    for (const id of snapshot.removedTaskIds) {
      if (typeof id !== 'string' || changed.has(id)) { return false; }
      changed.add(id);
    }
    return true;
  }

  accept(snapshot: Snapshot, confirmed?: PendingChange): void {
    if (!this.canApplyDelta(snapshot)) { throw new Error('Incremental snapshot base mismatch'); }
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
    let tasks = snapshot.tasks;
    if (snapshot.delta) {
      const rows = new Map<string, Todo>();
      this.document.tasks.forEach((task: Todo) => { rows.set(task.id, task); });
      (snapshot.removedTaskIds ?? []).forEach((id: string) => { rows.delete(id); });
      snapshot.tasks.forEach((task: Todo) => { rows.set(task.id, task); });
      tasks = Array.from(rows.values());
    }
    const live = new Set<string>(tasks.map((task: Todo) => task.id));
    const removing = new Set<string>(pending.filter((change: PendingChange) => change.kind === 'remove')
      .map((change: PendingChange) => change.taskId));
    const deleted = this.retainDeleted(Date.now()).filter((entry: DeletedTask) =>
      !live.has(entry.task.id) || removing.has(entry.task.id));
    // Unchanged delta needs no rewrite of the task file. Only the successful check time changes in memory.
    if (snapshot.delta && snapshot.revision === this.revision && snapshot.tasks.length === 0 &&
      (snapshot.removedTaskIds ?? []).length === 0 && !confirmed &&
      snapshot.archiveSupported === this.document.archiveSupported &&
      snapshot.incrementalSupported === this.document.incrementalSupported &&
      snapshot.tagsSupported === this.document.tagsSupported &&
      snapshot.repeatWorkdaysSupported === this.document.repeatWorkdaysSupported &&
      JSON.stringify(snapshot.lists ?? this.document.lists) === JSON.stringify(this.document.lists)) {
      this.document.lastSyncAt = new Date().toISOString();
      return;
    }
    this.persist(tasks, pending, new Date().toISOString(), snapshot.revision, snapshot.lists ?? this.document.lists,
      deleted, undefined, undefined, undefined, snapshot.tagsSupported === true, snapshot.repeatWorkdaysSupported === true,
      snapshot.archiveSupported === true, snapshot.incrementalSupported === true);
  }

  visible(preview?: PendingChange, previews: PendingChange[] = []): Todo[] {
    if (!preview && previews.length === 0 && this.projectedDocument === this.document) {
      return this.projectedRows.slice();
    }
    const rows = Array.from(this.projectTasks(preview, previews).values()).sort((first: Todo, second: Todo) =>
      Date.parse(second.createdAt) - Date.parse(first.createdAt));
    if (!preview && previews.length === 0) {
      this.projectedDocument = this.document;
      this.projectedRows = rows;
      return rows.slice();
    }
    return rows;
  }

  private projectTasks(preview?: PendingChange, previews: PendingChange[] = [], onlyId: string = ''): Map<string, Todo> {
    const tasks = new Map<string, Todo>();
    if (onlyId) {
      const task = this.document.tasks.find((row: Todo) => row.id === onlyId);
      if (task) { tasks.set(task.id, task); }
    } else {
      for (const task of this.document.tasks) { tasks.set(task.id, task); }
    }
    const rejectedLists = new Set<string>();
    for (const change of (preview ? this.document.pending.concat(preview, previews) : this.document.pending.concat(previews))) {
      if (change.kind === 'list-add' && change.rejectionStatus !== undefined) { rejectedLists.add(change.taskId); }
      if (change.kind === 'list-add' || change.kind === 'list-rename') { continue; }
      if (change.kind === 'list-remove') {
        if (change.rejectionStatus === undefined && !rejectedLists.has(change.taskId)) {
          for (const row of tasks.values()) {
            if (row.listId === change.taskId) {
              tasks.set(row.id, { id: row.id, title: row.title, notes: row.notes, priority: row.priority,
                dueDate: row.dueDate, createdAt: row.createdAt, updatedAt: change.time, completedAt: row.completedAt,
                listId: null, repeat: row.repeat, repeatAnchor: row.repeatAnchor, repeatWorkdays: row.repeatWorkdays, tags: row.tags, archivedAt: row.archivedAt });
            }
          }
        }
        continue;
      }
      if (change.kind === 'import') {
        (change.imported ?? []).forEach((task: Todo) => {
          if ((!onlyId || task.id === onlyId) && !tasks.has(task.id)) { tasks.set(task.id, task); }
        });
        continue;
      }
      if (onlyId && change.taskId !== onlyId) { continue; }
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
          priority: fields.priority ?? 0, listId: fields.listId ?? null, repeat: fields.repeat ?? 'none', repeatWorkdays: fields.repeat === 'daily' && fields.repeatWorkdays === true ? true : undefined, repeatAnchor: fields.repeat === 'monthly' ? fields.repeatAnchor : undefined, tags: fields.tags
        });
      } else if (original && change.kind !== 'add') {
        const completedAt = change.kind === 'complete'
          ? change.completed ? original.completedAt ?? change.time : null
          : original.completedAt;
        tasks.set(original.id, {
          id: original.id, createdAt: original.createdAt, updatedAt: change.time, completedAt: completedAt,
          archivedAt: !completedAt ? (original.archivedAt === undefined ? undefined : null) : fields.archived === undefined || change.rejectionStatus !== undefined ? original.archivedAt : fields.archived ? original.archivedAt ?? change.time : null,
          title: fields.title ?? original.title, notes: fields.notes ?? original.notes,
          dueDate: fields.dueDate === undefined ? original.dueDate : fields.dueDate,
          priority: fields.priority ?? original.priority,
          listId: fields.listId === undefined ? original.listId : fields.listId,
          repeat: fields.repeat ?? original.repeat,
          repeatAnchor: (fields.repeat ?? original.repeat) === 'monthly' ? fields.repeatAnchor ?? ((fields.dueDate === undefined || fields.dueDate === original.dueDate) ? original.repeatAnchor : undefined) : undefined,
          repeatWorkdays: (fields.repeat ?? original.repeat) === 'daily' && (fields.dueDate === undefined ? original.dueDate : fields.dueDate) ? fields.repeatWorkdays ?? original.repeatWorkdays : undefined, tags: fields.tags === undefined ? original.tags : fields.tags
        });
      }
    }
    return tasks;
  }

  private persist(tasks: Todo[], pending: PendingChange[], lastSyncAt: string = this.lastSyncAt,
    revision: number = this.revision, lists: TodoList[] | undefined = this.document.lists,
    deleted: DeletedTask[] = this.retainDeleted(Date.now()), backupReceipt: BackupReceiptEntry[] | undefined = this.document.backupReceipt,
    backupHistory: BackupBatch[] | undefined = this.document.backupHistory, templates: TaskTemplate[] | undefined = this.document.templates,
    tagsSupported: boolean | undefined = this.document.tagsSupported,
    repeatWorkdaysSupported: boolean | undefined = this.document.repeatWorkdaysSupported,
    archiveSupported: boolean | undefined = this.document.archiveSupported,
    incrementalSupported: boolean | undefined = this.document.incrementalSupported): void {
    if (this.localWrite) { throw new Error('本机正在保存，请稍后再试。'); }
    const document: TaskDocument = { version: 1, tasks: tasks, pending: pending, lastSyncAt: lastSyncAt,
      lists: lists, revision: revision >= 0 ? revision : undefined, deleted: deleted.length ? deleted : undefined,
      backupReceipt: backupReceipt, backupHistory: backupHistory, templates: templates, tagsSupported: tagsSupported, repeatWorkdaysSupported: repeatWorkdaysSupported,
      archiveSupported: archiveSupported, incrementalSupported: incrementalSupported };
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
