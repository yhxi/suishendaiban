import { Cloud, CloudHttpError, Snapshot, SyncState } from './Cloud';
import { PendingChange, TaskStore } from './TaskStore';

export class SyncEngine {
  private static apply(cloud: Cloud, change: PendingChange, since?: number): Promise<Snapshot> {
    switch (change.kind) {
      case 'add': return cloud.add(change.taskId, change.fields, since);
      case 'edit': return cloud.edit(change.taskId, change.fields, change.base, since);
      case 'complete': return cloud.toggle(change.taskId, !!change.completed, since);
      case 'remove': return cloud.remove(change.taskId, since);
      case 'restore': return cloud.restore(change.taskId, since);
      case 'list-add': return cloud.saveList(change.taskId, change.fields.title ?? '', true, since);
      case 'list-rename': return cloud.saveList(change.taskId, change.fields.title ?? '', false, since);
      case 'list-remove': return cloud.removeList(change.taskId, since);
      case 'import': return cloud.merge(change.imported ?? [], since);
    }
    throw new Error('Unknown pending operation');
  }

  static async run(cloud: Cloud, store: TaskStore, current: () => boolean,
    changed: (state: SyncState | null) => void, confirmed?: (change: PendingChange) => void): Promise<void> {
    for (let pass = 0; pass < 3 && current(); pass++) {
      await store.waitForLocalWrite();
      let change = store.next();
      while (change && current()) {
        let snapshot: Snapshot;
        try {
          snapshot = await SyncEngine.apply(cloud, change, store.deltaBase);
          if (snapshot.delta && !store.canApplyDelta(snapshot)) { snapshot = await cloud.tasks(); }
        } catch (error) {
          if (!current()) { return; }
          if (!(error instanceof CloudHttpError) || !error.reportedByService ||
            ![400, 404, 409, 413, 422].includes(error.status)) {
            const failure = error as Error;
            throw failure instanceof Error ? failure : new Error('Sync request failed');
          }
          await store.waitForLocalWrite();
          if (!current()) { return; }
          store.reject(change, error.status, error.field, error.conflicts);
          changed(null);
          change = store.next();
          continue;
        }
        if (!current()) { return; }
        await store.waitForLocalWrite();
        if (!current()) { return; }
        store.accept(snapshot, change);
        confirmed?.(change);
        changed(null);
        change = store.next();
      }
      if (!current()) { return; }
      let snapshot = await cloud.tasks(store.deltaBase);
      if (snapshot.delta && !store.canApplyDelta(snapshot)) { snapshot = await cloud.tasks(); }
      if (!current()) { return; }
      await store.waitForLocalWrite();
      if (!current()) { return; }
      store.accept(snapshot);
      changed(snapshot);
      const ack = await cloud.seen(snapshot.revision);
      if (!current()) { return; }
      if (ack.revision === store.revision && ack.harmony?.revision === store.revision) {
        changed(ack);
        if (!store.next()) { return; }
      } else {
        // A different revision may reflect another client's writes, not this device's data.
        changed(null);
      }
    }
  }
}
