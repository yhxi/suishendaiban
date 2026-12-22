// Run: node tests/task-templates.cjs <SDK typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const ts = require(path.resolve(process.argv[2]));
const sourceRoot = path.resolve(__dirname, '../entry/src/main/ets');
const files = new Map();
let commits = 0;
let failRename = false;
const modules = new Map([
  ['@kit.ArkTS', { util: { generateRandomUUID: randomUUID,
    TextEncoder: class { encodeInto(value) { return new TextEncoder().encode(value); } } } }],
  ['@kit.CoreFileKit', { fileIo: {
    accessSync: file => files.has(file), readTextSync: file => files.get(file), openSync: file => ({ fd: file }),
    writeSync: (file, bytes) => { files.set(file, Buffer.from(bytes).toString()); return bytes.byteLength; },
    fsyncSync: () => {}, closeSync: () => {},
    renameSync: (source, dest) => {
      if (failRename) throw new Error('write failed');
      commits++;
      files.set(dest, files.get(source));
      files.delete(source);
    },
    OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 }
  } }]
]);

function load(name) {
  if (modules.has(name)) return modules.get(name);
  const filename = path.join(sourceRoot, name + '.ets');
  const compiled = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  const exports = {};
  modules.set(name, exports);
  new Function('require', 'exports', compiled)(id => load(id.startsWith('.')
    ? path.posix.normalize(path.posix.join(path.posix.dirname(name), id)) : id), exports);
  return exports;
}

const { BUILT_IN_TASK_TEMPLATES } = load('sync/TaskTemplates');
const { TaskStore } = load('sync/TaskStore');
const windows = fs.readFileSync(path.resolve(__dirname, '../../dayboard-windows/TaskTemplates.ps1'), 'utf8')
  .split('function Get-TaskTemplatePath')[0];
const windowsTemplates = [...windows.matchAll(/name = '([^']+)'\s+entries = @\(([\s\S]*?)\r?\n\s*\)/g)]
  .map(([, name, body]) => ({ name, titles: [...body.matchAll(/title = '([^']+)'/g)].map(match => match[1]) }));
assert.equal(windowsTemplates.length, 10);
assert.equal(new Set(BUILT_IN_TASK_TEMPLATES.map(template => template.id)).size, 10);
assert.deepEqual(BUILT_IN_TASK_TEMPLATES.map(template => ({
  name: template.name, titles: template.entries.map(entry => entry.title)
})), windowsTemplates);

const account = '00000000-0000-0000-0000-000000000001';
const other = '00000000-0000-0000-0000-000000000002';
const store = new TaskStore('/mock', account);
const source = {
  id: 'existing', title: '核对预算', notes: '带上报销单', priority: 2, listId: 'old-list',
  dueDate: '2026-12-20', repeat: 'weekly', createdAt: '2026-12-01T00:00:00Z',
  updatedAt: '2026-12-01T00:00:00Z', completedAt: '2026-12-21T00:00:00Z'
};
const second = { ...source, id: 'second', title: '整理资料', notes: '', priority: 0, completedAt: null };
const snapshot = { revision: 1, tasks: [source, second], windows: null, harmony: null };
store.accept(snapshot);
assert.equal(store.taskTemplates().length, 10);
assert.throws(() => store.saveTaskTemplate('会议准备', ['existing']), /同名/);
assert.throws(() => store.saveTaskTemplate('故障', ['unknown']), /发生变化/);
assert.throws(() => store.saveTaskTemplate('重复项', ['existing', 'existing']), /请选择/);
const writes = commits;
failRename = true;
assert.throws(() => store.saveTaskTemplate('写入失败', ['existing']), /write failed/);
assert.equal(store.taskTemplates().length, 10);
assert.equal(commits, writes);
failRename = false;
const id = store.saveTaskTemplate('我的模板', ['existing', 'second']);
assert.equal(commits, writes + 1);
assert.equal(store.pendingCount, 0);
store.accept({ ...snapshot, revision: 2 });
let reopened = new TaskStore('/mock', account);
assert.equal(new TaskStore('/mock', other).taskTemplates().length, 10);
const custom = reopened.taskTemplates().find(template => template.id === id);
assert.equal(custom.name, '我的模板');
assert.deepEqual(custom.entries[0], { title: '核对预算', notes: '带上报销单', priority: 2 });
assert.throws(() => reopened.addFromTemplate(id, '2026-02-30'), /到期日/);
assert.equal(reopened.pendingCount, 0);
const beforeApply = commits;
assert.equal(reopened.addFromTemplate(id, '2026-12-30'), 2);
assert.equal(commits, beforeApply + 1);
reopened = new TaskStore('/mock', account);
assert.equal(reopened.pendingCount, 2);
assert.equal(reopened.next().kind, 'add');
assert.ok(!['existing', 'second'].includes(reopened.next().taskId));
assert.deepEqual(reopened.next().fields, {
  title: '核对预算', notes: '带上报销单', priority: 2, dueDate: '2026-12-30'
});
const added = reopened.visible().filter(task => task.id !== 'existing' && task.id !== 'second');
assert.equal(added.length, 2);
assert.ok(added.every(task => task.completedAt === null && task.repeat === 'none' && task.listId === null));
assert.equal(reopened.addFromTemplate(BUILT_IN_TASK_TEMPLATES[0].id, null), 4);
assert.equal(reopened.pendingCount, 6);
assert.equal(new Set(reopened.visible().map(task => task.id)).size, 8);
console.log('PASS: all ten Windows templates match, custom templates survive sync and restart, atomic batches queue fresh additions');
