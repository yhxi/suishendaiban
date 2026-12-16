const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(process.argv[2] || 'typescript');
const files = new Map();
let failRename = false;
const modules = {
  '@kit.ArkTS': {util:{TextEncoder}},
  '@kit.BasicServicesKit': {},
  '@kit.CoreFileKit': {fileIo: {
    accessSync(p) { if (!files.has(p)) throw {code:13900002}; return true; },
    readTextSync: p => files.get(p), openSync: p => ({fd:p}), closeSync() {}, fsyncSync() {},
    writeSync(p,bytes) { files.set(p,Buffer.from(bytes).toString('utf8')); return bytes.byteLength; },
    renameSync(a,b) { if (failRename) throw Error('rename failed'); files.set(b,files.get(a)); files.delete(a); },
    OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4}
  }}
};
modules['@kit.ArkTS'].util.TextEncoder = class { encodeInto(s) { return new TextEncoder().encode(s); } };
const source = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/sync/TaskStore.ets'),'utf8');
const js = ts.transpileModule(source,{compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}}).outputText;
const exp = {};
new Function('require','exports',js)(k=>modules[k],exp);
const {TaskStore,DELETED_TASK_RETENTION_MS: ttl} = exp;
const account1 = '00000000-0000-0000-0000-000000000001';
const account2 = '00000000-0000-0000-0000-000000000002';
const f = '/mock/tasks-'+account1+'.json';
const now = Date.now();
const at = new Date(now).toISOString();
const row = {id:'t1',title:'Test',dueDate:'2099-01-01',notes:'Keep me',priority:2,
  createdAt:at,updatedAt:at,completedAt:null,listId:'list-1',repeat:'weekly'};
files.set(f,JSON.stringify({version:1,tasks:[row],pending:[],revision:1}));
let store = new TaskStore('/mock',account1);
assert.equal(store.recentlyDeleted(now).length,0); // old JSON has no deleted property
failRename = true;
assert.throws(()=>store.removeTasks([row],now));
assert.equal(store.pendingCount,0);
assert.equal(store.visible().length,1);
assert.equal(store.recentlyDeleted(now).length,0);
failRename = false;
store.removeTasks([row,row],now);
assert.equal(store.pendingCount,1);
assert.equal(store.visible().length,0);
assert.deepEqual(store.recentlyDeleted(now),[{task:row,deletedAt:now}]);
assert.equal(new TaskStore('/mock',account2).recentlyDeleted(now).length,0);
store = new TaskStore('/mock',account1);
store.accept({tasks:[],revision:2},store.next());
assert.equal(store.recentlyDeleted(now+ttl-1).length,1);
assert.equal(store.recentlyDeleted(now+ttl).length,0);
assert.equal(store.restoreDeleted(row.id,now+ttl),false);
assert.equal(store.pendingCount,0);
failRename = true;
assert.throws(()=>store.restoreDeleted(row.id,now+100));
assert.equal(store.pendingCount,0);
assert.equal(store.recentlyDeleted(now+100).length,1);
failRename = false;
assert.equal(store.restoreDeleted(row.id,now+100),true);
assert.equal(store.next().kind,'restore');
assert.equal(store.next().taskId,row.id);
assert.deepEqual(store.next().restored,row);
assert.equal(store.recentlyDeleted(now+100).length,0);
assert.equal(store.restoreDeleted(row.id,now+100),false);
assert.equal(store.visible().length,1);
store.accept({tasks:[row],revision:3},store.next());
store.removeTasks([row],now+200);
store.accept({tasks:[],revision:4},store.next());
store.accept({tasks:[row],revision:5});
assert.equal(store.recentlyDeleted(now+300).length,0);
assert.equal(store.restoreDeleted(row.id,now+300),false);
assert.equal(store.pendingCount,0); // restored remotely, not a second change
store.accept({tasks:[],revision:6}); // Subsequent deletion from another device does not create local trash.
assert.equal(store.recentlyDeleted(now+400).length,0);
console.log('Recently Deleted: legacy/account scope, atomic failure, expiry, restore ID and remote dedup passed');
