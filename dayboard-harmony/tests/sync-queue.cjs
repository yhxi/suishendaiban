// Run: node tests/sync-queue.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const files = new Map();
class ArkEncoder { encodeInto(s) { return new TextEncoder().encode(s); } }
const modules = {
  '@kit.ArkTS': { util: { TextEncoder: ArkEncoder, generateRandomUUID: () => require('node:crypto').randomUUID() } },
  '@kit.CoreFileKit': { fileIo: {
    accessSync: p => files.has(p), readTextSync: p => files.get(p),
    openSync: p => ({ fd: p }),
    writeSync: (p, bytes) => { files.set(p, Buffer.from(bytes).toString()); return bytes.byteLength; },
    fsyncSync: () => {}, closeSync: () => {},
    renameSync: (from, to) => { files.set(to, files.get(from)); files.delete(from); },
    open: async p => ({fd:p}), write: async (p, bytes) => {files.set(p, Buffer.from(bytes).toString());return bytes.byteLength;},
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
const { describeSyncProblem } = compile('../pages/MobileUx');
const { SyncCadence } = compile('../pages/SyncCadence');
const account = '00000000-0000-0000-0000-000000000001';
const row = (id, title) => ({
  id, title, dueDate: null, notes: '', priority: 0, createdAt: '2026-01-01T00:00:00Z', updatedAt: '', completedAt: null
});
const change = (taskId, title, kind = 'add') => ({ taskId, kind, fields: { title }, time: '2026-01-01T00:00:00Z' });
const snap = (revision, tasks) => ({ revision, tasks, windows: null, harmony: null });

async function checkOfflineNotice() {
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Index.ets'), 'utf8');
  const methods = ['sync', 'refresh'].map(name => {
    const start = source.indexOf(`  private async ${name}(`);
    assert.notEqual(start, -1);
    return source.slice(start, source.indexOf('\n  }', start) + 4);
  });
  const code = ts.transpileModule(`class Index { ${methods.join('\n')} }`, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const Index = new Function('SyncEngine', 'LOGIN_REQUIRED', 'describeSyncProblem', `${code}\nreturn Index;`)(
    SyncEngine, LOGIN_REQUIRED, describeSyncProblem);
  const index = new Index();
  const state = { revision: 2, windows: { revision: 2 }, harmony: { revision: 2 } };
  let failure = new Error('offline');
  let pulls = 0;
  Object.assign(index, {
    syncCadence: new SyncCadence(),
    cloud: { tasks: async () => { pulls++; if (failure) throw failure; return state; }, seen: async () => state },
    store: { next: () => undefined, waitForLocalWrite: async () => {}, accept: () => {}, revision: 2 },
    display: () => {}, syncState: state, uploadError: '', consecutiveSyncFailures: 0
  });
  await Promise.all([index.refresh(), index.refresh(true), index.refresh()]);
  assert.equal(pulls, 1);
  assert.equal(index.syncState, state);
  assert.match(index.lastSyncProblem, /没有得到云端确认/);
  await index.refresh();
  assert.equal(index.uploadError, '');
  await index.refresh();
  assert.equal(index.uploadError, '暂未连接云端');
  failure = null;
  await index.refresh();
  assert.equal(index.uploadError, '');
  assert.equal(index.syncState, state);
  assert.equal(index.lastSyncProblem, '');
  failure = new Error('offline');
  await index.refresh();
  assert.equal(index.uploadError, '');
  failure = Object.assign(new Error('Timeout was reached'), {code: 1007900028});
  await index.refresh();
  assert.equal(index.lastSyncProblem, '云端请求超时');
  assert.equal(index.lastSyncDiagnostic, '1007900028');
  assert.equal(index.uploadError, '');
  failure = new Error(LOGIN_REQUIRED);
  await index.refresh();
  assert.equal(index.syncAuthRequired, true);
  assert.equal(index.lastSyncDiagnostic, '');
}

async function checkLocalEditOrder() {
  const localStore = new TaskStore('/local-edits', account);
  const initial = { ...row('local', 'Initial'), dueDate: '2026-12-20' };
  localStore.accept(snap(1, [initial]));
  const indexSource = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Index.ets'), 'utf8');
  const start = indexSource.indexOf('  private scheduleLocalFollowup(');
  const method = indexSource.slice(start, indexSource.indexOf('\n  }', start) + 4);
  const compiled = ts.transpileModule(`class Index { ${method} }`, {compilerOptions: {target: ts.ScriptTarget.ES2020}}).outputText;
  const Index = new Function(`${compiled}\nreturn Index;`)();
  const index = new Index();
  let frameFinished;
  const frame = new Promise(resolve => { frameFinished = resolve; });
  const inFlight = [];
  let revision = 1;
  let cloudTask = initial;
  let sendFirst;
  const firstResponse = new Promise(resolve => { sendFirst = resolve; });
  let upload;
  const api = {
    edit: async (_id, fields, base) => {
      assert.equal(base.dueDate, cloudTask.dueDate);
      inFlight.push(fields.dueDate);
      if (inFlight.length === 1) await firstResponse;
      cloudTask = { ...cloudTask, ...fields };
      return snap(++revision, [cloudTask]);
    },
    tasks: async () => snap(revision, [cloudTask]),
    seen: async () => ({ revision, harmony: { revision }, windows: { revision } })
  };
  Object.assign(index, {
    syncCadence: new SyncCadence(),
    store: localStore, localChangePreviews: [], afterLocalFrame: () => frame, updateWidget() {}, reconcileReminders() {},
    refresh: () => { upload = SyncEngine.run(api, localStore, () => true, () => {
      assert.equal(localStore.visible()[0].dueDate, '2026-12-23');
    }); }
  });
  const edit = (dueDate, time) => localStore.enqueue({kind: 'edit', taskId: initial.id, time, fields: { dueDate }});
  edit('2026-12-21', '2026-12-20T00:00:01Z');
  index.scheduleLocalFollowup(localStore);
  assert.equal(localStore.visible()[0].dueDate, '2026-12-21');
  assert.deepEqual(inFlight, []);
  frameFinished();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(inFlight, ['2026-12-21']);
  edit('2026-12-22', '2026-12-20T00:00:02Z');
  edit('2026-12-23', '2026-12-20T00:00:03Z');
  assert.equal(localStore.visible()[0].dueDate, '2026-12-23');
  assert.equal(new TaskStore('/local-edits', account).visible()[0].dueDate, '2026-12-23');
  sendFirst();
  await upload;
  assert.deepEqual(inFlight, ['2026-12-21', '2026-12-22', '2026-12-23']);
  assert.equal(localStore.pendingCount, 0);
}

(async () => {
  await checkOfflineNotice();
  await checkLocalEditOrder();
  files.set('/mock/tasks-' + account + '.json', JSON.stringify({
    version: 1, tasks: [], pending: [change('a', 'A'), change('a', 'Amend', 'edit'), change('b', 'B')]
  }));
  let store = new TaskStore('/mock', account);
  let tasks = [], rev = 0, firstAck = true, aAllowed = false;
  const attempts = [];
  const api = {
    add: async (id, fields) => {
      attempts.push(id);
      if (id === 'a' && !aAllowed) throw new CloudHttpError(409, true);
      tasks = tasks.concat(row(id, fields.title));
      return snap(++rev, tasks);
    },
    edit: async (id, fields) => {
      attempts.push(id + ' edit');
      tasks = tasks.map(t => t.id === id ? row(id, fields.title) : t);
      return snap(++rev, tasks);
    },
    tasks: async () => snap(rev, tasks),
    seen: async wanted => {
      if (firstAck) {
        firstAck = false;
        tasks = tasks.concat(row('c', 'C'));
        return { revision: ++rev, harmony: { revision: wanted }, windows: { revision: rev } };
      }
      return { revision: rev, harmony: { revision: rev }, windows: { revision: rev } };
    }
  };
  const seen = state => { if (state) assert.equal(state.revision, store.revision); };
  await SyncEngine.run(api, store, () => true, seen);
  assert.deepEqual(attempts, ['a', 'b']);
  assert.equal(store.failedCount, 1);
  assert.deepEqual(store.failedDetails().map(({taskId,title,kind,status})=>[taskId,title,kind,status]),
    [['a','A','add',409]]);
  assert.equal(store.pendingCount, 2);
  assert.equal(store.revision, 2);
  assert.equal(store.visible().find(t => t.id === 'a').title, 'Amend');
  store = new TaskStore('/mock', account);
  assert.equal(store.failedCount, 1);
  assert.deepEqual(store.failedDetails().map(({taskId,title,kind,status})=>[taskId,title,kind,status]),
    [['a','A','add',409]]);
  assert.equal(store.next(), undefined);
  assert.equal(store.revision, 2);
  store.retryFailed();
  aAllowed = true;
  await SyncEngine.run(api, store, () => true, seen);
  assert.deepEqual(attempts, ['a', 'b', 'a', 'a edit']);
  assert.equal(store.pendingCount, 0);
  assert.deepEqual(store.failedDetails(), []);
  assert.equal(tasks.find(t => t.id === 'a').title, 'Amend');
  store.enqueue(change('z', 'Z'));
  for (const error of [new CloudHttpError(429, true), new CloudHttpError(503, true),
    new CloudHttpError(404, false), new Error('offline')]) {
    await assert.rejects(() => SyncEngine.run({ ...api, add: async () => { throw error; } },
      store, () => true, seen), e => e === error);
    assert.equal(store.failedCount, 0);
    assert.equal(store.next().taskId, 'z');
  }
  assert.throws(() => store.accept(snap(0, [])));
  assert.equal(store.listSupport, false);
  store.accept({...snap(store.revision + 1, tasks), lists: [{id:'work',name:'Work'}]});
  store.enqueue({ ...change('z', 'Z'), kind:'edit', fields:{listId:'work',repeat:'weekly',dueDate:'2026-12-15'} });
  store = new TaskStore('/mock', account);
  assert.equal(store.listSupport, true);
  assert.deepEqual(store.lists, [{id:'work',name:'Work'}]);
  assert.equal(store.visible().find(t => t.id === 'z').listId, 'work');
  assert.equal(store.visible().find(t => t.id === 'z').repeat, 'weekly');
  store.enqueue({ ...change('z', 'Z'), kind:'edit', fields:{listId:null,repeat:'none'} });
  assert.equal(store.visible().find(t => t.id === 'z').listId, null);
  assert.equal(store.visible().find(t => t.id === 'z').repeat, 'none');
  console.log('PASS: v1 migration, retained optimistic changes, same-ID ordering, independent flush, restart, retry, ack race, transient errors, stale snapshot');
})().then(localListAndAsyncDate).then(immediateOperations).catch(error => { console.error(error); process.exitCode = 1; });

async function localListAndAsyncDate() {
  const store = new TaskStore('/async-list',account);
  const source = {...row('local-test','test'),dueDate:'2026-12-22',tags:['项目','工作'],listId:'existing'};
  store.accept({...snap(1,[source]),lists:[{id:'existing',name:'Work'}],tagsSupported:true});
  assert.equal(store.tagsSupport,true);
  await assert.rejects(()=>store.createList(' work '), /已有同名清单/);
  assert.equal(store.pendingCount,0);
  await store.createList('学习');
  assert.equal(store.lists.at(-1).name,'学习');
  await assert.rejects(()=>store.createList(' 学习 '),/已有同名清单/);
  const restored = new TaskStore('/async-list',account);
  assert.equal(restored.lists.at(-1).name,'学习');
  let release; const gate=new Promise(r=>release=r);
  const io=modules['@kit.CoreFileKit'].fileIo, original=io.fsync;
  io.fsync=()=>gate;
  const write=store.enqueueAsync({kind:'edit',taskId:source.id,time:'2026-12-22T08:00:00Z',fields:{dueDate:'2026-12-25'}});
  let finished=false; const waiting=store.waitForLocalWrite().then(()=>finished=true);
  await Promise.resolve(); assert.equal(finished,false);
  assert.throws(()=>store.accept({...snap(2,[source]),lists:[]}),/本机正在保存/);
  release(); await write; await waiting; io.fsync=original;
  assert.equal(store.visible()[0].dueDate,'2026-12-25');
  assert.equal(new TaskStore('/async-list',account).visible()[0].dueDate,'2026-12-25');

  assert.deepEqual(store.visible()[0].tags,['项目','工作']);
  await store.renameList('existing','项目');
  assert.equal(store.lists.find(list=>list.id==='existing').name,'项目');
  await assert.rejects(()=>store.renameList('existing','学习'),/已有同名清单/);
  await store.removeList('existing');
  assert.equal(store.lists.some(list=>list.id==='existing'),false);
  assert.equal(store.visible()[0].listId,null);
  await store.enqueueAsync({kind:'edit',taskId:source.id,time:'2026-12-22T08:00:10Z',fields:{tags:['家里','工作']}});
  const restoredAgain=new TaskStore('/async-list',account);
  assert.equal(restoredAgain.visible()[0].listId,null);
  assert.deepEqual(restoredAgain.visible()[0].tags,['家里','工作']);
  assert.equal(restoredAgain.tagsSupport,true);
  const race = new TaskStore('/race-list',account);
  race.accept({...snap(1,[]),lists:[],tagsSupported:true});
  await race.createList('竞争');
  const rejectedAdd=race.next();
  race.reject(rejectedAdd,409,'listName');
  assert.match(race.lists[0].name,/待处理/);
  race.accept({...snap(2,[]),lists:[{id:'remote',name:'竞争'}],tagsSupported:true});
  assert.equal(race.failedCount,1);
  await assert.rejects(()=>race.renameList(rejectedAdd.taskId,'竞争'),/已有同名清单/);
  await race.renameList(rejectedAdd.taskId,'新名字');
  assert.equal(race.failedCount,0);
  assert.equal(race.next().fields.title,'新名字');
  assert.equal(race.lists.find(x=>x.id===rejectedAdd.taskId).name,'新名字');

  const operations=[];
  let cloudRows=[source], cloudLists=[{id:'existing',name:'Work'}], rev=1;
  const snapshot=()=>({...snap(rev,cloudRows),lists:cloudLists,tagsSupported:true});
  const api={
    saveList:async(id,name,create)=>{ operations.push(create?'add-list':'rename-list');
      cloudLists=create?cloudLists.concat({id,name}):cloudLists.map(x=>x.id===id?{id,name}:x); rev++;return snapshot(); },
    removeList:async(id)=>{operations.push('remove-list');cloudLists=cloudLists.filter(x=>x.id!==id);
      cloudRows=cloudRows.map(x=>x.listId===id?{...x,listId:null}:x);rev++;return snapshot();},
    edit:async(id,fields)=>{operations.push(fields.tags?'tags':'date');cloudRows=cloudRows.map(x=>x.id===id?{...x,...fields}:x);rev++;return snapshot();},
    tasks:async()=>snapshot(),seen:async()=>({revision:rev,harmony:{revision:rev},windows:{revision:rev}})
  };
  await SyncEngine.run(api,restoredAgain,()=>true,()=>{});
  assert.deepEqual(operations,['add-list','date','rename-list','remove-list','tags']);
  assert.equal(restoredAgain.pendingCount,0);
  assert.equal(restoredAgain.visible()[0].listId,null);
  assert.deepEqual(restoredAgain.visible()[0].tags,['家里','工作']);
  console.log('PASS: local list operations upload in order, tags round-trip, duplicate collision recovery and date commit');
}

async function immediateOperations() {
  const store=new TaskStore('/instant-operations',account);
  const base={...row('old','原任务'),dueDate:'2026-12-22',listId:'work'};
  store.accept({...snap(1,[base]),lists:[{id:'work',name:'工作'}]});
  const source=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/Index.ets'),'utf8');
  const start=source.indexOf('  private async commitLocalChange(');
  const method=source.slice(start,source.indexOf('\n  }',start)+4);
  const compiled=ts.transpileModule('class Index { '+method+' }',{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText;
  const Index=new Function(compiled+'\nreturn Index;')();
  Index.prototype.markLocalTiming=()=>{};
  const index=new Index();
  let frame;
  index.store=store; index.localChangePreviews=[]; index.localSaveTail=Promise.resolve();
  index.display=()=>{index.tasks=store.visible(undefined,index.localChangePreviews);};
  const ops=[
    {kind:'add',taskId:'new',time:'2026-12-22T08:00:00Z',fields:{title:'新增',listId:'work'}},
    {kind:'edit',taskId:'new',time:'2026-12-22T08:00:01Z',fields:{dueDate:'2026-12-24',priority:2,listId:null}},
    {kind:'complete',taskId:'new',time:'2026-12-22T08:00:02Z',fields:{},completed:true}
  ];
  for(const op of ops) {
    index.afterLocalFrame=()=>new Promise(r=>frame=r);
    const count=store.pendingCount;
    const result=index.commitLocalChange(store,op);
    assert.equal(store.pendingCount,count,'must render before durable enqueue');
    const preview=index.tasks.find(x=>x.id==='new');
    if(op.kind==='add') assert.equal(preview.title,'新增');
    if(op.kind==='edit') assert.deepEqual([preview.dueDate,preview.priority,preview.listId],['2026-12-24',2,null]);
    if(op.kind==='complete') assert.equal(preview.completedAt,op.time);
    store.accept({...snap(store.revision+1,[base]),lists:[{id:'work',name:'工作'}]});
    index.display();
    assert.deepEqual(index.tasks.find(x=>x.id==='new'),preview,'older remote snapshot must not revert preview');
    await Promise.resolve(); frame(); assert.equal(await result,true);
    assert.equal(store.pendingCount,count+1);
    assert.deepEqual(new TaskStore('/instant-operations',account).visible(),index.tasks);
  }
  const io=modules['@kit.CoreFileKit'].fileIo;
  const fsync=io.fsync;
  index.afterLocalFrame=async()=>{};
  const oldRows=store.visible();
  io.fsync=async()=>{throw new Error('injected disk failure');};
  const result=index.commitLocalChange(store,{kind:'edit',taskId:'new',time:'2026-12-22T08:00:03Z',fields:{priority:1}});
  assert.equal(index.tasks.find(x=>x.id==='new').priority,1);
  assert.equal(await result,false);
  io.fsync=fsync;
  assert.deepEqual(index.tasks,oldRows);
  const listAdd={kind:'list-add',taskId:'quick-list',time:'2026-12-22T08:00:04Z',fields:{title:'快速分类'}};
  assert.equal(store.visibleLists(listAdd).at(-1).name,'快速分类');
  assert(!store.lists.some(x=>x.id==='quick-list'));
  await store.createList('快速分类',listAdd.taskId);
  assert(store.lists.some(x=>x.id==='quick-list'));
  const listDelete={kind:'list-remove',taskId:'work',time:'2026-12-22T08:00:05Z',fields:{}};
  assert.equal(store.visible(listDelete).find(x=>x.id==='old').listId,null);
  assert.equal(store.visibleLists(listDelete).some(x=>x.id==='work'),false);
  assert.equal(store.visible().find(x=>x.id==='old').listId,'work');
  const workdays=new TaskStore('/workdays',account);
  workdays.accept({...snap(1,[{...base,repeat:'daily',repeatWorkdays:true}]),lists:[],repeatWorkdaysSupported:true});
  assert.equal(workdays.repeatWorkdaysSupport,true);
  workdays.enqueue({kind:'edit',taskId:base.id,time:'2026-12-22T12:00:00Z',fields:{title:'改标题'}});
  assert.equal(workdays.visible()[0].repeatWorkdays,true);
  workdays.enqueue({kind:'edit',taskId:base.id,time:'2026-12-22T12:01:00Z',fields:{repeatWorkdays:false}});
  assert.equal(workdays.visible()[0].repeatWorkdays,false);
  assert.equal(new TaskStore('/workdays',account).repeatWorkdaysSupport,true);
  workdays.enqueue({kind:'edit',taskId:base.id,time:'2026-12-22T12:02:00Z',fields:{repeat:'weekly'}});
  assert.equal(workdays.visible()[0].repeatWorkdays,undefined);
  const stress=new TaskStore('/stress-queued',account);
  let remote=Array.from({length:12},(_,i)=>({...row('stress-'+i,'task '+i),dueDate:'2026-12-22'}));
  let rev=1;
  stress.accept({...snap(rev,remote),lists:[]});
  const busyIndex=new Index();
  busyIndex.store=stress; busyIndex.localChangePreviews=[]; busyIndex.localSaveTail=Promise.resolve();
  busyIndex.display=()=>{busyIndex.tasks=stress.visible(undefined,busyIndex.localChangePreviews);};
  let firstFrame;
  const firstGate=new Promise(resolve=>firstFrame=resolve);
  busyIndex.afterLocalFrame=()=>firstGate;
  let writeCalls=0;
  io.fsync=async()=>{if(++writeCalls===17)throw Error('injected failure midway');};
  const changes=Array.from({length:60},(_,i)=>({kind:'edit',taskId:'stress-'+(i%12),
    time:new Date(Date.UTC(2026,11,22,8,0,i)).toISOString(),fields:{dueDate:'2026-12-'+(23+Math.floor(i/12))}}));
  const jobs=changes.map(item=>busyIndex.commitLocalChange(stress,item));
  assert.equal(stress.pendingCount,0);
  assert.equal(busyIndex.localChangePreviews.length,60);
  assert(busyIndex.tasks.every(item=>item.dueDate==='2026-12-27'));
  stress.accept({...snap(++rev,remote),lists:[]}); busyIndex.display();
  assert(busyIndex.tasks.every(item=>item.dueDate==='2026-12-27'));
  firstFrame();
  const outcomes=await Promise.all(jobs); io.fsync=fsync;
  assert.equal(outcomes.filter(Boolean).length,59);
  assert.equal(outcomes[16],false);
  assert.equal(stress.pendingCount,59);
  assert.equal(busyIndex.localChangePreviews.length,0);
  assert(stress.visible().every(item=>item.dueDate==='2026-12-27'));
  assert.deepEqual(new TaskStore('/stress-queued',account).visible(),stress.visible());
  let applied=0;
  const snapshot=()=>({...snap(rev,remote),lists:[]});
  const offlineApi={edit:async()=>{throw Error('offline');},tasks:async()=>snapshot(),seen:async()=>snapshot()};
  await assert.rejects(()=>SyncEngine.run(offlineApi,stress,()=>true,()=>{}),/offline/);
  assert.equal(stress.pendingCount,59);
  const reconnectApi={...offlineApi,edit:async(id,fields,base)=>{
    assert.equal(remote.find(item=>item.id===id).dueDate,base.dueDate);
    remote=remote.map(item=>item.id===id?{...item,...fields}:item);applied++;rev++;
    return snapshot();
  },seen:async()=>({...snapshot(),harmony:{revision:rev}})};
  await SyncEngine.run(reconnectApi,stress,()=>true,()=>{});
  assert.equal(applied,59);assert.equal(stress.pendingCount,0);
  assert.equal(remote.length,12);assert(remote.every(item=>item.dueDate==='2026-12-27'));
  console.log('PASS: 60 concurrent UI edits, injected 17th disk failure, restart, offline retry and ordered remote edit bases.');
  console.log('PASS: add, edit, move, priority, completion render before storage; stale snapshot overlay, disk rollback, exact list IDs, optimistic list deletion.');
}
