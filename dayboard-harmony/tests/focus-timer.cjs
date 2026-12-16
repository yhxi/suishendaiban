const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(process.argv[2] || 'typescript');
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/FocusTimer.ets'), 'utf8');
const transpiled = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
});
const loaded = { exports: {} };
new Function('exports', 'module', transpiled.outputText)(loaded.exports, loaded);
const { FocusTimer } = loaded.exports;

const timer = new FocusTimer();
assert.equal(timer.status(), 'idle');
assert.equal(timer.remainingMs(0), 1_500_000);
timer.start(1000);
timer.start(2000); // Double-click must not replace the deadline.
assert.equal(timer.remainingMs(2000), 1_499_000);
timer.pause(2000);
assert.equal(timer.status(), 'paused');
assert.equal(timer.takeCompletion(9_000_000), false);
assert.equal(timer.remainingMs(9_000_000), 1_499_000);
timer.start(9_000_000);
assert.equal(timer.remainingMs(9_001_000), 1_498_000);
assert.equal(timer.takeCompletion(10_498_999), false);
assert.equal(timer.takeCompletion(10_499_000), true);
assert.equal(timer.status(), 'finished');
assert.equal(timer.takeCompletion(10_505_000), false);
assert.equal(timer.remainingMs(10_505_000), 0);
timer.start(10_505_000);
assert.equal(timer.status(), 'finished');
timer.reset();
assert.equal(timer.status(), 'idle');
assert.equal(timer.remainingMs(), 1_500_000);

const backgrounded = new FocusTimer(250);
backgrounded.start(500);
assert.equal(backgrounded.takeCompletion(5000), true); // No intervening ticks.
assert.equal(backgrounded.takeCompletion(5000), false);
backgrounded.reset();
backgrounded.start(9000);
backgrounded.pause(9400); // User action before first foreground tick.
assert.equal(backgrounded.status(), 'finished');
assert.equal(backgrounded.takeCompletion(9400), true);
assert.equal(backgrounded.takeCompletion(9400), false);
backgrounded.reset();
backgrounded.start(10000);
backgrounded.reset();
assert.equal(backgrounded.takeCompletion(20000), false);
assert.equal(backgrounded.remainingMs(), 250);
console.log('Focus timer: 25m default, deadline, pause/resume, reset and one-time foreground completion OK.');
