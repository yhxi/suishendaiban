const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const filename = path.resolve(__dirname, '../entry/src/main/ets/pages/LunarCalendar.ets');
const exportsObj = {};
new Function('exports', ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
}).outputText)(exportsObj);
const { lunarLabel } = exportsObj;
assert.deepEqual(lunarLabel('2027-02-06'), {day:'正月', full:'正月初一', term:''});
assert.equal(lunarLabel('2027-02-04').term, '立春');
assert.equal(lunarLabel('2027-03-06').term, '惊蛰');
assert.equal(lunarLabel('2025-07-25').full, '闰六月初一');
assert.equal(lunarLabel('2026-12-22').term, '冬至');
assert.equal(lunarLabel('2026-02-30').full, '');
assert.equal(lunarLabel('2051-01-01').term, '');
assert.equal(lunarLabel('2020-01-01').full.length > 0, true);
for (let y=2020;y<=2050;y++) {
  let count = 0;
  for (let at=Date.UTC(y,0,1);at<Date.UTC(y+1,0,1);at+=86400000) {
    const found=lunarLabel(new Date(at).toISOString().slice(0,10));
    assert.ok(found.day && found.full);
    if(found.term) count++;
  }
  assert.equal(count,24);
}
console.log('PASS: Lunar new year, leap month, solar terms and daily coverage in 2020–2050.');
