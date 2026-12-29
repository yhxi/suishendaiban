// Run: node tests/calendar-read-view.cjs <SDK typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const {performance} = require('node:perf_hooks');
const modules = {};
function load(name) {
  const src=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets',name+'.ets'),'utf8');
  const js=ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
  const exports={};
  new Function('require','exports',js)(spec=>modules[spec],exports);
  modules['../'+name]=exports;
  modules['./'+name.split('/').pop()]=exports;
  return exports;
}
const {dateKey,calendarWeeks}=load('pages/TaskViews');
const {browseCalendarDays,eventsForDay,calendarWindow}=load('sync/CalendarEvents');
load('pages/UpcomingEvent');
const {CalendarReadView,calendarLocalCaption}=load('pages/CalendarReadView');
const view=new CalendarReadView();
const at=(day,h=0)=> new Date(2026,11,day,h).getTime();
const today='2026-12-16';
assert.match(calendarLocalCaption('unread',false,false),/尚未读取/);
assert.match(calendarLocalCaption('reading',true,false),/正在读取/);
assert.match(calendarLocalCaption('ready',false,false),/没有下一条/);
assert.equal(calendarLocalCaption('ready',true,false),'');
assert.match(calendarLocalCaption('partial',false,true),/重复日程未读全/);
assert.match(calendarLocalCaption('partial',true,false),/部分日程未读全/);
assert.match(calendarLocalCaption('failed',true,false),/读取失败/);
const rows=[
  {id:'all',title:'全天',startMs:at(17),endMs:at(19),allDay:true,allDayStart:'2026-12-17',allDayEnd:'2026-12-19'},
  {id:'over',title:'跨天',startMs:at(16,23),endMs:at(18,1),allDay:false},
  {id:'next',title:'会议',startMs:at(16,14),endMs:at(16,15),allDay:false}
];
assert.equal(view.next(rows,at(16,13)).id,'next');
assert.equal(view.next(rows,at(16,14)).id,'over');
assert.equal(view.next([],at(16,14)),null);
assert.equal(view.day(rows,'2026-12-19').length,0);
assert.deepEqual(view.day(rows,'2026-12-18').map(r=>r.id),['all','over']);
assert.strictEqual(view.day(rows,today),view.day(rows,today));
assert.notStrictEqual(view.day(rows,today),view.day([...rows],today));
// Read-only home agenda: only current day's events, independent of task filters/counts.
for (const filter of ['全部','今天']) {
  assert.deepEqual(view.listToday(rows,today,true,'清单',filter,'','').map(r=>r.id),['over','next']);
}
assert.deepEqual(view.listToday(rows,'2026-12-18',true,'清单','今天','','').map(r=>r.id),['all','over']);
for (const filter of ['逾期','重要','待完成','已完成','即将提醒','tag:工作']) {
  assert.deepEqual(view.listToday(rows,today,true,'清单',filter,'',''),[]);
}
assert.deepEqual(view.listToday(rows,today,false,'清单','全部','',''),[]);
assert.deepEqual(view.listToday(rows,today,true,'日历','全部','',''),[]);
assert.deepEqual(view.listToday(rows,today,true,'清单','全部','work',''),[]);
assert.deepEqual(view.listToday(rows,today,true,'清单','全部','','会议'),[]);
assert.deepEqual(view.listToday([],today,true,'清单','今天','',''),[]);
const replaced=[{...rows[2],title:'改名后的会议'}];
view.invalidateEvents();
assert.equal(view.listToday(replaced,today,true,'清单','全部','','')[0].title,'改名后的会议');
assert.equal(view.listToday(replaced,'2026-12-17',true,'清单','全部','','').length,0);

assert.strictEqual(view.monthWeeks(today),view.monthWeeks('2026-12-17'));
assert.notStrictEqual(view.monthWeeks(today),view.monthWeeks('2027-01-01'));
const range=calendarWindow(new Date(at(16)),7,45);
const taskDays=[];
assert.deepEqual(view.browse(taskDays,rows,today,'',range),browseCalendarDays(taskDays,rows,today,'',range));
assert.strictEqual(view.browse(taskDays,rows,today,'',range),view.browse(taskDays,rows,today,'',{...range}));
assert.notStrictEqual(view.browse(taskDays,rows,today,'',range),view.browse(taskDays,rows,today,'会议',range));
for(const n of [50,500,2000]){
  const sample=Array.from({length:n},(_,i)=>({id:String(i),title:'Calendar '+i,startMs:at(i%42,10),endMs:at(i%42,11),allDay:false}));
  let id=0;
  const keys=calendarWeeks(today).flat().map(day=>day.date);
  function cycle(cached){
    let sum=0;
    for(const k of keys)for(let pass=0;pass<2;pass++){sum+=(cached? view.day(sample,k):eventsForDay(sample,k)).length}
    for(let i=0;i<4;i++){sum+=(cached? view.browse(taskDays,sample,today,'',range):browseCalendarDays(taskDays,sample,today,'',range)).length}
    return sum;
  }
  assert.equal(cycle(false),cycle(true));
  const measure=warm=>{const t=performance.now(); for(let i=0;i<200;i++){id+=cycle(warm)};return (performance.now()-t)/200};
  console.log(n+' calendar events: old repeated model '+measure(false).toFixed(3)+' ms, cached repeat '+measure(true).toFixed(3)+' ms (desktop JS fixture, no UI frame timing).');
  assert(id>0);
}
console.log('PASS: calendar states, upcoming, boundary overlaps, source/range invalidation and cached model benchmark.');
