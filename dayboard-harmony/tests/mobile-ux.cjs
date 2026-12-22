// Run: node tests/mobile-ux.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const modules = {'@kit.ArkTS':{util:{TextDecoder:{create:label=>({decodeToString:bytes=>new TextDecoder(label).decode(bytes)})}}}};
function load(name) {
  const src = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages',name+'.ets'),'utf8');
  const output = ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2021}}).outputText;
  const exports={};
  new Function('require','exports',output)(id=>modules[id],exports);
  modules['./'+name]=exports;
  return exports;
}
const { TaskViewCache } = load('TaskViews');
const { HolidayCalendar } = load('Holidays');
const { syncNotice,syncFailureAdvice,copyTaskDraft } = load('MobileUx');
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
