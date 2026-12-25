
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');
const ts=require(path.resolve(process.argv[2]));
function load(file,modules={}){
 const result=ts.transpileModule(fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages',file+'.ets'),'utf8'),
 {compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2021}}).outputText;
 const exp={};new Function('require','exports',result)(id=>modules[id]??{},exp);return exp;
}
const views=load('TaskViews');
const {dayAgenda,AgendaRowsSource}=load('DayAgenda',{'./TaskViews':views});
const date='2026-12-22', t=(h,m=0)=>new Date(2026,11,22,h,m).getTime();
const task=(id)=>({id,title:'任务',dueDate:date,priority:0,completedAt:null});
const events=[{id:'meeting',title:'会议',startMs:t(10),endMs:t(11),allDay:false},
 {id:'all-day',title:'全天事件',startMs:t(0),endMs:t(23),allDay:true},
 {id:'early',title:'跨日事件',startMs:t(0)-3600000,endMs:t(1),allDay:false}];
const rows=dayAgenda([task('ordinary'),task('timed'),task('late')],events,date,{timed:t(9,30),late:t(12)});
assert.deepEqual(rows.map(r=>r.id),['event:2026-12-22:all-day','task:2026-12-22:ordinary','event:2026-12-22:early','task:2026-12-22:timed','event:2026-12-22:meeting','task:2026-12-22:late']);
assert.equal(rows[3].timeLabel,'09:30');
assert.equal(rows[0].task,undefined);
assert.equal(rows[1].event,undefined);
const source=new AgendaRowsSource(), signals=[];
source.registerDataChangeListener({onDataReloaded:()=>signals.push('reload'),onDataChange:index=>signals.push(index),onDataDelete:index=>signals.push('remove:'+index),onDataAdd:index=>signals.push('add:'+index),onDataMove:(from,to)=>signals.push('move:'+from+':'+to)});
source.replace(rows);assert.deepEqual(signals,['reload']);signals.length=0;
source.replace(dayAgenda([task('ordinary'),task('timed'),task('late')],events,date,{timed:t(9,30),late:t(12)}));
assert.deepEqual(signals,[],'identical entries must not rerender');
source.replace(dayAgenda([task('ordinary'),{...task('timed'),priority:2},task('late')],events,date,{timed:t(9,30),late:t(12)}));
assert.deepEqual(signals,[3]);signals.length=0;
source.replace(dayAgenda([task('ordinary'),task('timed'),task('late')],events,date,{timed:t(11),late:t(12)}));
assert.deepEqual(signals,['remove:3','add:4']);
assert.deepEqual(views.rollingWeek('2026-12-29').map(d=>d.date), ['2026-12-29','2026-12-30','2026-12-31','2027-01-01','2027-01-02','2027-01-03','2027-01-04']);
assert.equal(views.shiftDay('2026-12-29',7),'2027-01-05');
// Calendar grid is Monday–Sunday; the lower rolling agenda retains its original window.
assert.deepEqual(views.calendarWeekDays('2026-12-25').map(d=>d.date), ['2026-12-21','2026-12-22','2026-12-23','2026-12-24','2026-12-25','2026-12-26','2026-12-27']);
assert.equal(views.weekMonday('2026-12-27'),'2026-12-21');
assert.equal(views.weekMonday('2026-12-28'),'2026-12-28');
assert.equal(views.weekMonday('2027-01-01'),'2026-12-28');
assert.equal(views.calendarWeekDays(views.shiftDay('2026-12-25',7))[0].date,'2026-12-28');
assert.equal(views.calendarWeekDays(views.shiftDay('2026-12-25',-7))[6].date,'2026-12-20');
assert.deepEqual(views.rollingWeek('2026-12-25').map(d=>d.date), ['2026-12-25','2026-12-26','2026-12-27','2026-12-28','2026-12-29','2026-12-30','2026-12-31']);
const index=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/Index.ets'),'utf8');
assert.match(index,/\[calendarWeekDays\(this\.calendarWeekStart\)\]/);
assert.match(index,/rollingWeek\(this\.calendarWeekStart\)\.map\(\(day: CalendarDay\) => day\.date\)/);

assert.equal(views.nextRepeatWeekday('2026-12-22',1),'2026-12-28');
assert.equal(views.nextRepeatMonthDay('2027-02-28',31),'2027-03-31');
assert.equal(views.nextRepeatMonthDay('2027-02-28',28,true),'2027-03-28');
assert.notEqual(dayAgenda([],events,'2026-12-23',{})[0].id,dayAgenda([],events,date,{})[0].id);
console.log('PASS: all-day and untimed groups, time-ordered events/reminders, read-only separation, lazy row changes/reorders without switching.');

// Rescheduling a dated task to another day in the visible week replaces only
// that agenda row, even though <date>:<task id> identity changed.
const weekSource=new AgendaRowsSource(), actions=[];
const weekIds=()=>Array.from({length:weekSource.totalCount()},(_,i)=>weekSource.getData(i).id);
weekSource.registerDataChangeListener({
  onDataReloaded:()=>actions.push(['reload',weekIds()]),
  onDataChange:index=>actions.push(['change',index,weekIds()]),
  onDataAdd:index=>actions.push(['add',index,weekIds()]),
  onDataDelete:index=>actions.push(['delete',index,weekIds()]),
  onDataMove:(from,to)=>actions.push(['move',from,to,weekIds()])
});
const nextDate='2026-12-23', a=dayAgenda([task('moved'),task('stays')],[],date,{});
const b=dayAgenda([{...task('tomorrow'),dueDate:nextDate}],[],nextDate,{});
weekSource.replace(a.concat(b));actions.length=0;
const changed=dayAgenda([{...task('moved'),dueDate:nextDate}],[],nextDate,{});
weekSource.replace([a[1],b[0],changed[0]]);
assert.deepEqual(actions,[
  ['delete',0,[a[1].id,b[0].id]],
  ['add',2,[a[1].id,b[0].id,changed[0].id]]
]);
assert.equal(weekSource.getData(2).task.dueDate,nextDate);
actions.length=0;
weekSource.replace([a[1],b[0]]);
assert.deepEqual(actions,[['delete',2,[a[1].id,b[0].id]]]);actions.length=0;
weekSource.replace([a[1],changed[0],b[0]]);
assert.deepEqual(actions,[['add',1,[a[1].id,changed[0].id,b[0].id]]]);actions.length=0;
weekSource.replace([a[1],changed[0],b[0]],true);
assert.deepEqual(actions,[['reload',[a[1].id,changed[0].id,b[0].id]]]);
console.log('PASS: agenda single-row date move, add/delete, force reload, intermediate data source.');
