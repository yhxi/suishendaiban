// Run: node tests/mobile-ux.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const colors=(mode)=>Object.fromEntries(JSON.parse(fs.readFileSync(path.join(__dirname,'../entry/src/main/resources',mode,'element/color.json'),'utf8')).color.map(row=>['app.color.'+row.name,row.value]));
const baseColors=colors('base');
const modules = {'@kit.ArkTS':{util:{TextDecoder:{create:label=>({decodeToString:bytes=>new TextDecoder(label).decode(bytes)})}}}};
function load(name) {
  const src = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages',name+'.ets'),'utf8');
  const output = ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2021}}).outputText;
  const exports={};
  new Function('require','exports','$r',output)(id=>modules[id],exports,id=>baseColors[id]??id);
  modules['./'+name]=exports;
  return exports;
}
const { TaskViewCache } = load('TaskViews');
const { HolidayCalendar } = load('Holidays');
const { syncNotice,showMainSyncWarning,syncFailureAdvice,copyTaskDraft } = load('MobileUx');
const today='2027-02-05';
const done={id:'a',title:'例行任务',completedAt:'2027-02-05T04:00:00Z',createdAt:'2027-02-01T04:00:00Z',
  updatedAt:'2027-02-02T04:00:00Z',notes:'内容',priority:1,listId:'work',dueDate:today,repeat:'weekly',tags:['工作']};
assert.deepEqual(copyTaskDraft(done),{title:done.title,notes:done.notes,priority:1,listId:'work',dueDate:today,repeat:'none',tags:['工作']});
assert.equal(done.repeat,'weekly');
assert.equal(syncNotice(false,0,0,'',true,true),'quiet');
assert.equal(syncNotice(false,0,0,'',true,false),'loading');
assert.equal(syncNotice(false,0,0,'offline',true,true),'offline');
assert.equal(syncNotice(false,0,1,'offline',true,true),'pending');
assert.equal(syncNotice(false,1,1,'offline',true,true),'failed');
assert.equal(syncNotice(true,1,1,'offline',true,true),'signin');
assert.equal(showMainSyncWarning(false,0,''),false);
assert.equal(showMainSyncWarning(true,0,''),true);
assert.equal(showMainSyncWarning(false,1,''),true);
assert.equal(showMainSyncWarning(false,0,'offline'),true);

assert.match(syncFailureAdvice(413),/另存/);
assert.match(syncFailureAdvice(404),/找不到/);
const cache=new TaskViewCache();
const rows=[done,{...done,id:'b',dueDate:'2027-02-06',completedAt:null},{...done,id:'c',dueDate:null}];
assert.equal(cache.count(rows,today),0);
assert.equal(cache.count(rows,today,true),1);
assert.equal(cache.count(rows,'2027-02-06',true),1);
assert.deepEqual(cache.list(rows,today,'全部','','2027-02-06','').map(t=>t.id),['a']);
const holidayData=fs.readFileSync(path.join(__dirname,'../entry/src/main/resources/rawfile/holidays-cn.json'));
const holidays=new HolidayCalendar(holidayData);
assert.equal(holidays.mark(today),'休');
assert.equal(holidays.mark('2027-02-14'),'班');
assert.equal(holidays.mark('2027-02-15'),'');
console.log('PASS: copy draft isolation, quiet/error sync priority, calendar completed-only dots and holiday/rest markers.');

// The IME must resize the viewport rather than offset only the focused field;
// the quick composer and bottom navigation remain siblings after the flexible body.
const indexSource = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/Index.ets'),'utf8');
assert.match(indexSource, /aboutToAppear\(\)[\s\S]*?setKeyboardAvoidMode\(KeyboardAvoidMode\.RESIZE\)/);
assert.match(indexSource, /\.layoutWeight\(1\)\.constraintSize\(\{ minHeight: 0 \}\)\.clip\(true\)[\s\S]*?if \(this\.quickOpen\) \{\s*this\.quickEntry\(\)\s*\}\s*this\.navigation\(\)/);
console.log('PASS: keyboard viewport resizing and bottom composer/navigation layout contract.');

// Native surface roles and icons: no asset decode; all navigation labels remain reachable.
const { NativeTone, nativeIcon, nativeIconResource } = load('NativeStyle');
const icons=['list','calendar','browse','menu','settings','back','next','search','close'];
assert.equal(new Set(icons.map(nativeIcon)).size,icons.length);
for(const name of icons) assert.match(nativeIcon(name),/^M /);
assert.match(indexSource,/private navigation\(\)[\s\S]*?this\.lineIcon\(label === '清单'[\s\S]*?\.accessibilityText\(label \+/);
assert.match(indexSource,/setKeyboardAvoidMode\(KeyboardAvoidMode\.RESIZE\)/);
assert.match(indexSource,/\.cachedCount\(1\)\.index\(this\.browseIndex\(\)\)/);
assert.match(indexSource,/this\.railSource !== days \|\| this\.railKey !== this\.browseKey/);
const luminance=color => {
  const values=color.slice(1).match(/../g).map(v=>parseInt(v,16)/255).map(v=>v<=0.04045?v/12.92:Math.pow((v+0.055)/1.055,2.4));
  return values[0]*0.2126+values[1]*0.7152+values[2]*0.0722;
};
const contrast=(a,b)=>{const l=[luminance(a),luminance(b)].sort((x,y)=>y-x);return (l[0]+0.05)/(l[1]+0.05)};
for(const bg of [NativeTone.surface,NativeTone.background,NativeTone.selected,NativeTone.quiet]) {
  assert(contrast(NativeTone.ink,bg)>=4.5);
  assert(contrast(NativeTone.secondary,bg)>=4.5);
  assert(contrast(NativeTone.accent,bg)>=4.5);
}
const countCache=new TaskViewCache();
let reads=0;
const dueDate='2027-02-05';
const completeDate='2027-02-06';
const fixture=[{...done,id:'a',dueDate,completedAt:new Date(2027,1,6,12).toISOString()}, {...done,id:'b',dueDate,completedAt:null}];
const counted=fixture.map(row=>new Proxy(row,{get(target,key){reads++;return target[key]}}));
assert.equal(countCache.count(counted,dueDate),1);
assert.equal(countCache.count(counted,dueDate,true),2);
assert.equal(countCache.completedOn(counted,completeDate),1);
const firstReads=reads;
for(let i=0;i<1000;i++){countCache.count(counted,dueDate);countCache.count(counted,dueDate,true);countCache.completedOn(counted,completeDate);}
assert.equal(reads,firstReads,'cached summary must not reread task rows');
fixture[1].completedAt=new Date(2027,1,6,15).toISOString();
countCache.invalidateTasks();
assert.equal(countCache.count(counted,dueDate),0);
assert.equal(countCache.completedOn(counted,completeDate),2);
console.log('PASS: native icon/navigation, IME safe layout, bounded swiper cache, semantic contrast, single-pass summary and mutation invalidation.');

// Packaged PNGs use explicit vp boxes, not device-specific Path coordinates.
for(const icon of icons){for(const tint of [NativeTone.ink,NativeTone.accent,NativeTone.secondary]){
  const id=nativeIconResource(icon,tint); assert.match(id,/^app\.media\.nav_/);
  const data=fs.readFileSync(path.join(__dirname,'../entry/src/main/resources/base/media',id.replace('app.media.','')+'.png'));
  assert.equal(data.readUInt32BE(16),96); assert.equal(data.readUInt32BE(20),96);
}}
assert.match(indexSource,/Image\(nativeIconResource\(name, tint\)\)[\s\S]*?objectFit\(ImageFit\.Contain\)/);
assert.doesNotMatch(indexSource,/Path\(\{ width: 24, height: 24, commands: nativeIcon/);
assert.match(indexSource,/今日到期已完成[\s\S]*?count\(this\.tasks, this\.today, true\)/);
console.log('PASS: density-safe packaged icons and consistent today-due progress label.');

const todaySummary = indexSource.slice(indexSource.indexOf('private todaySummary()'), indexSource.indexOf('private filters()'));
assert.match(todaySummary,/Stack\(\{ alignContent: Alignment\.Center \}\)[\s\S]*?Progress\(\{ value: this\.todayPercent\(\), total: 100, type: ProgressType\.Ring \}\)/);
assert.match(todaySummary,/Text\(this\.todayPercent\(\)\.toString\(\) \+ '%'\)/);
assert.doesNotMatch(todaySummary,/ProgressType\.Linear/);
assert.match(todaySummary,/accessibilityText\('今日到期任务完成率 /);
console.log('PASS: top summary circular progress and percentage.');

assert.match(todaySummary,/linearGradient\(\{ angle: 115, colors: \[\[NativeTone\.summaryStart, 0\], \[NativeTone\.summaryEnd, 1\]\] \}\)/);
assert.doesNotMatch(todaySummary,/backgroundColor\(NativeTone\.surface\)/);
assert.match(todaySummary,/Divider\(\)\.color\(NativeTone\.summaryDivider\)/);
for(const bg of [NativeTone.summaryStart, NativeTone.summaryEnd]){
  for(const fg of [NativeTone.ink, NativeTone.summarySecondary, NativeTone.accent]){
    assert(contrast(fg,bg)>=4.5,'header text must retain AA contrast on both gradient stops');
  }
}
assert(contrast(NativeTone.accent,NativeTone.summaryTrack)>=3);
console.log('PASS: tinted header gradient, separator and ring contrast.');

const sectionOf=(at,end)=>indexSource.slice(indexSource.indexOf('private '+at+'('),indexSource.indexOf('private '+end+'('));
assert.match(sectionOf('filters','copyTask'),/this\.filter === label \? NativeTone\.action : NativeTone\.quiet/);
assert.match(sectionOf('taskRow','calendarLunarLine'),/task\.completedAt \? NativeTone\.subduedSurface : NativeTone\.surface/);
assert.match(sectionOf('calendar','rememberOffset'),/this\.calendarWeek = false/);
assert.match(sectionOf('calendar','rememberOffset'),/this\.calendarWeek = true/);
assert.match(sectionOf('browseHeader','railLabel'),/backgroundColor\(NativeTone\.summaryStart\)/);
assert.match(sectionOf('settings','account'),/账号与同步[\s\S]*数据管理[\s\S]*应用与版本/);
assert.match(sectionOf('navigation','headerTitle'),/this\.changePage\(label\)/);
for(const fg of [NativeTone.ink,NativeTone.secondary,NativeTone.accent]) assert(contrast(fg,NativeTone.subduedSurface)>=4.5);
assert(contrast(NativeTone.onAction,NativeTone.action)>=4.5);
console.log('PASS: coherent main surfaces and settings grouping; navigation and calendar switches retained.');

// Routine cloud confirmation is no longer a permanent homepage row.
assert.match(indexSource,/if \(showMainSyncWarning\(this\.syncAuthRequired, this\.failed, this\.uploadError\)\) \{\s*this\.syncBar\(\)/);
assert.match(indexSource,/this\.settingRow\('同步状态', this\.syncStatusHeading\(\), AppSection\.SyncStatus\)/);
assert.match(indexSource,/this\.calendarView\.listToday\(this\.calendarEvents, this\.today, this\.calendarDisplay,/);
assert.match(indexSource,/this\.todayCalendarRows\.length > 0[\s\S]*?Text\('今日日程'\)[\s\S]*?this\.calendarEventRow\(event, this\.today\)/);
assert.doesNotMatch(todaySummary,/todayCalendarRows/);
console.log('PASS: routine sync status moved to settings, separate read-only today calendar section and independent task progress.');
