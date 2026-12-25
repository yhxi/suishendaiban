const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createHash, randomUUID } = require('node:crypto');
const ts = require(path.resolve(process.argv[2]));
const files = new Map();
const modules = {
  '@kit.ArkTS': { util: { generateRandomUUID: randomUUID, TextEncoder: class { encodeInto(value) { return new TextEncoder().encode(value); } } } },
  '@kit.CryptoArchitectureKit': { cryptoFramework: { createMd() {
    const hash = createHash('sha256');
    return { updateSync: ({data}) => hash.update(data), digestSync: () => ({data: hash.digest()}) };
  } } },
  '@kit.CoreFileKit': { fileIo: {
    accessSync: p => files.has(p), readTextSync: p => files.get(p), openSync: p => ({fd: p}),
    writeSync: (p, bytes) => { files.set(p, Buffer.from(bytes).toString()); return bytes.byteLength; },
    fsyncSync: () => {}, closeSync: () => {}, renameSync: (a, b) => { files.set(b, files.get(a)); files.delete(a); },
    OpenMode: {CREATE:1,WRITE_ONLY:2,TRUNC:4}
  } }
};
const load = name => {
  const file = path.join(__dirname, '../entry/src/main/ets/sync', name + '.ets');
  const out = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS}
  }).outputText;
  const exports = {};
  new Function('exports', 'require', out)(exports, id => modules[id]);
  return modules['./' + name] = exports;
};
load('BulkReschedule');
const { makeBackup, planBackup } = load('TaskBackup');
const { TaskStore } = load('TaskStore');
const list = { id: '22222222-2222-4222-8222-222222222222', name: 'Work' };
const timestamp = '2026-12-16T09:10:11.0000000+00:00';
const task = {
  id: '11111111-1111-4111-8111-111111111111',
  title: 'Finish', notes: 'Details', priority: 1, tags: ['项目','工作'], dueDate: '2026-12-30', listId: list.id, repeat: 'weekly',
  createdAt: timestamp, updatedAt: timestamp, completedAt: timestamp
};
const backup = JSON.parse(JSON.stringify(makeBackup([task], [list])));
const workday = {...task,repeat:'daily',repeatWorkdays:true};
const workdayBackup = JSON.parse(JSON.stringify(makeBackup([workday],[list])));
assert.equal(workdayBackup.tasks[0].repeatWorkdays,true);
assert.equal(planBackup(workdayBackup,[],[]).tasks[0].repeatWorkdays,true);
assert.equal(planBackup(workdayBackup,[{...workday, repeatWorkdays:false}],[list]).conflicts.length,1);
assert.equal(planBackup(backup, [task], [list]).duplicates, 1);
assert.deepEqual(planBackup(backup, [{ ...task, title: 'Changed' }], [list]).conflicts, ['Finish']);
const plan = planBackup(backup, [], []);
assert.equal(plan.tasks[0].id, 'e6af5ebf-314e-429f-86a6-fc267207d23f');
assert.equal(plan.tasks[0].listId, plan.lists[0].id);
assert.deepEqual(plan.tasks[0].tags,['项目','工作']);
assert.equal(plan.tasks[0].completedAt, timestamp);
assert.equal(plan.tasks[0].repeat, 'weekly');
assert.equal(planBackup(backup, plan.tasks, plan.lists).duplicates, 1);
assert.throws(() => planBackup({ ...backup, tasks: [{ ...task, dueDate: '2026-02-30' }] }, [], []));

const account = '00000000-0000-0000-0000-000000000001';
let store = new TaskStore('/mock', account);
store.importBackup(plan.lists, plan.tasks);
store = new TaskStore('/mock', account);
assert.equal(store.visible()[0].title, task.title);
assert.equal(store.lists[0].name, list.name);
assert.equal(store.next().kind, 'list-add');
const firstBatch = store.backupBatches()[0].id;
const offlineRepeat = planBackup(backup, store.visible(), store.lists);
store.importBackup(offlineRepeat.lists, offlineRepeat.tasks, offlineRepeat.skipped);
store = new TaskStore('/mock', account);
assert.equal(store.backupBatches().length, 2);
assert.equal(store.backupReceiptRows(null)[0].status, '跳过重复');
assert.deepEqual(store.backupReceiptRows(null, firstBatch).map(row => row.status), ['待上传','待上传']);
store.reject(store.next(), 409);
assert.equal(store.next(), undefined);
assert.deepEqual(store.backupReceiptRows(null, firstBatch).map(row => row.status), ['同步失败','同步失败']);
store.retryFailed(store.failedDetails()[0]);
assert.equal(store.next().kind, 'list-add');
store.accept({ revision: 1, tasks: [], lists: plan.lists }, store.next());
assert.equal(store.next().kind, 'import');
store.accept({ revision: 2, tasks: plan.tasks, lists: plan.lists }, store.next());
assert.equal(store.pendingCount, 0);
assert.equal(store.visible().length, 1);
assert.deepEqual(store.backupReceiptRows(null, firstBatch).map(row => row.status), ['云端已接收','云端已接收']);
assert.deepEqual(store.backupReceiptRows({ revision: 2, windows: { revision: 2 } }, firstBatch).map(row => row.status),
  ['Windows 已确认','Windows 已确认']);
const repeated = planBackup(backup, store.visible(), store.lists);
store.importBackup(repeated.lists,repeated.tasks,repeated.skipped);
store = new TaskStore('/mock', account);
assert.equal(store.backupReceiptRows(null)[0].status,'跳过重复');
assert.equal(store.pendingCount,0);

const id = task.id;
store.enqueue({ kind: 'add', taskId: id, time: timestamp, fields: { title: 'Pending' } });
store.reject(store.next(), 400);
store.enqueue({ kind: 'edit', taskId: id, time: timestamp, fields: { title: 'Older local edit', priority: 1 } });
store.enqueue({ kind: 'add', taskId: 'independent', time: timestamp, fields: { title: 'Other' } });
store.reject(store.next(), 422);
store.retryFailed(store.failedDetails()[0], { title: 'Fixed', priority: 2, listId: null });
assert.equal(store.visible().find(row => row.id === id).title, 'Fixed');
assert.equal(store.pendingCount, 2);
assert.equal(store.failedDetails()[0].taskId, 'independent');
const repair = new TaskStore('/mock2', account);
repair.accept({revision:0,tasks:[],lists:[]});
repair.enqueue({kind:'add',taskId:id,time:timestamp,fields:{title:'Keep title',listId:list.id}});
repair.reject(repair.next(),409,'missing-list');
const missing = repair.failedDetails()[0];
assert.equal(missing.field,'missing-list');
assert.equal(missing.missingList,true);
repair.retryWithoutList(missing);
assert.equal(repair.next().fields.listId,null);
assert.equal(repair.next().fields.title,'Keep title');
const conflicts = new TaskStore('/mock3', account);
conflicts.accept({revision:1,tasks:[task],lists:[list]});
conflicts.enqueue({kind:'edit',taskId:id,time:timestamp,fields:{dueDate:null,notes:'local',title:'New title'}});
assert.deepEqual(conflicts.next().base,{ dueDate:'2026-12-30',notes:'Details' });
conflicts.reject(conflicts.next(),409,'',{ dueDate:'2026-12-29',notes:'remote' });
conflicts.retryFailed();
assert.equal(conflicts.next(),undefined);
conflicts.resolveConflict(conflicts.failedDetails()[0],false);
assert.equal(conflicts.next().fields.title,'New title');
assert.equal(conflicts.next().fields.notes,'remote');
assert.equal(conflicts.next().fields.dueDate,'2026-12-29');
assert.equal(conflicts.next().base.notes,'remote');
console.log('PASS: cross-platform backup, safe preview, partial failure isolation, recovery queue and targeted retry.');

const archivedTask={...task,completedAt:timestamp,archivedAt:timestamp,repeat:'monthly',repeatAnchor:31};
const archivedBackup=makeBackup([archivedTask],[list]);
assert.equal(archivedBackup.tasks[0].archivedAt,timestamp);
assert.equal(archivedBackup.tasks[0].repeatAnchor,31);
const archivePlan=planBackup(archivedBackup,[],[]);
assert.equal(archivePlan.tasks[0].archivedAt,timestamp);
assert.equal(archivePlan.tasks[0].repeatAnchor,31);
assert.equal(planBackup(archivedBackup,[{...archivedTask,archivedAt:null}],[list]).duplicates,0);
assert.throws(()=>planBackup(makeBackup([{...archivedTask,completedAt:null}],[list]),[],[]),/无效/);
console.log('PASS: archived history and monthly anchor survive export/import; invalid archive rejected.');
