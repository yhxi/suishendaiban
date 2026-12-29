// Run: node tests/browse-views.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/TaskViews.ets'), 'utf8');
const compiled = ts.transpileModule(source, {compilerOptions: {module: ts.ModuleKind.CommonJS,target: ts.ScriptTarget.ES2021}}).outputText;
const m = {exports:{}};
new Function('module','exports','require',compiled)(m,m.exports,require);
const {browseCardHeight,cardDateLabel,dateKey,matchingTasks,pendingFilterCount,taskDays,quickRescheduleDate,quickRescheduleDays,
  canQuickReschedule,TaskViewCache,sameVisibleTasks,compareTasks,browseRailWindow,parseTags,sameTags,reuseTaskRows} = m.exports;
const today = '2026-12-15';
assert.deepEqual(parseTags(' 工作，Study, study；学习 '), ['工作','Study','学习']);
assert.throws(()=>parseTags('a,b,c,d,e,f,g,h,i'), /最多/);
assert.equal(sameTags(undefined,[]),true);
assert.deepEqual([browseRailWindow(0,0),browseRailWindow(3,2),browseRailWindow(12,0),browseRailWindow(12,5),browseRailWindow(12,11)],[0,0,0,3,7]);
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
const named = [{...tasks[0], title:'报销', listId:'work',tags:['项目','工作']}, {...tasks[1], notes:'出差报销'}, ...tasks.slice(2)];
assert.deepEqual(matchingTasks(named,'全部','报销',today).map(x=>x.id),['a','b']);
assert(!matchingTasks(named,'未分类','',today).some(x=>x.id==='a'));
assert.deepEqual(matchingTasks(named,'tag:项目','',today).map(x=>x.id),['a']);
assert.deepEqual(matchingTasks(named,'全部','#工作',today).map(x=>x.id),['a']);
const reused=reuseTaskRows(named,named.map((task,index)=>index===0?{...task,dueDate:'2026-12-25'}:{...task}));
assert.notStrictEqual(reused[0],named[0]); assert.strictEqual(reused[1],named[1]);
assert.equal(quickRescheduleDate('2026-12-27', 2), '2026-12-28');
assert.equal(quickRescheduleDate('2026-12-28', 2), '2027-01-04');
assert.equal(quickRescheduleDate('2026-12-31', 1), '2027-01-01');
assert.equal(quickRescheduleDate(today, 0), today);
assert.deepEqual(quickRescheduleDays('2026-12-30').map(day => day.date),
  ['2026-12-30', '2026-12-31', '2027-01-01', '2027-01-02']);
assert.equal(quickRescheduleDays('2026-12-30')[2].weekday, '周五');
assert.equal(canQuickReschedule(t('last', '2027-01-02', 0), '2026-12-30'), true);
assert.equal(canQuickReschedule(t('later', '2027-01-03', 0), '2026-12-30'), false);
assert.equal(canQuickReschedule(t('past', '2026-12-29', 0), '2026-12-30'), true);
assert.equal(canQuickReschedule(t('undated', null, 0), '2026-12-30'), false);
assert.equal(canQuickReschedule(t('done', '2026-12-31', 0, '2026-12-30T12:00:00'), '2026-12-30'), false);

const indexSource = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Index.ets'), 'utf8');
const swipeStartHooks = indexSource.match(/start: (?:item\.task|task)\.completedAt \? undefined : \(\) => \{ this\.swipeRescheduleAction\((?:item\.task as Todo|task)\); \}/g);
assert.equal(swipeStartHooks.length, 3, 'only vertical own task lists gain right swipe; completed tasks excluded');
assert.equal((indexSource.match(/\.swipeAction\(\{ end: \(\) => \{ this\.deleteAction\(task\); \}/g)||[]).length, 1, 'horizontal carousel retains its previous actions');
const swipeButtons = indexSource.slice(indexSource.indexOf('  private swipeDateButton'),indexSource.indexOf('  private deleteAction'));
assert.match(swipeButtons,/\.onClick\(\(\) => \{ this\.reschedule\(task, choice\); \}\)/);
assert.match(swipeButtons,/this\.swipeDateButton\(task, '今天', 0\)/);
assert.match(swipeButtons,/this\.swipeDateButton\(task, '明天', 1\)/);
assert.match(swipeButtons,/this\.swipeDateButton\(task, '下周一', 2\)/);
assert.doesNotMatch(swipeButtons,/actionAreaDistance|onAction\s*:/, 'swipe never commits without a date choice');

const quickMethods = ['openQuickReschedule','reschedule','rescheduleTo','finishQuickDate','commitLocalChange'].map(name => {
  const start = indexSource.indexOf('  private '+ (['finishQuickDate','commitLocalChange'].includes(name)?'async ':'')+name+'(');
  assert.notEqual(start,-1);
  return indexSource.slice(start,indexSource.indexOf('\n  }',start)+4);
});
const quickCode=ts.transpileModule('class Index { '+quickMethods.join('\n')+' }',{compilerOptions:{target:ts.ScriptTarget.ES2021}}).outputText;
const QuickIndex=new Function('dateKey','quickRescheduleDate',quickCode+'\nreturn Index;')(dateKey,quickRescheduleDate);
QuickIndex.prototype.markLocalTiming = () => {};
const quickIndex=new QuickIndex();
const savedDates=[], messages=[];
const dateRows=[t('overdue','2026-12-21',0),t('today','2026-12-22',0),t('tomorrow','2026-12-23',0)];
let diskRows=dateRows.map(row=>({...row}));
let frameDone,pendingFrame,writeDone,pendingWrite;
Object.assign(quickIndex,{
  tasks:dateRows, localChangePreviews:[],localSaveTail:Promise.resolve(),
  store:{visible:()=>diskRows,waitForLocalWrite:async()=>{},enqueueAsync:async change=>{
    savedDates.push([change.taskId,change.fields.dueDate]); await pendingWrite;
    diskRows=diskRows.map(row=>row.id===change.taskId?{...row,dueDate:change.fields.dueDate}:row);
  }},
  afterLocalFrame:()=>pendingFrame,
  getUIContext:()=>({getPromptAction:()=>({showToast:({message})=>messages.push(message)})}),
  offerUndo:()=>{}, refreshTaskRows:()=>{},
  display:()=>{quickIndex.tasks=diskRows.map(row=>{
    let due=row.dueDate;
    for(const change of quickIndex.localChangePreviews)if(change.taskId===row.id)due=change.fields.dueDate;
    return {...row,dueDate:due};
  });}
});
const tick=()=>new Promise(resolve=>setImmediate(resolve));
async function checkQuick(){
  pendingFrame=new Promise(resolve=>frameDone=resolve);
  pendingWrite=new Promise(resolve=>writeDone=resolve);
  for(const row of dateRows){
    quickIndex.openQuickReschedule(row.id);
    assert.equal(quickIndex.quickRescheduleTask.id,row.id);
    assert.equal(quickIndex.rescheduleTo(row,'2026-12-25'),true);
    assert.equal(quickIndex.tasks.find(item=>item.id===row.id).dueDate,'2026-12-25');
  }
  assert.equal(quickIndex.rescheduleTo(dateRows[0],'2026-12-26'),true);
  assert.equal(savedDates.length,0,'all rows preview before disk');
  quickIndex.display();
  assert.equal(quickIndex.tasks.find(item=>item.id==='overdue').dueDate,'2026-12-26','snapshot cannot roll back last click');
  await tick();frameDone();await tick();
  assert.equal(savedDates.length,1);
  writeDone();await quickIndex.localSaveTail;
  assert.equal(quickIndex.localChangePreviews.length,0);
  assert.deepEqual(savedDates,[...dateRows.map(row=>[row.id,'2026-12-25']),['overdue','2026-12-26']]);
  assert.equal(diskRows.find(item=>item.id==='overdue').dueDate,'2026-12-26');
  quickIndex.store.enqueueAsync=async()=>{throw Error('disk failed');};
  pendingFrame=Promise.resolve();
  assert.equal(quickIndex.rescheduleTo(dateRows[0],'2026-12-27'),true);
  assert.equal(quickIndex.tasks.find(item=>item.id==='overdue').dueDate,'2026-12-27');
  await quickIndex.localSaveTail;await tick();
  assert.equal(quickIndex.tasks.find(item=>item.id==='overdue').dueDate,'2026-12-26');
  assert.equal(messages.length,1);
  // A swipe date is based on the current local day, not the old due date.
  const undated=t('undated',null,0), later=t('far-future','2099-01-01',0), completed=t('done','2099-01-01',0,'2026-12-22T10:00:00');
  diskRows.push(undated,later,completed); quickIndex.display();
  const currentDay=dateKey(new Date());
  quickIndex.store.enqueueAsync=async change=>{savedDates.push([change.taskId,change.fields.dueDate]);diskRows=diskRows.map(row=>row.id===change.taskId?{...row,dueDate:change.fields.dueDate}:row);};
  const beforeSwipeCount=savedDates.length;
  quickIndex.reschedule(undated,0);
  quickIndex.reschedule(later,1);
  quickIndex.reschedule(completed,2);
  assert.equal(quickIndex.tasks.find(row=>row.id==='undated').dueDate,currentDay);
  assert.equal(quickIndex.tasks.find(row=>row.id==='far-future').dueDate,quickRescheduleDate(currentDay,1));
  assert.equal(quickIndex.tasks.find(row=>row.id==='done').dueDate,'2099-01-01');
  assert.equal(savedDates.length,beforeSwipeCount,'swipe button previews synchronously before disk');
  await quickIndex.localSaveTail;
  quickIndex.reschedule(later,2);
  await quickIndex.localSaveTail;
  assert.deepEqual(savedDates.slice(beforeSwipeCount),[['undated',currentDay],['far-future',quickRescheduleDate(currentDay,1)],['far-future',quickRescheduleDate(currentDay,2)]]);
  console.log('PASS: multi-row and same-row immediate previews, stale snapshot protection, ordered persistence and rollback.');
}
checkQuick().catch(error=>{console.error(error);process.exitCode=1;});
const groupedView=new TaskViewCache();
const summaries=groupedView.tags(named);
assert.equal(summaries.find(row=>row.name==='工作').pending,1);
assert.strictEqual(groupedView.tags(named),summaries);
const groupedBefore=groupedView.browse(named,'',today);
const groupedAfter=groupedView.browse(reused,'',today);
assert.strictEqual(groupedBefore.find(day=>day.key==='2026-12-14'),groupedAfter.find(day=>day.key==='2026-12-14'));
assert.notStrictEqual(groupedBefore.find(day=>day.key===today),groupedAfter.find(day=>day.key===today));
const todayView = new TaskViewCache();
assert.deepEqual(todayView.list(tasks, '', '全部', '', today, '').slice(0, 3).map(x => x.id), ['d', 'c', 'a']);
// Home default: importance > quick-reschedule eligibility > remaining > completed.
const sortedHome=[
  t('far','2026-12-19',0), t('normal-undated',null,0), t('near-boundary','2026-12-18',0),
  t('overdue','2026-12-11',0), t('important-undated',null,1), t('urgent','2026-12-20',2),
  t('done-important','2026-12-14',2,'2026-12-14T10:00:00')
];
const homeIds=()=>todayView.list(sortedHome,'','全部','',today,'').map(row=>row.id);
assert.deepEqual(homeIds(),['urgent','important-undated','overdue','near-boundary','far','normal-undated','done-important']);
assert.equal(canQuickReschedule(sortedHome[2],today),true);
assert.equal(canQuickReschedule(sortedHome[0],today),false);
sortedHome[0].priority=2;todayView.invalidateTasks();
assert.deepEqual(homeIds(),['far','urgent','important-undated','overdue','near-boundary','normal-undated','done-important']);
// Explicit search keeps earlier due-first order, and dates stay grouped chronologically.
assert.deepEqual(todayView.list(tasks,'','全部','a',today,'').map(row=>row.id),['a']);
assert.deepEqual(todayView.browse(sortedHome,'',today).map(day=>day.key),['2026-12-11','2026-12-14',today,'2026-12-18','2026-12-19','2026-12-20','~']);
assert.deepEqual(todayView.list(tasks, today, '全部', '', today, '').map(x => x.id), ['a', 'b']);
console.log('Browse, completed search, uncategorized and quick reschedule passed.');
const { performance } = require('node:perf_hooks');
const order = (a,b) => Number(!!a.completedAt)-Number(!!b.completedAt)||compareTasks(a,b);
const dates = Array.from({length:42}, (_,i)=>new Date(Date.UTC(2026,11,i-4)).toISOString().slice(0,10));
const fixture = n => Array.from({length:n}, (_,i)=>({
  ...t(String(i),i%9 ? dates[i%42] : null,i%3,i%4 ? null : '2026-12-15T09:13:00Z'),
  title:'Task '+i,notes:i%5 ? '' : 'sample', updatedAt:'2026-12-15T09:14:00Z',
  createdAt:'2026-12-15T09:00:00Z', listId:i%2 ? 'work' : null
}));
function cycleCold(rows, query) {
  let sum=0;
  for(let i=0;i<3;i++) sum+=matchingTasks(rows,'全部',query,today).sort(order).length;
  for(let i=0;i<7;i++) sum+=taskDays(matchingTasks(rows,'全部',query,today).sort(order),today).length;
  for(const date of dates) sum+=rows.filter(task=>task.dueDate===date&&!task.completedAt).length;
  return sum;
}
function cycleCached(cache,rows,query) {
  let sum=0;
  for(let i=0;i<3;i++) sum+=cache.list(rows,'','全部',query,today,'').length;
  for(let i=0;i<7;i++) sum+=cache.browse(rows,query,today).length;
  for(const date of dates) sum+=cache.count(rows,date);
  return sum;
}
for(const n of [50,500]){
  let rows=fixture(n);
  const cache=new TaskViewCache();
  const query='sample';
  assert.equal(cycleCold(rows,query),cycleCached(cache,rows,query));
  assert.strictEqual(cache.list(rows,'','全部',query,today,''),cache.list(rows,'','全部',query,today,''));
  assert.strictEqual(cache.browse(rows,query,today),cache.browse(rows,query,today));
  assert(sameVisibleTasks(rows,structuredClone(rows)));
  assert(!sameVisibleTasks(rows,rows.map((row,i)=>i===0?{...row,listId:'work'}:row)));
  const before=cache.browse(rows,query,today);
  rows=rows.map((row,i)=>i===0?{...row,notes:'removed'}:row);
  assert.notStrictEqual(cache.browse(rows,query,today),before);
  assert.equal(cycleCold(rows,query),cycleCached(cache,rows,query));
  assert.equal(cache.list(rows,'','全部','',today,'work').length,rows.filter(x=>x.listId==='work').length);
  const run=(fn, loops)=>{ const t=performance.now();for(let i=0;i<loops;i++)fn(i);return (performance.now()-t)/loops; };
  const rows2=rows.map((r,i)=>i===1?{...r,notes:' sample '}:r);
  const rowSet=[rows,rows2];
  const cold=()=>cycleCold(rows,query);
  const warm=()=>cycleCached(cache,rows,query);
  const changed=i=>cycleCached(cache,rowSet[i%2],query);
  run(cold,30); run(warm,50); run(changed,30);
  console.log(n+' tasks (JS model only, ms per render-like cycle): previous '+run(cold,300).toFixed(4)+
    ', unchanged '+run(warm,300).toFixed(4)+', one task changed '+run(changed,300).toFixed(4));
}

// Native LazyForEach notification contract: changed row gets an explicit update.
const dsPath=path.join(__dirname,'../entry/src/main/ets/pages/TaskRowsSource.ets');
const dsCode=ts.transpileModule(fs.readFileSync(dsPath,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2021}}).outputText;
const dsExports={};
new Function('require','exports',dsCode)(id=>id==='./TaskViews'?m.exports:{},dsExports);
const {TaskRowsSource}=dsExports;
const ds=new TaskRowsSource(), signals=[];
ds.registerDataChangeListener({onDataReloaded:()=>signals.push('reload'),onDataChange:index=>signals.push(index),onDataAdd:index=>signals.push('add:'+index),onDataDelete:index=>signals.push('remove:'+index),onDataMove:(from,to)=>signals.push('move:'+from+':'+to)});
ds.replace(tasks);
assert.deepEqual(signals,['reload']);
signals.length=0;
ds.replace(tasks.map((task,index)=>index===1?{...task,dueDate:'2026-12-25'}:task));
assert.deepEqual(signals,[1]);
assert.equal(ds.getData(1).dueDate,'2026-12-25');
signals.length=0; ds.replace(tasks.slice().reverse()); assert.deepEqual(signals,['reload']);
signals.length=0; const inserted=tasks.slice().reverse(); inserted.splice(1,0,t('new-row',today,0));
ds.replace(inserted); assert.deepEqual(signals,['add:1']); signals.length=0;
ds.replace(tasks.slice().reverse()); assert.deepEqual(signals,['remove:1']);
console.log('PASS: LazyForEach explicitly notified of changed date and reordering without switching views.');

// A changed key needs a native remove/add, not a move of its old materialized node.
// Check the source is updated before each notification, including last-row moves.
const rowSource=new TaskRowsSource(), moveSignals=[];
const ids=()=>Array.from({length:rowSource.totalCount()},(_,i)=>rowSource.getData(i).id);
rowSource.registerDataChangeListener({
  onDataReloaded:()=>moveSignals.push(['reload',ids()]),
  onDataChange:index=>moveSignals.push(['change',index,ids()]),
  onDataAdd:index=>moveSignals.push(['add',index,ids()]),
  onDataDelete:index=>moveSignals.push(['delete',index,ids()]),
  onDataMove:(from,to)=>moveSignals.push(['move',from,to,ids()])
});
const testRows=[t('a',today,0),t('b',today,0),t('c',today,0),t('d',today,0)];
rowSource.replace(testRows);moveSignals.length=0;
const moved={...testRows[3],priority:2,updatedAt:'2026-12-23T06:00:00Z'};
rowSource.replace([moved,...testRows.slice(0,3)]);
assert.deepEqual(moveSignals,[['delete',3,['a','b','c']],['add',0,['d','a','b','c']]]);
assert.equal(rowSource.getData(0).priority,2);
moveSignals.length=0;
const rescheduled={...moved,dueDate:'2026-12-30'};
rowSource.replace([testRows[0],testRows[1],testRows[2],rescheduled]);
assert.deepEqual(moveSignals,[['delete',0,['a','b','c']],['add',3,['a','b','c','d']]]);
assert.equal(rowSource.getData(3).dueDate,'2026-12-30');
moveSignals.length=0;
const adjacent={...testRows[1],priority:1};
rowSource.replace([adjacent,testRows[0],testRows[2],rescheduled]);
assert.deepEqual(moveSignals,[['delete',1,['a','c','d']],['add',0,['b','a','c','d']]]);
moveSignals.length=0;
rowSource.replace([testRows[0],testRows[2],rescheduled,adjacent]);
assert.deepEqual(moveSignals,[['move',0,3,['a','c','d','b']]]);
moveSignals.length=0;
rowSource.replace([adjacent,rescheduled,testRows[2],testRows[0]]);
assert.deepEqual(moveSignals,[['reload',['b','d','c','a']]]);
moveSignals.length=0;
rowSource.replace([adjacent,rescheduled,testRows[2],testRows[0]],true);
assert.deepEqual(moveSignals,[['reload',['b','d','c','a']]]);
console.log('PASS: single priority/date edits preserve unaffected rows, callbacks see current data, arbitrary reorders reload.');
