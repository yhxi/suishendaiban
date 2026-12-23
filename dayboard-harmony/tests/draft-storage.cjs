// Run: node tests/draft-storage.cjs <path-to-SDK-typescript.js>
const assert=require('node:assert/strict'), fs=require('node:fs'), path=require('node:path');
const ts=require(path.resolve(process.argv[2]));
const files=new Map();
let failRead=false, failWrite=false, failFsync=false, failRename=false, writes=0;
const modules={
  '@kit.ArkTS':{util:{TextEncoder:class {encodeInto(s){return new TextEncoder().encode(s)}}}},
  '@kit.CoreFileKit':{fileIo:{
    readTextSync:p=>{if(failRead)throw {code:13900012};if(!files.has(p))throw {code:13900002};return files.get(p)},
    openSync:p=>{files.set(p,'');return {fd:p}},
    writeSync:(p,bytes)=>{writes++;const buffer=Buffer.from(bytes);files.set(p,failWrite?buffer.subarray(0,1).toString('utf8'):buffer.toString('utf8'));return failWrite?1:buffer.byteLength},
    fsyncSync:()=>{if(failFsync)throw Error('fsync')},
    closeSync:()=>{},
    renameSync:(a,b)=>{if(failRename)throw Error('rename');files.set(b,files.get(a));files.delete(a)},
    OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4}
  }}
};
const src=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/DraftStorage.ets'),'utf8');
const code=ts.transpileModule(src,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
const exportsObj={};
new Function('require','exports',code)(id=>modules[id],exportsObj);
const {DraftStorage}=exportsObj;
const open=(account='person/a')=>new DraftStorage('/mock',account);
const quick='/mock/quick-draft-person%2Fa.json', editor='/mock/editor-draft-person%2Fa.json';
const a=open();
assert.equal(a.loadQuick(),'');
assert.equal(a.loadEditor(),null);
const draft={taskId:'task',baseUpdatedAt:'2026-12-23T05:01:00Z',title:'未保存🐾',notes:'记录\n一二',tags:'#甲',priority:2,date:'2026-12-25',listId:'list-1',repeat:'monthly',workdays:false,monthAnchor:25,reminder:'09:05',copy:false};
a.saveQuick('临时待办🐶');
a.saveEditor(draft);
assert.equal(open().loadQuick(),'临时待办🐶');
assert.deepEqual(open().loadEditor(),draft);
assert.equal(open('person/b').loadQuick(),'');
assert.equal(open('person/b').loadEditor(),null);
assert(files.has(quick)&&files.has(editor));
const oldWrites=writes;
a.saveEditor(draft);
a.saveQuick('临时待办🐶');
assert.equal(writes,oldWrites,'identical content does not fsync again');
for(const failure of ['write','fsync','rename']){
  failWrite=failure==='write';failFsync=failure==='fsync';failRename=failure==='rename';
  assert.throws(()=>a.saveQuick('更新'));
  assert.throws(()=>a.saveEditor({...draft,title:'变更'}));
  failWrite=failFsync=failRename=false;
  assert.equal(open().loadQuick(),'临时待办🐶','partial operation leaves last committed file');
  assert.deepEqual(open().loadEditor(),draft);
}
const recovered=open();
recovered.saveQuick('再试一次');
recovered.saveEditor({...draft,notes:'修改'});
assert.equal(open().loadQuick(),'再试一次');
assert.equal(open().loadEditor().notes,'修改');
assert.throws(()=>recovered.saveEditor({...draft,monthAnchor:0}));
assert.throws(()=>recovered.saveEditor({...draft,reminder:'27:00'}));
assert.throws(()=>recovered.saveEditor({...draft,baseUpdatedAt:''}));
files.set(quick,'{corrupt');
files.set(editor,'{"version":1,"draft":{"title":"oops"}}');
assert.equal(open().loadQuick(),'');
assert.equal(open().loadEditor(),null);
failRead=true;
assert.throws(()=>open().loadQuick());
assert.throws(()=>open().loadEditor());
failRead=false;
const b=open();
b.saveQuick('临时');
b.saveEditor({...draft,taskId:'',baseUpdatedAt:'',copy:true});
assert.equal(open().loadEditor().copy,true);
b.clearQuick();
b.clearEditor();
assert.equal(open().loadQuick(),'');
assert.equal(open().loadEditor(),null);
assert.equal(open('person/b').loadEditor(),null);
console.log('PASS: per-account quick and editor draft protection, Unicode, malformed data, atomic partial writes and clearing.');
