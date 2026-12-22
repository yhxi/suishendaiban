// Run: node tests/system-calendar.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const ts = require(path.resolve(process.argv[2]));
process.env.TZ = 'America/Los_Angeles';
const files = new Map();
let sdkApiVersion = 12;
let granted = true;
const grantedPermissions = new Set();
let lastKeys, lastIds;
let permissionRequests = [];
let excludedReads = 0;
let failures = false;
let instanceFailure = false;
let hasRepeating = true;
let noise = false;
let unknownMetadata = false;
let canRecoverMetadata = false;
let readInstances = 0;
let invalidInstance = false;
let denied = false;
const now = new Date();
const y=now.getFullYear(),m=now.getMonth(),d=now.getDate();
const todayMs = new Date(y,m,d,10).getTime();
const selected = {
  getAccount: () => ({name:'PRIVATE_EMAIL_NOT_FOR_UPLOAD',type:0,displayName:'日历'}),
  getEvents: async (filter, keys) => {
    if(denied) throw Object.assign(Error('permission denied'), {code:201});
    if(failures) throw Error('permission revoked');
    if (!filter) throw Object.assign(Error('invalid calendar filter'), {code:401});
    lastKeys=keys;
    if (filter?.ids && keys.includes('recurrenceRule')) {
      assert.deepEqual(filter.ids, [3]);
      return canRecoverMetadata ? [{id:3,startTime:todayMs}] : [];
    }
    if (keys.includes('recurrenceRule')) {
      assert.deepEqual(filter, [0, 4102444800000]);
      if (unknownMetadata) return [];
      return [{id:3,startTime:todayMs-86400000*120,recurrenceRule:hasRepeating?{recurrenceFrequency:2}:undefined},
        {id:4,startTime:todayMs-86400000*120,recurrenceRule:{recurrenceFrequency:2,expire:todayMs-86400000*30}},
        {id:5,startTime:todayMs+86400000*366,recurrenceRule:{recurrenceFrequency:2}}];
    }
    const result=[{id:3,title:'Review',startTime:todayMs,endTime:todayMs+3600000,description:'PRIVATE_NOTES',location:'PRIVATE_LOCATION',attendees:[{}]}];
    if (noise) result.push({startTime:todayMs+86400000*366});
    return result;
  },
  queryEventInstances: async (start,end,ids,keys) => {
    readInstances++;
    if(instanceFailure) throw Object.assign(Error('provider error'), {code:23900004});
    lastIds=ids;
    lastKeys=keys;
    return [
      {id:3,title:'Review',startTime:todayMs,endTime:todayMs+3600000,instanceStartTime:todayMs,instanceEndTime:todayMs+3600000},
      {id:invalidInstance?undefined:3,title:'Review',startTime:todayMs,endTime:todayMs+3600000,instanceStartTime:todayMs+86400000,instanceEndTime:todayMs+90000000}
    ];
  }
};
const reminders = {getAccount:()=>({name:'xyz.yhxi.suishendaiban.reminders.acc',type:0}),getEvents:async()=>{excludedReads++;return []}};
const modules = {
  '@kit.AbilityKit': {abilityAccessCtrl:{GrantStatus:{PERMISSION_GRANTED:0},createAtManager:()=>({
    checkAccessToken:async (_,permission)=>grantedPermissions.has(permission)?0:-1,
    requestPermissionsFromUser:async (_,req)=>{
      permissionRequests.push(req);
      if(granted) req.forEach(permission=>grantedPermissions.add(permission));
      return {authResults:[granted?0:-1]};
    }})}},
  '@kit.ArkTS': {util:{generateRandomUUID:crypto.randomUUID,TextEncoder:class {encodeInto(s){return new TextEncoder().encode(s);}}}},
  '@kit.BasicServicesKit': {deviceInfo:{get sdkApiVersion(){return sdkApiVersion;}}},
  '@kit.CalendarKit': {calendarManager:{getCalendarManager:()=>({getAllCalendars:async()=>[selected,reminders]}),
    EventFilter:{filterByTime:(a,b)=>[a,b],filterById:ids=>({ids})}}},
  '@kit.CoreFileKit': {fileIo:{accessSync:p=>files.has(p),readTextSync:p=>files.get(p),OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4},
    openSync:p=>({fd:p}),writeSync:(fd,text)=>{files.set(fd,text);},fsyncSync:()=>{},closeSync:()=>{},
    renameSync:(from,to)=>{files.set(to,files.get(from));files.delete(from);}}},
  '@kit.CryptoArchitectureKit': {cryptoFramework:{createMd:()=>{
    const h=crypto.createHash('sha256');return {updateSync:val=>h.update(val.data),digestSync:()=>({data:h.digest()})};}}}
};
function load(name){
  const src=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets',name+'.ets'),'utf8');
  const js=ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
  const exports={};
  new Function('require','exports',js)(id=>modules[id],exports);
  modules['../'+name]=exports;
  modules['./'+name.split('/').pop()]=exports;
  return exports;
}
load('pages/TaskViews');
const {toSharedEvent,eventsForDay,calendarWindow,calendarUploadConfirmed,eventTimeLabel,browseCalendarDays}=load('sync/CalendarEvents');
const {SystemCalendar}=load('sync/SystemCalendar');
const context={filesDir:'/mock',applicationInfo:{accessTokenId:1}};
(async()=>{
  let share=new SystemCalendar(context,'a');
  assert.equal(share.enabled,false);
  await assert.rejects(()=>share.read());
  assert.equal(permissionRequests.length,0);
  granted=false;
  await assert.rejects(()=>share.sources());
  granted=true;
  const sources=await share.sources();
  assert.deepEqual(permissionRequests,[['ohos.permission.READ_CALENDAR'],['ohos.permission.READ_CALENDAR']]);
  assert.equal(sources.length,1);
  assert.equal(share.enabled,false);
  share.enable(sources[0]);
  assert.equal(share.display,true);
  assert.equal(share.shared,false);
  share.setRange(0, 120);
  assert.equal(new SystemCalendar(context,'a').futureDays,120);
  assert.equal(share.coverage(new Date(2026,11,16)).first,'2026-12-16');
  assert.throws(()=>share.setRange(-1,365));
  assert.equal(share.dueForRefresh(),true);
  const events=await share.read();
  assert.equal(share.dueForRefresh(),false);
  assert.equal(events.length,1);
  assert.deepEqual(lastKeys,['id','title','startTime','endTime','isAllDay']);
  assert.match(events[0].id,/^[a-f0-9]{64}$/);
  assert(!JSON.stringify(events).includes('PRIVATE'));
  assert.equal(excludedReads,0);
  share=new SystemCalendar(context,'a');
  assert.equal(share.enabled,true);
  assert.equal(share.shared,false);
  assert.equal((await share.read())[0].id,events[0].id);
  failures=true;
  await assert.rejects(()=>share.read());
  failures=false;
  sdkApiVersion=23;
  await assert.rejects(()=>share.read(), /请先授权读取华为日历/);
  assert.equal(permissionRequests.length,2);
  await share.authorize();
  assert.deepEqual(permissionRequests[2],['ohos.permission.READ_WHOLE_CALENDAR']);
  const instances=await share.read();
  assert.equal(instances.length,2);
  assert.deepEqual(lastIds,[3]);
  assert.notEqual(instances[0].id,instances[1].id);
  assert.equal(share.partialRead,false);
  instanceFailure=true;
  const fallback=await share.read();
  assert.equal(fallback.length,1);
  assert.equal(share.partialRead,true);
  assert.equal(share.recurringReadIncomplete,true);
  assert.match(share.readIssue, /23900004/);
  instanceFailure=false;
  invalidInstance=true;
  assert.equal((await share.read()).length,1);
  assert.equal(share.partialRead,true);
  invalidInstance=false;
  denied=true;
  await assert.rejects(()=>share.read(),/系统日历读取权限未授权/);
  denied=false;
  assert.equal((await share.read()).length,2);
  assert.equal(share.partialRead,false);
  hasRepeating=false;
  instanceFailure=true;
  noise=true;
  const before=readInstances;
  assert.equal((await share.read()).length,1);
  assert.equal(readInstances,before);
  assert.equal(share.partialRead,false);
  unknownMetadata=true;
  assert.equal((await share.read()).length,1);
  assert.equal(share.recurringReadIncomplete,true);
  assert.match(share.readIssue, /未返回部分日程的重复规则/);
  canRecoverMetadata=true;
  assert.equal((await share.read()).length,1);
  assert.equal(share.partialRead,false);
  assert.equal(share.readIssue,'');
  unknownMetadata=false; noise=false; instanceFailure=false;
  share.startSharing();
  assert.equal(new SystemCalendar(context,'a').shared,true);
  share.setDisplay(false);
  assert.equal(new SystemCalendar(context,'a').futureDays,120);
  assert.equal(share.enabled,true);
  assert.equal(share.display,false);
  share.setDisplay(true);
  share.disable();
  assert.equal(share.pendingClear,true);
  share=new SystemCalendar(context,'a');
  assert.equal(share.display,true);
  assert.equal(share.shared,false);
  assert.equal(share.pendingClear,true);
  share.cleared();
  assert.equal(new SystemCalendar(context,'a').pendingClear,false);
  const window=calendarWindow(new Date(2026,11,15));
  const day=toSharedEvent({id:1,title:'Holiday',startTime:Date.UTC(2026,11,15),endTime:Date.UTC(2026,11,17),isAllDay:true},window,()=> 'opaque');
  assert.equal(day.allDayStart,'2026-12-15');
  assert.equal(day.allDayEnd,'2026-12-17');
  assert.equal(eventsForDay([day],'2026-12-14').length,0);
  assert.equal(eventsForDay([day],'2026-12-16').length,1);
  assert.equal(eventsForDay([day],'2026-12-17').length,0);
  assert.equal(eventTimeLabel(day,'2026-12-15'),'全天');
  assert.equal(toSharedEvent({id:2,title:'Old',startTime:Date.UTC(2024,0,1),endTime:Date.UTC(2024,0,2)},window,()=> 'old'),null);
  const night=toSharedEvent({id:3,title:'Night',startTime:new Date(2026,11,15,22).getTime(),endTime:new Date(2026,11,16,1).getTime()},window,()=> 'night');
  assert.equal(eventTimeLabel(night,'2026-12-15'),'22:00–24:00');
  const dec24=calendarWindow(new Date(2026,11,24),0,0);
  const stale=toSharedEvent({id:4,title:'Deleted',startTime:Date.UTC(2026,11,24),endTime:Date.UTC(2026,11,25),isAllDay:true},dec24,()=> 'stale');
  const snapshot=events=>({events,updatedAt:'2026-12-22T07:00:00Z'});
  assert.equal(calendarUploadConfirmed([],snapshot([stale,night]),dec24),false);
  assert.equal(calendarUploadConfirmed([],snapshot([stale,night])),true);
  assert.equal(calendarUploadConfirmed([],snapshot([night]),dec24),true);
  assert.equal(calendarUploadConfirmed([stale],snapshot([night]),dec24),false);
  assert.equal(eventTimeLabel(night,'2026-12-16'),'00:00–01:00');
  const cards=browseCalendarDays([], [day,night], '2026-12-15', 'night');
  assert.deepEqual(cards.map(card=>card.key),['2026-12-15','2026-12-16']);
  assert.equal(cards[1].events[0].title,'Night');
  assert.equal(cards[1].tasks.length,0);
  console.log('PASS: default-off, read-only consent, exclusive source, reduced fields, opaque IDs, failed-read preservation, scoped recurring instance, reset, and exclusive all-day boundaries');
})().catch(error=>{console.error(error);process.exitCode=1;});
