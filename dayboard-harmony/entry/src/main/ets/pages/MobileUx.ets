import { TaskFields, Todo } from '../sync/Cloud';

export type SyncNotice = 'quiet' | 'loading' | 'pending' | 'offline' | 'failed' | 'signin';

export function syncNotice(loginRequired: boolean, failed: number, pending: number, error: string,
  ready: boolean, confirmedOnce: boolean): SyncNotice {
  if (loginRequired) { return 'signin'; }
  if (failed > 0) { return 'failed'; }
  if (pending > 0) { return 'pending'; }
  if (error) { return 'offline'; }
  if (!ready || !confirmedOnce) { return 'loading'; }
  return 'quiet';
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
    listId: task.listId ?? null, repeat: 'none' };
}
