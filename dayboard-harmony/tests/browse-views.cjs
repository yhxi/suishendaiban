// Run: node tests/browse-views.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/TaskViews.ets'), 'utf8');
const compiled = ts.transpileModule(source, {compilerOptions: {module: ts.ModuleKind.CommonJS,target: ts.ScriptTarget.ES2021}}).outputText;
const m = {exports:{}};
new Function('module','exports','require',compiled)(m,m.exports,require);
const {browseCardHeight,cardDateLabel,matchingTasks,pendingFilterCount,taskDays,quickRescheduleDate} = m.exports;
const today = '2026-12-15';
const t = (id, dueDate, priority, completedAt = null) => ({id,dueDate,priority,completedAt,title:id,notes:''});
const tasks = [
  t('a',today,0), t('b',today,2,'2026-12-15T10:00:00'), t('c','2026-12-14',1),
  t('d','2026-12-16',2), t('e',null,0), t('f','2026-12-14',0,'2026-12-14T10:00:00')
];
assert.deepEqual(['全部','今天','逾期','重要'].map(key=>pendingFilterCount(tasks,key,today)),[4,1,1,2]);
assert.deepEqual(matchingTasks(tasks,'重要','',today).map(x=>x.id),['c','d']);
assert.deepEqual(matchingTasks(tasks,'紧急','',today).map(x=>x.id),['d']);
assert.deepEqual(taskDays(tasks,today).map(g=>[g.key,g.completed,g.tasks.length]),
  [['2026-12-14',1,2],[today,1,2],['2026-12-16',0,1],['~',0,1]]);
assert.equal(cardDateLabel(today,today),'今天 · 周二 · 2026年');
assert.equal(cardDateLabel('~',today),'未设到期日');
assert(browseCardHeight(0)<browseCardHeight(1) && browseCardHeight(1)<browseCardHeight(4));
assert.equal(browseCardHeight(12),browseCardHeight(5));
const named = [{...tasks[0], title:'报销', listId:'work'}, {...tasks[1], notes:'出差报销'}, ...tasks.slice(2)];
assert.deepEqual(matchingTasks(named,'全部','报销',today).map(x=>x.id),['a','b']);
assert(!matchingTasks(named,'未分类','',today).some(x=>x.id==='a'));
assert.equal(quickRescheduleDate('2026-12-27', 2), '2026-12-28');
assert.equal(quickRescheduleDate('2026-12-28', 2), '2027-01-04');
assert.equal(quickRescheduleDate('2026-12-31', 1), '2027-01-01');
assert.equal(quickRescheduleDate(today, 0), today);
console.log('Browse, completed search, uncategorized and quick reschedule passed.');
