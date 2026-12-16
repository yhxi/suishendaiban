// Run: node tests/shared-releases.cjs <path-to-SDK-typescript.js>
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const src = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/sync/Updates.ets'), 'utf8');
const code = ts.transpileModule(src, {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
}).outputText;
const exportsMock = {};
new Function('require', 'exports', code)(() => ({}), exportsMock);
const { selectUpdate } = exportsMock;
const sha = 'a'.repeat(64);
function release(tag, version, assetOverrides = {}, override = {}) {
  const name = 'suishendaiban-harmony-v' + version + '-unsigned.hap';
  return { tag_name: tag, draft: false, prerelease: false, assets: [{
    name, size: 13000, digest: 'sha256:' + sha, state: 'uploaded',
    browser_download_url: 'https://github.com/yhxi/suishendaiban/releases/download/' + tag + '/' + name,
    ...assetOverrides
  }], ...override };
}
const legacy = release('harmony-v0.3.8', '0.3.8');
const shared = release('v1.1.0', '1.1.0');
const fake = [
  release('v8.0.0', '8.0.0', { digest: null }),
  release('v7.0.0', '7.0.0', { browser_download_url: 'https://example.com/invalid.hap' }),
  release('v6.0.0', '6.0.0', { name: 'suishendaiban-windows-v6.0.0-x64.exe' }),
  release('v5.0.0', '5.0.0', {}, { prerelease: true }),
  release('v4.0.0', '4.0.0', {}, { draft: true }),
  release('v3.0.0-rc1', '3.0.0'), release('windows-v2.0.0', '2.0.0')
];
assert.equal(selectUpdate([legacy, ...fake], '0.3.7').version, '0.3.8');
assert.equal(selectUpdate([...fake, legacy, shared], '0.3.8').sha256, sha);
assert.equal(selectUpdate([shared, legacy], '1.1.0'), null);
assert.equal(selectUpdate([release('harmony-v1.1.0', '1.1.0'), shared], '0.3.8').url, shared.assets[0].browser_download_url);
assert.equal(selectUpdate([shared, release('v1.10.0', '1.10.0')], '0.3.8').version, '1.10.0');
assert.throws(() => selectUpdate(fake, '0.3.8'));
console.log('PASS: verified shared/legacy Harmony assets, no Windows-only or prerelease updates, numeric ordering');
