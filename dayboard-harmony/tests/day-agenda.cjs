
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
assert.deepEqual(rows.map(r=>r.id),['event:all-day','task:ordinary','event:early','task:timed','event:meeting','task:late']);
assert.equal(rows[3].timeLabel,'09:30');
assert.equal(rows[0].task,undefined);
assert.equal(rows[1].event,undefined);
const source=new AgendaRowsSource(), signals=[];
source.registerDataChangeListener({onDataReloaded:()=>signals.push('reload'),onDataChange:index=>signals.push(index)});
source.replace(rows);assert.deepEqual(signals,['reload']);signals.length=0;
source.replace(dayAgenda([task('ordinary'),task('timed'),task('late')],events,date,{timed:t(9,30),late:t(12)}));
assert.deepEqual(signals,[],'identical entries must not rerender');
source.replace(dayAgenda([task('ordinary'),{...task('timed'),priority:2},task('late')],events,date,{timed:t(9,30),late:t(12)}));
assert.deepEqual(signals,[3]);signals.length=0;
source.replace(dayAgenda([task('ordinary'),task('timed'),task('late')],events,date,{timed:t(11),late:t(12)}));
assert.deepEqual(signals,['reload']);
console.log('PASS: all-day and untimed groups, time-ordered events/reminders, read-only separation, lazy row changes/reorders without switching.');
