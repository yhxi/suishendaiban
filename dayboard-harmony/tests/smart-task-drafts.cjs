// Run: node tests/smart-task-drafts.cjs <SDK typescript.js>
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

const { organizeTaskDrafts } = load('pages/SmartTaskDrafts');
const { TaskStore } = load('sync/TaskStore');
const today = new Date(2026, 11, 21, 10);
const drafts = organizeTaskDrafts('明天下午三点给小林发报价，周五之前把合同再过一遍', today);
assert.deepEqual(drafts, [
  { title: '给小林发报价', dueDate: '2026-12-22', notes: '时间：15:00', priority: 0, reminderTime:'15:00' },
  { title: '把合同再过一遍', dueDate: '2026-12-25', notes: '', priority: 0 }
]);
assert.deepEqual(organizeTaskDrafts('给客户回电话，明天下午三点半', today), [
  { title: '给客户回电话', dueDate: '2026-12-22', notes: '时间：15:30', priority: 0, reminderTime:'15:30' }
]);
assert.deepEqual(organizeTaskDrafts('十二月二十四号核对账单，优先级：重要，备注：带合同；买牛奶', today), [
  { title: '核对账单', dueDate: '2026-12-24', notes: '带合同', priority: 1 },
  { title: '买牛奶', dueDate: null, notes: '', priority: 0 }
]);
assert.equal(organizeTaskDrafts('下周一发报价', today)[0].dueDate, '2026-12-28');
assert.equal(organizeTaskDrafts('2026-02-30联系客户', today)[0].dueDate, null);
assert.equal(organizeTaskDrafts('检查报价', today)[0].dueDate, null);
assert.deepEqual(organizeTaskDrafts(' ；\n', today), []);
assert.deepEqual(organizeTaskDrafts('明天给小林发报价；买牛奶', today, {
  dueDate: '2026-12-24', notes: '检查新版报价', priority: 2
}), [
  { title: '给小林发报价', dueDate: '2026-12-22', notes: '检查新版报价', priority: 2 },
  { title: '买牛奶', dueDate: '2026-12-24', notes: '', priority: 0 }
]);

const account = '00000000-0000-0000-0000-000000000001';
const store = new TaskStore('/mock', account);
assert.equal(store.pendingCount, 0);
assert.equal(commits, 0);
failRename = true;
assert.throws(() => store.addTasks(drafts), /write failed/);
assert.equal(store.pendingCount, 0);
assert.deepEqual(store.visible(), []);
failRename = false;
store.addTasks(drafts);
assert.equal(commits, 1);
const reloaded = new TaskStore('/mock', account);
assert.equal(reloaded.pendingCount, 2);
assert.equal(reloaded.next().kind, 'add');
assert.deepEqual(reloaded.visible().map(({ title, dueDate, notes, priority }) => ({ title, dueDate, notes, priority })), drafts.map(({reminderTime,...task})=>task));
assert.deepEqual(organizeTaskDrafts('明天下午3点开会',today)[0], {title:'开会',dueDate:'2026-12-22',notes:'时间：15:00',priority:0,reminderTime:'15:00'});
assert.equal(organizeTaskDrafts('今天上午8点开会',today)[0].reminderTime,undefined);
assert.equal(organizeTaskDrafts('明天3点开会',today)[0].reminderTime,undefined);
assert.equal(organizeTaskDrafts('下午3点开会',today)[0].dueDate,'2026-12-21');
assert.equal(new Set(reloaded.visible().map(task => task.id)).size, 2);
console.log('PASS: spoken-date drafts, editable fields, empty/invalid dates, atomic confirmation and queue recovery');
