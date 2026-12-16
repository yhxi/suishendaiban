const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(process.argv[2] || 'typescript');
const files = new Map();
const modules = {'@kit.BasicServicesKit': {}, '@kit.CoreFileKit': { fileIo: {
  accessSync: p => { if (!files.has(p)) throw { code: 13900002 }; return true; },
  readTextSync: p => files.get(p), openSync: p => ({ fd:p }), closeSync: () => {}, fsyncSync: () => {},
  writeSync: (p,v) => files.set(p,v), renameSync: (a,b) => { files.set(b,files.get(a)); files.delete(a); },
  OpenMode: { CREATE:1, WRITE_ONLY:2, TRUNC:4 }
}}};
function load(name) {
  const src = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages',name+'.ets'),'utf8');
  const js = ts.transpileModule(src,{compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}}).outputText;
  const exp = {};
  new Function('require','exports',js)(k=>modules[k],exp);
  return modules['./'+name] = exp;
}
const { FocusTimer } = load('FocusTimer');
const { FocusStorage } = load('FocusStorage');
const file = new FocusStorage('/mock','alpha');
const other = new FocusStorage('/mock','beta');
const timer = new FocusTimer();
assert.equal(timer.remainingMs(0),1500000);
assert.equal(timer.restMinutes(),5);
assert.equal(file.load(),null);
assert.equal(timer.configure(0,1),false);
assert.equal(timer.configure(1,181),false);
assert.equal(timer.configure(1.5,1),false);
assert.equal(timer.configure(2,1),true);
timer.start(1000);
timer.start(2000);
assert.equal(timer.configure(3,1),false);
file.save('a',timer.snapshot());
assert.equal(other.load(),null);
const running = new FocusTimer();
assert(running.restore(file.load().timer));
assert.equal(file.load().taskId,'a');
assert.equal(running.remainingMs(5500),115500);
running.pause(5500);
file.save('a',running.snapshot());
const paused = new FocusTimer();
assert(paused.restore(file.load().timer));
assert.equal(paused.status(),'paused');
assert.equal(paused.remainingMs(500000),115500);
assert.equal(paused.configure(3,1),false);
paused.start(500000);
assert.equal(paused.takeCompletion(615499),false);
assert.equal(paused.takeCompletion(900000),true);
assert.equal(paused.takeCompletion(900000),false);
assert.equal(paused.status(),'idle');
assert.equal(paused.mode(),'rest');
assert.equal(paused.remainingMs(900000),60000);
file.save('a',paused.snapshot());
const rest = new FocusTimer();
assert(rest.restore(file.load().timer));
assert.equal(rest.mode(),'rest');
rest.start(900000);
assert.equal(rest.takeCompletion(960000),true);
assert.equal(rest.status(),'idle');
assert.equal(rest.mode(),'focus');
assert.equal(rest.configure(180,180),true);
assert.equal(rest.remainingMs(),10800000);
assert.equal(rest.restore({...rest.snapshot(),available:-5}),false);
rest.releaseTask();
assert.equal(rest.mode(),'focus');
console.log('Custom durations, account storage, active and paused restore, one-shot phase end passed');
