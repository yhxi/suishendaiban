// Run: node tests/sync-queue.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const files = new Map(); let writes=0;
class ArkEncoder { encodeInto(s) { return new TextEncoder().encode(s); } }
const modules = {
  '@kit.ArkTS': { util: { TextEncoder: ArkEncoder, generateRandomUUID: () => require('node:crypto').randomUUID() } },
  '@kit.CoreFileKit': { fileIo: {
    accessSync: p => files.has(p), readTextSync: p => files.get(p),
    openSync: p => ({ fd: p }),
    writeSync: (p, bytes) => { writes++; files.set(p, Buffer.from(bytes).toString()); return bytes.byteLength; },
    fsyncSync: () => {}, closeSync: () => {},
    renameSync: (from, to) => { files.set(to, files.get(from)); files.delete(from); },
    open: async p => ({fd:p}), write: async (p, bytes) => {writes++;files.set(p, Buffer.from(bytes).toString());return bytes.byteLength;},
    fsync: async () => {}, close: async () => {}, rename: async (from,to) => {files.set(to,files.get(from));files.delete(from);},
    OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 }
  } },
  '@kit.AssetStoreKit': {}, '@kit.RemoteCommunicationKit': {}
};
function compile(name) {
  const location = path.join(__dirname, '../entry/src/main/ets/sync', name + '.ets');
  const src = fs.readFileSync(location, 'utf8');
  const output = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const exports = {};
  new Function('require', 'exports', output)(id => modules[id], exports);
  modules['./' + name] = exports;
  return exports;
}
const { CloudHttpError, LOGIN_REQUIRED } = compile('Cloud');
const { TaskStore } = compile('TaskStore');
const { SyncEngine } = compile('SyncEngine');
const account = '00000000-0000-0000-0000-000000000001';
const row = (id, title) => ({
  id, title, dueDate: null, notes: '', priority: 0, createdAt: '2026-01-01T00:00:00Z', updatedAt: '', completedAt: null
});
const change = (taskId, title, kind = 'add') => ({ taskId, kind, fields: { title }, time: '2026-01-01T00:00:00Z' });
const snap = (revision, tasks) => ({ revision, tasks, windows: null, harmony: null });


const stamp = '2026-12-15T10:00:00Z';
const full = (rev, rows, lists=[]) => ({...snap(rev, rows),lists,archiveSupported:true,incrementalSupported:true,tagsSupported:true,repeatWorkdaysSupported:true});
const delta = (from, rev, rows=[], removed=[], lists=[]) => ({...full(rev, rows, lists),delta:true,baseRevision:from,removedTaskIds:removed});
const done = {...row('done','Done'), completedAt: stamp, archivedAt:null, repeat:'monthly', repeatAnchor:31,dueDate:'2026-12-31'};
const other = {...row('other','Other'), archivedAt:null};
const list={id:'work',name:'Work'};

async function check(){
  let store = new TaskStore('/new-feature',account);
  store.accept(full(1,[done,other],[list]));
  assert.equal(store.deltaBase,1);
  assert.equal(store.archiveSupport,true);
  assert.equal(await store.archiveTasks(['done','other'],true),0);
  assert.equal(store.pendingCount,0);
  assert.equal(await store.archiveTasks(['done'],true),1);
  assert.ok(store.visible().find(t=>t.id==='done').archivedAt);
  assert.equal(store.visible().find(t=>t.id==='done').repeatAnchor,31);
  // Unconfirmed optimistic archive persists over restart and unrelated remote change.
  store = new TaskStore('/new-feature',account);
  assert.equal(store.next().fields.archived,true);
  const archived={...done,archivedAt:stamp,updatedAt:stamp};
  store.accept(delta(1,2,[{...other,title:'remote'}],[],[list]));
  assert.ok(store.visible().find(t=>t.id==='done').archivedAt);
  assert.equal(store.visible().find(t=>t.id==='other').title,'remote');
  store.accept(delta(2,3,[archived],[],[list]),store.next());
  assert.equal(store.pendingCount,0);
  assert.equal(store.visible().find(t=>t.id==='done').archivedAt,stamp);
  assert.equal(await store.archiveTasks(['done'],false),1);
  assert.equal(store.visible().find(t=>t.id==='done').archivedAt,null);
  store.accept(delta(3,4,[done],[],[list]),store.next());
  store.accept(delta(4,5,[archived],[],[list]));
  store.enqueue({kind:'complete',taskId:'done',completed:false,fields:{},time:stamp});
  assert.equal(store.visible().find(t=>t.id==='done').archivedAt,null);
  assert.equal(store.visible().find(t=>t.id==='done').completedAt,null);
  store.accept(delta(5,6,[{...done,completedAt:null}],[],[list]),store.next());
  let n=writes;
  store.accept(delta(6,6,[],[],[list]));
  assert.equal(writes,n,'idle unchanged delta does not rewrite JSON');
  assert.equal(store.visible().length,2);
  assert.throws(()=>store.accept(delta(1,8,[],['other'],[list])),/base mismatch/);
  assert.equal(store.visible().length,2);
  assert.throws(()=>store.accept(delta(6,7,[done],['done'],[list])),/base mismatch/);
  store.accept(delta(6,7,[],['other'],[]));
  assert.equal(store.visible().length,1); assert.equal(store.lists.length,0);
  // Capability information can disappear on a legacy server; full snapshot still loads.
  store.accept(snap(8,[done]));
  assert.equal(store.deltaBase,undefined);
  assert.equal(store.archiveSupport,false);
  assert.equal(await store.archiveTasks(['done'],true),0);

  // A rejected archive stays visible as the currently confirmed unarchived record.
  store.accept(full(9,[done,other]));
  await store.archiveTasks(['done'],true);
  store.reject(store.next(),409);
  assert.equal(store.visible().find(t=>t.id==='done').archivedAt,null);
  assert.equal(store.failedCount,1);
  assert.equal(store.failedDetails()[0].archived,true);
  assert.equal(store.cancelRejectedArchive(store.failedDetails()[0]),true);
  assert.equal(store.pendingCount,0);

  // Mutation response base mismatch falls back to full pull without reapplying mutation.
  const queued=new TaskStore('/delta-fallback',account);
  queued.accept(full(1,[other,done]));
  queued.enqueue({kind:'edit',taskId:'other',time:stamp,fields:{title:'changed'}});
  let edits=0; const pulls=[];
  const api={
    edit:async(id,fields,basis,since)=>{edits++; assert.equal(since,1);return delta(0,2);},
    tasks:async(since)=>{pulls.push(since); return since===undefined?full(2,[done,{...other,title:'changed'}]):delta(2,2);},
    seen:async(rev)=>({revision:rev,harmony:{revision:rev}})
  };
  await SyncEngine.run(api,queued,()=>true,()=>{});
  assert.equal(edits,1);assert.deepEqual(pulls,[undefined,2]);assert.equal(queued.pendingCount,0);
  assert.equal(queued.visible().find(t=>t.id==='other').title,'changed');
  assert.equal(queued.visible().find(t=>t.id==='done').repeatAnchor,31);

  // Exercise the actual request construction; old servers never receive ?since before capability negotiation.
  const cloud=new (modules['./Cloud'].Cloud)('');
  const requests=[];
  cloud.request=async(method,path,body)=>{requests.push({method,path,body:body&&JSON.parse(body)});return JSON.stringify(full(2,[]));};
  await cloud.tasks(); await cloud.tasks(9); await cloud.edit('abc',{archived:true,repeatAnchor:31,repeat:'monthly'},undefined,9);
  await cloud.add('abc',{repeat:'monthly',repeatAnchor:31},9);
  assert.deepEqual(requests.map(x=>x.path),['/v1/tasks','/v1/tasks?since=9','/v1/tasks/abc?since=9','/v1/tasks?since=9']);
  assert.equal(requests[2].body.archived,true);assert.equal(requests[2].body.repeatAnchor,31);assert.equal(requests[3].body.repeatAnchor,31);

  // Month grouping retains completion date, not date of archiving.
  const views=compile('../pages/TaskViews'); modules['./TaskViews']=views;
  const {archiveMonths}=compile('../pages/ArchiveViews');
  const groups=archiveMonths([done,other],[{...archived,id:'old',completedAt:'2026-11-15T10:00:00Z',archivedAt:stamp}]);
  assert.deepEqual(groups.map(g=>[g.key,g.completed.length,g.archived.length]),[['2026-12',1,0],['2026-11',0,1]]);

  // Benchmark the authoritative-state projection on a large local fixture.
  const {performance}=require('node:perf_hooks');
  const long=new TaskStore('/large-cache',account);
  const fixture=Array.from({length:3000},(_,i)=>({...row(String(i),'Task '+i),archivedAt:null}));
  long.accept(full(1,fixture));
  const initial=long.visible(); let t=performance.now();
  for(let i=0;i<200;i++)assert.equal(long.visible().length,3000);
  const duration=(performance.now()-t)/200;
  const edited={...fixture[10],title:'Changed'};
  long.accept(delta(1,2,[edited]));
  assert.equal(long.visible().find(x=>x.id==='10').title,'Changed');
  assert.strictEqual(long.visible().find(x=>x.id==='11'),initial.find(x=>x.id==='11'),'stable unchanged task object');
  // Mutating returned list order never contaminates the cached array.
  const reversed=long.visible().reverse();assert.notEqual(long.visible()[0].id,reversed[0].id);
  console.log('PASS: archive/restore, old-server fallback, optimistic overlay, no-op delta, removal, mismatch fallback, backup anchor, month grouping; cached 3000-row projection '+duration.toFixed(4)+' ms (Node fixture, not phone).');
}
check().catch(error=>{console.error(error);process.exitCode=1;});
