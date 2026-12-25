import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { CalendarCoverage, CalendarDelivery, CalendarSnapshot, SharedCalendarEvent } from './CalendarEvents';
import { rcp } from '@kit.RemoteCommunicationKit';

export type RepeatRule = 'none' | 'daily' | 'weekly' | 'monthly';
export interface TodoList {
  id: string;
  name: string;
}
interface ListMutation {
  id?: string;
  name: string;
}
export interface Todo {
  repeatAnchor?: number;
  archivedAt?: string | null;
  listId?: string | null;
  repeat?: RepeatRule;
  repeatWorkdays?: boolean;
  tags?: string[];
  id: string;
  title: string;
  dueDate: string | null;
  completedAt: string | null;
  createdAt: string;
  updatedAt: string;
  notes: string;
  priority: number;
}

export interface Acknowledgement {
  revision: number;
  checkedAt: string;
}

export interface SyncState {
  revision: number;
  windows: Acknowledgement | null;
  harmony: Acknowledgement | null;
}

export interface Snapshot extends SyncState {
  tasks: Todo[];
  lists?: TodoList[];
  tagsSupported?: boolean;
  repeatWorkdaysSupported?: boolean;
  archiveSupported?: boolean;
  incrementalSupported?: boolean;
  delta?: boolean;
  baseRevision?: number;
  removedTaskIds?: string[];
}

export interface TaskFields {
  archived?: boolean;
  repeatAnchor?: number;
  listId?: string | null;
  repeat?: RepeatRule;
  repeatWorkdays?: boolean;
  tags?: string[];
  title?: string;
  dueDate?: string | null;
  notes?: string;
  priority?: number;
}

interface CalendarUpload {
  window?: CalendarCoverage;
  events: SharedCalendarEvent[];
}

interface NewTodo extends TaskFields {
  id: string;
}

interface SetCompleted {
  completed: boolean;
}

interface Seen {
  revision: number;
}

const BASE_URL: string = 'https://todo.20350720.xyz';
const SESSION_ALIAS: string = 'suishen-account-session-v1';

export interface AccountSession {
  accountId: string;
  username: string;
  token: string;
}

interface Credentials {
  username: string;
  password: string;
}

export const LOGIN_REQUIRED: string = '登录已失效，请重新登录。';

function sessionQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(SESSION_ALIAS));
  return query;
}

export async function loadSession(): Promise<AccountSession | null> {
  const query = sessionQuery();
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  try {
    const records = await asset.query(query);
    const raw = records[0]?.get(asset.Tag.SECRET) as Uint8Array | undefined;
    if (!raw) {
      return null;
    }
    return JSON.parse(util.TextDecoder.create('utf-8').decodeWithStream(raw, { stream: false })) as AccountSession;
  } catch (_) {
    return null;
  }
}

export async function saveSession(session: AccountSession): Promise<void> {
  const attributes = sessionQuery();
  attributes.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(JSON.stringify(session)));
  attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
  await asset.add(attributes);
}

export async function clearSession(): Promise<void> {
  await asset.remove(sessionQuery());
}

export interface EditBasis {
  dueDate?: string | null;
  notes?: string;
}

interface EditRequest extends TaskFields {
  base?: EditBasis;
}

interface RejectionBody {
  message?: string;
  field?: string;
  conflicts?: EditBasis;
}

function rejectionDetails(body: string | null | undefined): RejectionBody {
  if (!body) { return {}; }
  try {
    const value = JSON.parse(body) as RejectionBody;
    if (typeof value?.message !== 'string') { return {}; }
    const conflicts = value.conflicts;
    return { message: value.message, field: typeof value.field === 'string' ? value.field : undefined, conflicts: conflicts &&
      (conflicts.dueDate === null || typeof conflicts.dueDate === 'string' || typeof conflicts.notes === 'string') ?
      { dueDate: conflicts.dueDate, notes: conflicts.notes } : undefined };
  } catch (_) {
    return {};
  }
}

export function rejectionField(message: string): string {
  if (/清单(?:已删除|不存在)/.test(message)) { return 'missing-list'; }
  if (/标题/.test(message)) { return 'title'; }
  if (/备注/.test(message)) { return 'notes'; }
  if (/到期|设置日期/.test(message)) { return 'dueDate'; }
  if (/优先级/.test(message)) { return 'priority'; }
  if (/重复频率/.test(message)) { return 'repeat'; }
  if (/清单名称/.test(message)) { return 'listId'; }
  return '';
}

export class CloudHttpError extends Error {
  readonly status: number;
  readonly reportedByService: boolean;

  readonly field: string;
  readonly conflicts?: EditBasis;

  constructor(status: number, reportedByService: boolean, field: string = '', conflicts?: EditBasis) {
    super('HTTP ' + status.toString());
    this.status = status;
    this.reportedByService = reportedByService;
    this.field = field;
    this.conflicts = conflicts;
  }
}

export class Cloud {
  private token: string;

  constructor(token: string = '') {
    this.token = token;
  }

  private async request(method: string, path: string, body?: string): Promise<string> {
    const headers: rcp.RequestHeaders = {
      'Content-Type': 'application/json; charset=utf-8',
      'X-Device-Kind': 'harmony'
    };
    if (this.token) {
      headers['Authorization'] = 'Bearer ' + this.token;
    }
    const session = rcp.createSession({
      requestConfiguration: { transfer: { autoRedirect: false, timeout: { connectMs: 5000, transferMs: 7000 } } }
    });
    try {
      const bytes = body === undefined ? undefined : new util.TextEncoder().encodeInto(body).buffer;
      const response = await session.fetch(new rcp.Request(BASE_URL + path, method, headers, bytes));
      if (response.statusCode === 401 && this.token) {
        throw new Error(LOGIN_REQUIRED);
      }
      if ((response.statusCode === 401 || response.statusCode === 404) && !this.token) {
        throw new Error('账号登录失败，请检查用户名和密码，或确认同步服务已升级。');
      }
      if (response.statusCode === 409 && !this.token) {
        throw new Error('这个用户名已注册，请直接登录。');
      }
      if (response.statusCode === 429) {
        throw new Error(this.token ? '云端请求过于频繁，将自动重试' : '登录请求过于频繁，请稍后再试。');
      }
      const json = response.toString();
      if (response.statusCode !== 200 || !json) {
        const reason = rejectionDetails(json);
        throw new CloudHttpError(response.statusCode, !!reason.message, reason.field ?? rejectionField(reason.message ?? ''),
          response.statusCode === 409 ? reason.conflicts : undefined);
      }
      return json;
    } finally {
      session.close();
    }
  }

  async signIn(username: string, password: string, register: boolean): Promise<AccountSession> {
    const body: Credentials = { username: username, password: password };
    const path = register ? '/v1/auth/register' : '/v1/auth/login';
    const session = JSON.parse(await this.request('POST', path, JSON.stringify(body))) as AccountSession;
    if (!session.accountId || !session.username || !/^[A-Za-z0-9_-]{43}$/.test(session.token)) {
      throw new Error('服务器未返回有效的账号会话。');
    }
    return session;
  }

  async signOut(): Promise<void> {
    await this.request('POST', '/v1/auth/logout');
  }

  private taskPath(path: string, since?: number): string {
    return since !== undefined && Number.isSafeInteger(since) && since >= 0 ?
      path + '?since=' + since.toString() : path;
  }

  async tasks(since?: number): Promise<Snapshot> {
    return JSON.parse(await this.request('GET', this.taskPath('/v1/tasks', since))) as Snapshot;
  }

  async add(id: string, fields: TaskFields, since?: number): Promise<Snapshot> {
    const body: NewTodo = {
      id: id, title: fields.title, dueDate: fields.dueDate, notes: fields.notes, priority: fields.priority,
      listId: fields.listId, repeat: fields.repeat, repeatWorkdays: fields.repeatWorkdays, repeatAnchor: fields.repeatAnchor, tags: fields.tags
    };
    return JSON.parse(await this.request('POST', this.taskPath('/v1/tasks', since), JSON.stringify(body))) as Snapshot;
  }

  async edit(id: string, changes: TaskFields, base?: EditBasis, since?: number): Promise<Snapshot> {
    const body: EditRequest = { title: changes.title, notes: changes.notes, dueDate: changes.dueDate,
      listId: changes.listId, repeat: changes.repeat, repeatWorkdays: changes.repeatWorkdays, priority: changes.priority, tags: changes.tags, archived: changes.archived, repeatAnchor: changes.repeatAnchor, base: base };
    return JSON.parse(await this.request('PATCH', this.taskPath('/v1/tasks/' + encodeURIComponent(id), since), JSON.stringify(body))) as Snapshot;
  }

  async toggle(id: string, completed: boolean, since?: number): Promise<Snapshot> {
    const body: SetCompleted = { completed: completed };
    return JSON.parse(await this.request('PATCH', this.taskPath('/v1/tasks/' + encodeURIComponent(id), since), JSON.stringify(body))) as Snapshot;
  }

  async remove(id: string, since?: number): Promise<Snapshot> {
    return JSON.parse(await this.request('DELETE', this.taskPath('/v1/tasks/' + encodeURIComponent(id), since))) as Snapshot;
  }

  async merge(tasks: Todo[], since?: number): Promise<Snapshot> {
    return JSON.parse(await this.request('POST', this.taskPath('/v1/tasks/merge', since), JSON.stringify({ tasks: tasks }))) as Snapshot;
  }

  async restore(id: string, since?: number): Promise<Snapshot> {
    return JSON.parse(await this.request('POST', this.taskPath('/v1/tasks/' + encodeURIComponent(id) + '/restore', since))) as Snapshot;
  }

  async saveList(id: string, name: string, creating: boolean, since?: number): Promise<Snapshot> {
    const body: ListMutation = creating ? { id: id, name: name } : { name: name };
    const path = creating ? '/v1/lists' : '/v1/lists/' + encodeURIComponent(id);
    return JSON.parse(await this.request(creating ? 'POST' : 'PATCH', this.taskPath(path, since), JSON.stringify(body))) as Snapshot;
  }

  async removeList(id: string, since?: number): Promise<Snapshot> {
    return JSON.parse(await this.request('DELETE', this.taskPath('/v1/lists/' + encodeURIComponent(id), since))) as Snapshot;
  }

  async calendarDelivery(): Promise<CalendarDelivery> {
    return JSON.parse(await this.request('GET', '/v1/calendar-events/status')) as CalendarDelivery;
  }

  async calendarEvents(): Promise<CalendarSnapshot> {
    return JSON.parse(await this.request('GET', '/v1/calendar-events')) as CalendarSnapshot;
  }

  async putCalendarEvents(events: SharedCalendarEvent[], window?: CalendarCoverage): Promise<CalendarSnapshot> {
    const body: CalendarUpload = { events: events, window: window };
    const json = JSON.stringify(body);
    if (new util.TextEncoder().encodeInto(json).byteLength > 1024 * 1024) {
      throw new Error('本次日程数据超过上传大小，未覆盖上次记录。');
    }
    return JSON.parse(await this.request('PATCH', '/v1/calendar-events', json)) as CalendarSnapshot;
  }

  async clearCalendarEvents(): Promise<CalendarSnapshot> {
    return JSON.parse(await this.request('DELETE', '/v1/calendar-events')) as CalendarSnapshot;
  }

  async seen(revision: number): Promise<SyncState> {
    const body: Seen = { revision: revision };
    return JSON.parse(await this.request('POST', '/v1/sync/ack', JSON.stringify(body))) as SyncState;
  }
}
