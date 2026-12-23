// Validate resource-backed light/dark palette and contrast without a device.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const root=path.join(__dirname,'../entry/src/main/resources');
const pages=path.join(__dirname,'../entry/src/main/ets/pages');
const tokens=fs.readFileSync(path.join(pages,'NativeStyle.ets'),'utf8');
const roleToId=Object.fromEntries([...tokens.matchAll(/static readonly (\w+): Resource = \$r\('app\.color\.(\w+)'\);/g)].map(m=>[m[1],m[2]]));
assert(Object.keys(roleToId).length>=30);
const colors=mode=>Object.fromEntries(JSON.parse(fs.readFileSync(path.join(root,mode,'element/color.json'),'utf8')).color.map(x=>[x.name,x.value]));
const light=colors('base'), dark=colors('dark');
assert.deepEqual(Object.keys(light).sort(),Object.keys(dark).sort());
for(const id of Object.values(roleToId)) for(const palette of [light,dark]) assert.match(palette[id],/^#[0-9A-F]{6,8}$/);
const L=(x)=>{const v=x.slice(1).match(/../g).map(a=>parseInt(a,16)/255).map(a=>a<=0.04045?a/12.92:((a+.055)/1.055)**2.4);return v[0]*.2126+v[1]*.7152+v[2]*.0722};
const ratio=(a,b)=>(Math.max(L(a),L(b))+.05)/(Math.min(L(a),L(b))+.05);
for(const palette of [light,dark]) {
  const p=role=>palette[roleToId[role]];
  for(const bg of ['surface','background','selected','quiet','subduedSurface']) for(const fg of ['ink','secondary','accent']) {
    assert(ratio(p(fg),p(bg))>=4.5,fg+' on '+bg);
  }
  for(const bg of ['summaryStart','summaryEnd']) for(const fg of ['ink','summarySecondary','accent']) {
    assert(ratio(p(fg),p(bg))>=4.5,fg+' on '+bg);
  }
  for(const [fg,bg] of [['danger','surface'],['danger','dangerFill'],['warning','warningFill'],['holidayInk','holidayFill'],['holidayWorkInk','holidayWorkFill'],['calendarInk','calendarFill'],['onAction','calendarSolid'],['onAction','dangerSolid'],['onAction','action'],['inverseSecondary','action'],['muted','surface']]){
    assert(ratio(p(fg),p(bg))>=4.5,fg+' on '+bg);
  }
  for(const [fg,bg] of [['calendarSelectedTask','action'],['calendarSelectedEvent','action'],['accent','summaryTrack']]) assert(ratio(p(fg),p(bg))>=3,fg+' on '+bg);
}
assert.notEqual(light.tone_surface,dark.tone_surface);
assert.notEqual(light.tone_accent,dark.tone_accent);
const icons=fs.readdirSync(path.join(root,'base/media')).filter(n=>/^nav_.*\.png$/.test(n));
assert.equal(icons.length,13);
for(const icon of icons){
 const a=fs.readFileSync(path.join(root,'base/media',icon)),b=fs.readFileSync(path.join(root,'dark/media',icon));
 for (const png of [a,b]) {assert.equal(png.readUInt32BE(16),96);assert.equal(png.readUInt32BE(20),96);}
 assert.notDeepEqual(a,b);
}
const config=JSON.parse(fs.readFileSync(path.join(__dirname,'../AppScope/resources/base/profile/configuration.json'),'utf8'));
assert.deepEqual(config.configuration,{fontSizeScale:'followSystem',fontSizeMaxScale:'1.3'});
assert.match(fs.readFileSync(path.join(__dirname,'../AppScope/app.json5'),'utf8'),/"configuration":\s*"\$profile:configuration"/);
for(const file of ['BulkMovePanel','SmartTaskPanel','TaskTemplatePanel','TodoDrawer','UpdatePanel','WidgetSettings','Index']){
  assert.doesNotMatch(fs.readFileSync(path.join(pages,file+'.ets'),'utf8'),/\.(?:fontColor|backgroundColor|selectedColor)\(\s*['"]#[0-9A-Fa-f]{6,8}['"]/);
}
console.log('PASS: native follow-system light/dark resources, accessible semantic color pairs, 13 dark-mode icon variants, font scale capped at 1.3, shared panel resources.');
