// Run: node tests/local-reminder.cjs <SDK TypeScript path>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const files = new Map();
let next = 0, prompts = 0, allow = false;
const calendars = [];
const modules = {
  '@kit.AbilityKit': { abilityAccessCtrl: { createAtManager: () => ({
    requestPermissionsFromUser: async () => { prompts++; return {authResults: [allow ? 0 : -1, allow ? 0 : -1]}; }
  }) } },
  '@kit.CoreFileKit': { fileIo: {
    accessSync: p => { if (!files.has(p)) throw Object.assign(new Error('missing'), {code: 13900002}); return true; },
    readTextSync: p => files.get(p),
    openSync: p => ({fd: p}), writeSync: (p, v) => files.set(p, v),
    closeSync: () => {}, renameSync: (from, to) => { files.set(to, files.get(from)); files.delete(from); },
    OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 }
  } },
  '@kit.CalendarKit': { calendarManager: {
    CalendarType: {LOCAL: 'local'}, EventType: {NORMAL: 0},
    getCalendarManager: () => ({
      getAllCalendars: async () => calendars,
      createCalendar: async account => {
        const events = new Map();
        const calendar = {events, getAccount: () => account, setConfig: async () => {},
          getEvents: async () => [...events.values()],
          addEvent: async e => { const id=++next; events.set(id, {...e,id}); return id; },
          updateEvent: async e => { assert(events.has(e.id)); events.set(e.id, {...e}); },
          deleteEvent: async id => { assert(events.has(id)); events.delete(id); }
        };
        calendars.push(calendar);
        return calendar;
      }
    })
  } }
};
const location = path.join(__dirname, '../entry/src/main/ets/reminders/LocalReminders.ets');
const output = ts.transpileModule(fs.readFileSync(location, 'utf8'), {
  compilerOptions: {target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS}
}).outputText;
const exportsLocales = {};
new Function('require', 'exports', output)(id => modules[id], exportsLocales);
const { LocalReminders } = exportsLocales;
const context = { filesDir: '/mock' };
const dayA = '2099-01-02', dayB = '2099-02-04';
(async () => {
  let r = new LocalReminders(context, 'a');
  await r.reconcileAll([]);
  assert.equal(prompts, 0);
  await assert.rejects(r.set('x','Alpha',dayA,'08:00'));
  assert.equal(calendars.length, 0);
  assert.equal(r.timeFor('x'), '');
  allow = true;
  await r.set('x','Alpha',dayA,'08:00');
  await Promise.all([r.set('x','Bravo',dayB,'09:15'), r.set('x','Charlie',dayB,'10:20')]);
  let events = calendars[0].events;
  assert.equal(events.size, 1);
  assert.equal([...events.values()][0].title, 'Charlie');
  assert.equal(new Date([...events.values()][0].startTime).getHours(), 10);
  assert.deepEqual([...events.values()][0].reminderTime, [0]);
  const otherId = 555;
  events.set(otherId, {id: otherId, description: 'Other event'});
  r = new LocalReminders(context, 'a');
  assert.equal(r.timeFor('x'), '10:20');
  const before = prompts;
  const task = {id:'x', title:'Delta', dueDate:dayA, completedAt:null};
  await r.reconcileAll([task]);
  assert.equal([...events.values()].find(e=>e.id!==otherId).title, 'Delta');
  await r.reconcileAll([{...task, completedAt:'now'}]);
  assert.equal(events.size, 1);
  assert.equal(r.timeFor('x'), '10:20');
  await r.reconcileAll([task]);
  assert.equal(events.size, 2);
  await r.reconcileAll([]);
  assert.equal(events.size, 1);
  await r.reconcileAll([task]);
  assert.equal(events.size, 2);
  await r.reconcileAll([{...task, dueDate:'2000-01-01'}]);
  assert.equal(events.size, 1);
  await r.reconcileAll([task]);
  assert.equal(events.size, 2);
  await r.clearAll();
  assert.equal(events.size, 1);
  assert(events.has(otherId));
  assert.equal(r.timeFor('x'), '');
  assert.equal(prompts, before);
  const now = Date.now();
  await r.set('x','Delta',dayA,'10:20');
  await r.snooze('x','Delta',dayA,0,now);
  assert.equal(r.snoozeFor('x'),now + 600000);
  assert.equal(r.nextReminderFor('x',now),now + 600000);
  r = new LocalReminders(context, 'a');
  assert.equal(r.timeFor('x'),'10:20');
  assert.equal(r.snoozeFor('x'),now + 600000);
  await r.reconcileAll([{...task, title:'Snoozed'}]);
  assert.equal([...events.values()].find(e=>e.id!==otherId).startTime,now+600000);
  await r.snooze('x','Delta',dayA,1,now);
  assert.equal(r.snoozeFor('x'),now+3600000);
  assert.equal(r.nextReminderFor('x',now+3600001),0);
  await r.reconcileAll([{...task, completedAt:'now'}]);
  assert.equal(events.size,1);
  const otherAccount = new LocalReminders(context, 'b');
  assert.equal(otherAccount.timeFor('x'), '');
  console.log('Reminder regression passed');
})().catch(e => { console.error(e); process.exitCode = 1; });
