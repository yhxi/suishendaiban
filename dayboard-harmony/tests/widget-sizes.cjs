const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const storage = new Map();
const updates = new Map();
const modules = {
  '@kit.AbilityKit': {},
  '@kit.FormKit': {
    FormExtensionAbility: class { context = {filesDir:'/mock'}; },
    formProvider: { updateForm: async (id,value) => updates.set(id,value) },
    formBindingData: { createFormBindingData: value => value }
  },
  '@kit.CoreFileKit': { fileIo: {
    mkdirSync() {}, accessSync: p => storage.has(p), readTextSync(p) { if (!storage.has(p)) throw Error('not found'); return storage.get(p); },
    openSync(p) { storage.set(p,''); return {fd:p}; }, writeSync(p,v) { storage.set(p,v); }, closeSync() {},
    renameSync(a,b) { storage.set(b,storage.get(a)); storage.delete(a); },
    unlinkSync(p) { storage.delete(p); },
    listFileSync: p => [...storage.keys()].filter(k=>k.startsWith(p+'/')).map(k=>k.slice(p.length+1)),
    OpenMode: {CREATE:1,WRITE_ONLY:2,TRUNC:4}
  } }
};
const base = path.join(__dirname,'../entry/src/main');
function load(name) {
  const opts = {compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}};
  const js = ts.transpileModule(fs.readFileSync(path.join(base,'ets/widget',name+'.ets'),'utf8'),opts).outputText;
  const exp = {};
  new Function('require','exports',js)(k=>modules[k],exp);
  return modules['./'+name]=exp;
}
const { TodoWidget } = load('TodoWidget');
const Ability = load('TodoFormAbility').default;
const ability = new Ability();
const add = (id,name) => ability.onAddForm({parameters:{
  'ohos.extra.param.key.form_identity':id,
  'ohos.extra.param.key.form_name':name
}});
const forms = JSON.parse(fs.readFileSync(path.join(base,'resources/base/profile/todo_forms.json'),'utf8')).forms;
assert.deepEqual(forms.map(x=>[x.name,x.defaultDimension]),[
  ['today_todo_2','2*2'],['today_todo','2*4'],['today_todo_4','4*4']
]);
assert.equal(forms.filter(x=>x.isDefault).length,1);
(async () => {
  storage.set('/mock/todo-widget/f-77',''); // Marker created by previous release.
  await TodoWidget.update(ability.context,['First','Second','Third','Fourth','Fifth'],['2000-01-01','2000-01-02','2999-01-01']);
  const count = payload => payload.lines ? payload.lines.split('\n').length : 0;
  assert.equal(count(updates.get('77')),3);
  assert.equal(updates.get('77').rows,3);
  for (const [id,name,rows] of [['78','today_todo_2',2],['79','today_todo',3],['80','today_todo_4',4]]) {
    const payload = add(id,name);
    assert.equal(count(payload),rows);
    assert.equal(payload.rows,rows);
    assert.equal(payload.extra,5-rows);
    assert.equal(payload.overdue,2);
    ability.onUpdateForm(id);
    assert.deepEqual(updates.get(id),payload);
  }
  await TodoWidget.update(ability.context,['One','Two','Three','Four'],[],['id-a','id-b','id-c','id-d']);
  assert.equal(updates.get('78').taskIds,'id-a\nid-b');
  TodoWidget.requestTask('id-a'); assert.equal(TodoWidget.takeTask(),'id-a'); assert.equal(TodoWidget.takeTask(),'');
  TodoWidget.requestTask('bad/path'); assert.equal(TodoWidget.takeTask(),'');
  assert.equal(count(updates.get('78')),2);
  assert.equal(updates.get('79').extra,1);
  assert.equal(updates.get('80').extra,0);
  ability.onRemoveForm('78');
  updates.delete('78');
  await TodoWidget.update(ability.context,[]);
  assert(!updates.has('78'));
  assert.equal(count(updates.get('80')),0);
  assert.equal(updates.get('80').extra,0);
  storage.set('/mock/todo-widget/snapshot.json',JSON.stringify({day:'old',lines:'stale',total:4}));
  assert.equal(count(add('81','today_todo_4')),0);
  assert.equal(add('81','today_todo_4').overdue,0);
  TodoWidget.requestOverdue();
  assert.equal(TodoWidget.takeOverdue(),true);
  assert.equal(TodoWidget.takeOverdue(),false);
  await TodoWidget.update(ability.context, ['private title', 'Second'], ['2000-01-01']);
  assert.equal(await TodoWidget.saveOptions(ability.context, {
    countOnly: true, showOverdue: false, showEmptyMessage: true
  }), true);
  for (const id of ['77', '79', '80', '81']) {
    const payload = updates.get(id);
    assert.equal(payload.lines, '');
    assert.equal(payload.taskIds, '');
    assert.equal(payload.countOnly, true);
    assert.equal(payload.total, 2);
    assert.equal(payload.extra, 0);
    assert.equal(payload.overdue, 0);
    assert(!JSON.stringify(payload).includes('private title'));
  }
  assert.equal(add('82', 'today_todo_2').lines, '');
  await TodoWidget.update(ability.context, []);
  assert.equal(updates.get('82').emptyLabel, '今天没有待办');
  await TodoWidget.update(ability.context, ['visible again'], ['2000-01-01']);
  assert.equal(await TodoWidget.saveOptions(ability.context, {
    countOnly: false, showOverdue: true, showEmptyMessage: false
  }), true);
  assert.match(updates.get('82').lines, /visible again/);
  assert.equal(updates.get('82').overdue, 1);
  const io = modules['@kit.CoreFileKit'].fileIo;
  const listFiles = io.listFileSync;
  let failList = true;
  io.listFileSync = p => { if (failList) { failList = false; throw Error('temporary'); } return listFiles(p); };
  updates.clear();
  await TodoWidget.update(ability.context, ['retry-list']);
  assert.equal(updates.size, 0);
  await TodoWidget.update(ability.context, ['retry-list']);
  assert(updates.size > 0, 'same snapshot should retry after listing failure');
  io.listFileSync = listFiles;
    {
    const provider = modules['@kit.FormKit'].formProvider;
    const original = provider.updateForm;
    let failedId;
    provider.updateForm = async (id, value) => { if (!failedId) { failedId = id; throw Error('temporary'); } return original(id, value); };
    updates.clear();
    await TodoWidget.update(ability.context, ['retry-update']);
    updates.clear();
    await TodoWidget.update(ability.context, ['retry-update']);
    assert(updates.has(failedId), 'failed form should retry the same snapshot');
    provider.updateForm = original;
    }
  // A rejected form update retries independently of a second app edit/reopen.
  const provider = modules['@kit.FormKit'].formProvider;
  const original = provider.updateForm;
  let failedOnce = false;
  provider.updateForm = async (id,value)=>{ if (!failedOnce) { failedOnce = true; throw Error('once'); } return original(id,value); };
  updates.clear();
  await TodoWidget.update(ability.context,['auto-retry']);
  await new Promise(resolve=>setTimeout(resolve,1100));
  assert.equal(updates.get('77').lines,'• auto-retry');
  provider.updateForm = original;
  console.log('PASS: widget sizes, legacy migration, privacy, empty display and retry');
})().catch(err => { console.error(err); process.exitCode = 1; });
