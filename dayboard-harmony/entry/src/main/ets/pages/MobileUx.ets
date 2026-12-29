import { TaskFields, Todo } from '../sync/Cloud';

export type SyncNotice = 'quiet' | 'loading' | 'pending' | 'offline' | 'failed' | 'signin';

export interface SyncProblem {
  summary: string;
  diagnostic: string;
}

export function describeSyncProblem(message: string, code: number): SyncProblem {
  if (code === 1007900028) { return { summary: '云端请求超时', diagnostic: code.toString() }; }
  if (message?.startsWith('云端请求过于频繁')) {
    return { summary: '同步请求过于频繁', diagnostic: 'HTTP 429' };
  }
  if (/^HTTP \d{3}$/.test(message)) {
    return { summary: message.startsWith('HTTP 5') ? '云端服务暂时不可用' : '云端未接受本次同步请求', diagnostic: message };
  }
  return { summary: '这次同步没有得到云端确认', diagnostic: Number.isInteger(code) ? code.toString() : '' };
}

export function syncNotice(loginRequired: boolean, failed: number, pending: number, error: string,
  ready: boolean, confirmedOnce: boolean): SyncNotice {
  if (loginRequired) { return 'signin'; }
  if (failed > 0) { return 'failed'; }
  if (pending > 0) { return 'pending'; }
  if (error) { return 'offline'; }
  if (!ready || !confirmedOnce) { return 'loading'; }
  return 'quiet';
}

// Routine sync progress belongs in settings; only actionable errors interrupt the main page.
export function showMainSyncWarning(loginRequired: boolean, failed: number, error: string): boolean {
  return loginRequired || failed > 0 || !!error;
}

export function syncFailureAdvice(status: number): string {
  switch (status) {
    case 404: return '云端找不到这条待办。先下拉刷新；如云端已删除，可把本机内容复制成新待办。';
    case 409: return '云端暂不接受这项修改。先刷新核对清单或待办状态，再重试。';
    case 413: return '这项内容超出云端大小限制。若本机还显示该待办，可长按复制，缩短后另存为新待办。';
    default: return '云端未接受原操作。若本机还显示该待办，可长按复制并检查内容后另存。';
  }
}

export function copyTaskDraft(task: Todo): TaskFields {
  // Copy content, not identity, completion history, local reminder or recurring chain.
  return { title: task.title, notes: task.notes, priority: task.priority, dueDate: task.dueDate,
    listId: task.listId ?? null, repeat: 'none', tags: task.tags };
}
