// Run: node tests/update-download.cjs <SDK typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/sync/Updates.ets'), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

const timers = new Map();
const files = new Map();
const sessions = [];
let nextTimer = 0;
let nextId = 0;
const sha = 'a'.repeat(64);
const mocks = {
  '@kit.AbilityKit': {}, '@kit.ArkData': {},
  '@kit.ArkTS': { util: { generateRandomUUID: () => String(++nextId) } },
  '@kit.CoreFileKit': {
    fileIo: {
      stat: async file => ({ size: files.get(file).size }),
      rename: async (from, to) => { files.set(to, files.get(from)); files.delete(from); },
      unlink: async file => { files.delete(file); }
    },
    hash: { hash: async file => files.get(file).sha }
  },
  '@kit.RemoteCommunicationKit': { rcp: { createSession: config => {
    const session = {
      progress: config.requestConfiguration.tracing.httpEventsHandler.onDownloadProgress,
      canceled: 0, closed: 0,
      downloadToFile: (_url, { file }) => new Promise(resolve => {
        session.staging = file;
        session.respond = (size, digest = sha, statusCode = 200) => {
          files.set(file, { size, sha: digest });
          resolve({ statusCode });
        };
      }),
      cancel: () => { session.canceled++; },
      close: () => { session.closed++; }
    };
    sessions.push(session);
    return session;
  } } }
};
const api = {};
new Function('require', 'exports', 'setTimeout', 'clearTimeout', compiled)(id => mocks[id], api,
  (callback, ms) => { timers.set(++nextTimer, { callback, ms }); return nextTimer; }, id => timers.delete(id));
const update = { fileName: 'update.hap', size: 100, sha256: sha, url: 'https://github.com/download' };
const context = { cacheDir: '/cache' };
const target = '/cache/update.hap';
const settle = () => new Promise(resolve => setImmediate(resolve));

async function run() {
  const beforeCancel = [];
  const canceled = api.downloadUpdate(context, update, value => beforeCancel.push(value));
  const old = sessions[0];
  canceled.cancel();
  await assert.rejects(canceled.result, /已取消下载/);
  assert.equal(old.canceled, 1);
  assert.equal(old.closed, 1);
  assert.equal(timers.size, 0);

  const values = [];
  const retry = api.downloadUpdate(context, update, value => values.push(value));
  const current = sessions[1];
  assert.notEqual(old.staging, current.staging);
  old.progress(100, 90);
  old.respond(100);
  await settle();
  assert.deepEqual(beforeCancel, []);
  assert.equal(files.has(old.staging), false);
  assert.equal(files.has(target), false);
  const firstIdle = [...timers].find(([, timer]) => timer.ms === 20000)[0];
  current.progress(100, 20);
  assert.equal(timers.has(firstIdle), false);
  current.respond(100);
  assert.equal(await retry.result, target);
  assert.deepEqual(values, [20, 99, 100]);
  assert.equal(current.closed, 1);
  assert.equal(files.has(current.staging), false);
  assert.equal(timers.size, 0);

  const stalled = api.downloadUpdate(context, update, () => {});
  const idle = [...timers.values()].find(timer => timer.ms === 20000);
  idle.callback();
  await assert.rejects(stalled.result, /长时间没有进展/);
  assert.equal(sessions[2].canceled, 1);
  assert.equal(timers.size, 0);

  const invalid = api.downloadUpdate(context, update, () => {});
  sessions[3].respond(100, 'b'.repeat(64));
  await assert.rejects(invalid.result, /校验失败/);
  assert.equal(files.get(target).sha, sha);
  assert.equal(files.has(sessions[3].staging), false);
  let opened;
  await api.openUpdateInBrowser({ openLink: async (...args) => { opened = args; } }, update);
  assert.deepEqual(opened, [update.url, { appLinkingOnly: false }]);
  console.log('PASS: cancellation at 0%, isolated retry, idle timeout, verified download and browser fallback');
}

run().catch(error => { console.error(error); process.exitCode = 1; });
