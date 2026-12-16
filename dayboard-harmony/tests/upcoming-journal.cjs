// Run: node tests/upcoming-journal.cjs <path-to-SDK-typescript.js>
const assert=require('node:assert/strict'), fs=require('node:fs'), path=require('node:path');
const ts=require(path.resolve(process.argv[2]));
const data=new Map();
let failWrite=false, failRead=false, writeCount=0;
const mods={
  '@kit.ArkTS':{util:{TextEncoder:class { encodeInto(s){return new TextEncoder().encode(s)} }}},
  '@kit.CoreFileKit':{fileIo:{
    readTextSync:p=>{if(failRead) throw {code:13900012};if(!data.has(p)) throw {code:13900002};return data.get(p);},
    openSync:p=>{data.set(p,'');return {fd:p};},
    writeSync:(p,bytes)=>{writeCount++;if(failWrite)return 0;data.set(p,Buffer.from(bytes).toString('utf8'));return bytes.byteLength;},
    renameSync:(a,b)=>{data.set(b,data.get(a));data.delete(a);},
    fsyncSync:()=>{},closeSync:()=>{},OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4}
  }}
};
function load(n){
  const src=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages',n+'.ets'),'utf8');
  const code=ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
  const exports={};
  new Function('require','exports',code)(id=>mods[id],exports);
  mods['./'+n]=exports; return exports;
}
load('TaskViews');
const {nextTimedEvent,eventCountdown,upcomingTime}=load('UpcomingEvent');
const {LocalJournal}=load('LocalJournal');
const now=new Date(2026,11,16,10,0).getTime();
const event=(id,gap,allDay=false)=>({id,title:id,startMs:now+gap,endMs:now+gap+3600000,allDay});
const past=event('past',-1000), today=event('now',0), allDay=event('all',200,true), best=event('best',60000);
assert.equal(nextTimedEvent([event('later',300000), allDay,past,today,best],now),best);
assert.equal(nextTimedEvent([best,event('aa',60000)],now).id,'aa');
assert.equal(nextTimedEvent([allDay,past,today],now),null);
assert.equal(eventCountdown(now+30500,now),'不到 1 分钟后');
assert.equal(eventCountdown(now+3660000,now),'1 小时 1 分钟后');
assert.equal(upcomingTime(best.startMs,now),'今天 10:01');
const a=new LocalJournal('/mock','person-a');
assert.equal(a.load(),'');
a.save('第一行\nSecond 🍃');
assert.equal(new LocalJournal('/mock','person-a').load(),'第一行\nSecond 🍃');
assert.equal(new LocalJournal('/mock','person-b').load(),'');
a.save('第一行\nSecond 🍃');
assert.equal(writeCount,1);
failWrite=true;
assert.throws(()=>a.save('不能覆盖'));
failWrite=false;
assert.equal(new LocalJournal('/mock','person-a').load(),'第一行\nSecond 🍃');
a.save('');
assert.equal(new LocalJournal('/mock','person-a').load(),'');
failRead=true;
assert.throws(()=>new LocalJournal('/mock','person-a').save('不可覆盖'));
console.log('PASS: nearest future timed calendar event only, local labels/countdown, atomic multiline journal, partial writes and local account isolation.');
