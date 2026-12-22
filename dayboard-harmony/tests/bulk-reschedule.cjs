// Run: node tests/bulk-reschedule.cjs <SDK typescript.js>
const assert=require('node:assert/strict'), fs=require('node:fs'), path=require('node:path');
const ts=require(path.resolve(process.argv[2]));
const files=new Map();
let writes=0, failRename=false;
const kit={'@kit.ArkTS':{util:{TextEncoder:class { encodeInto(s){return new TextEncoder().encode(s);} }}},
  '@kit.CoreFileKit':{fileIo:{
    accessSync:p=>files.has(p), readTextSync:p=>files.get(p), openSync:p=>({fd:p}),
    writeSync:(p,bytes)=>{writes++; files.set(p,Buffer.from(bytes).toString());return bytes.byteLength;},
    fsyncSync:()=>{}, closeSync:()=>{}, renameSync:(a,b)=>{
      if(failRename)throw Error('fault');files.set(b,files.get(a));files.delete(a);
    },OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4}
  }}
};
function load(name) {
  const src=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets',name+'.ets'),'utf8');
  const output=ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2021}}).outputText;
  const exports={};new Function('require','exports',output)(id=>kit[id],exports);
  kit['./'+name.split('/').pop()]=exports;
  return exports;
}
const {bulkSearch,bulkCandidates,validBulkDate}=load('sync/BulkReschedule');
const {TaskStore}=load('sync/TaskStore');
const account='00000000-0000-0000-0000-000000000001';
const old='2026-12-16', date='2026-12-21';
const t=(id,dueDate,completedAt=null)=>({id,title:id,notes:id+' notes',priority:1,repeat:'weekly',tags:['工作','学习'],listId:null,dueDate,createdAt:'2026-12-01T00:00:00Z',updatedAt:'2026-12-16T00:00:00Z',completedAt});
const rows=[t('a',old),t('b',null),t('c',date),t('done',old,'2026-12-16T07:00:00Z')];
assert.deepEqual(bulkSearch(rows,'NOTES').map(x=>x.id),['a','b','c']);
assert.deepEqual(bulkCandidates(rows,['a','c','done','sys-calendar','a','b'],date).map(x=>x.id),['a','b']);
assert.equal(validBulkDate('2026-02-30'),false);
assert.equal(validBulkDate('2028-02-29'),true);

let store=new TaskStore('/mock',account);
store.accept({revision:1,tasks:rows,windows:null,harmony:null});
store.enqueue({kind:'edit',taskId:'a',time:'2026-12-16T00:00:01Z',fields:{title:'modified'}});
const prior=store.next(), writesBefore=writes;
assert.equal(store.bulkReschedule(['a','done'],date),0);
assert.equal(store.bulkReschedule(['a','sys-calendar'],date),0);
assert.equal(store.bulkReschedule(['a','a'],date),0);
assert.equal(store.bulkReschedule(['a','c'],date),0);
assert.equal(store.bulkReschedule(['a','b'],'2026-02-30'),0);
assert.equal(writes,writesBefore);
assert.equal(store.bulkReschedule(['a','b'],date),2);
assert.equal(writes,writesBefore+1);
assert.strictEqual(store.next(),prior);
assert.deepEqual(store.visible().slice(0,2).map(row=>[row.id,row.dueDate,row.repeat]),[['a',date,'weekly'],['b',date,'weekly']]);
store=new TaskStore('/mock',account);
assert.equal(store.pendingCount,3);
assert.equal(store.next().fields.title,'modified');
const completed=store.visible().find(row=>row.id==='done');
assert.equal(completed.dueDate,old);
failRename=true;
assert.throws(()=>store.bulkReschedule(['a','b'],'2026-12-22'));
assert.equal(store.pendingCount,3);
assert.equal(new TaskStore('/mock',account).visible().find(row=>row.id==='a').dueDate,date);
failRename = false;
assert.equal(store.bulkReschedule(['a','b'],null),2);
assert.deepEqual(store.visible().slice(0,2).map(row=>[row.id,row.dueDate,row.repeat]),[['a',null,'none'],['b',null,'none']]);
assert.equal(store.visible().find(row=>row.id==='done').dueDate,old);
console.log('PASS: incomplete only, no system/no-op/duplicate rows, exact confirm, one atomic queue write, crash/reload ordering, unchanged recurrence.');

const {TaskViewCache} = load('pages/TaskViews');
const project = {id:'project',name:'项目'};
const other = {id:'other',name:'其他'};
const moving = [t('unclassified',old), {...t('completed',date,'2026-12-19T00:00:00Z'),listId:other.id},
  {...t('already',old),listId:project.id}, t('untouched',null)];
let moveStore = new TaskStore('/move',account);
moveStore.accept({revision:1,tasks:moving,lists:[project,other],windows:null,harmony:null});
const beforeMove = writes;
assert.equal(moveStore.bulkMoveToList(['unclassified','missing'],project.id),0);
assert.equal(moveStore.bulkMoveToList(['unclassified','already'],project.id),0);
assert.equal(moveStore.bulkMoveToList(['unclassified','unclassified'],project.id),0);
assert.equal(moveStore.bulkMoveToList(['unclassified'],'missing-list'),0);
assert.equal(writes,beforeMove);
failRename = true;
assert.throws(() => moveStore.bulkMoveToList(['unclassified','completed'],project.id));
assert.equal(moveStore.pendingCount,0);
assert.equal(moveStore.visible().find(row => row.id === 'unclassified').listId,null);
failRename = false;
const beforeSuccess = writes;
assert.equal(moveStore.bulkMoveToList(['unclassified','completed'],project.id),2);
assert.equal(writes,beforeSuccess+1);
moveStore = new TaskStore('/move',account);
const moved = moveStore.visible();
const view = new TaskViewCache();
assert.deepEqual(view.list(moved,'','全部','',date,'').map(row=>row.id).sort(), moving.map(row=>row.id).sort());
assert.deepEqual(view.list(moved,'','全部','',date,project.id).map(row=>row.id).sort(), ['already','completed','unclassified']);
assert.deepEqual(view.list(moved,'','未分类','',date,'').map(row=>row.id), ['untouched']);
for (const original of moving.filter(row => ['unclassified','completed'].includes(row.id))) {
  const current = moved.find(row=>row.id===original.id);
  assert.deepEqual(JSON.parse(JSON.stringify({...current, listId:original.listId, updatedAt:original.updatedAt})), original);
}
assert.deepEqual(moveStore.next().fields,{listId:project.id});
console.log('PASS: bulk move respects destination, is atomic, preserves task fields, and retains tasks in All.');

// Unified completion must be exact and atomic, including reload after failure.
const completeStore=new TaskStore('/complete',account);
completeStore.accept({revision:1,tasks:moving,lists:[project,other],windows:null,harmony:null});
assert.equal(completeStore.bulkComplete(['unclassified','completed']),0);
assert.equal(completeStore.bulkComplete(['unclassified','missing']),0);
assert.equal(completeStore.bulkComplete(['unclassified','unclassified']),0);
failRename=true;
assert.throws(()=>completeStore.bulkComplete(['unclassified','untouched']));
assert.equal(completeStore.pendingCount,0);
failRename=false;
const priorWrites=writes;
assert.equal(completeStore.bulkComplete(['unclassified','untouched']),2);
assert.equal(writes,priorWrites+1);
const completeReload=new TaskStore('/complete',account);
assert.equal(completeReload.visible().filter(t=>t.completedAt).length,3);
assert.equal(completeReload.pendingCount,2);
assert.equal(completeReload.next().kind,'complete');
assert.equal(completeReload.bulkComplete(['unclassified','untouched']),0);
console.log('PASS: unified completion exact selection, one write, failed write rollback, durable restart and idempotence.');
