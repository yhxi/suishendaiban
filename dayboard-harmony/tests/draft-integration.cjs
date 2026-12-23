const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.resolve(process.argv[2]));
const source = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/Index.ets'),'utf8');
function method(name) {
  const start = source.search(new RegExp('  private (?:async )?'+name+'\\('));
  assert(start >= 0, name);
  return source.slice(start, source.indexOf('\n  }',start)+4);
}
const selected = ['saveQuick','restoreDrafts','flushDrafts','clearQuickDraft','clearEditorDraft','cancelEditor','closeQuickEntry','currentEditorDraft'];
const compiled = ts.transpileModule(`class DraftIndex { ${selected.map(method).join('\n')} }`,{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText;
const DraftIndex = new Function('organizeTaskDrafts','util',`${compiled}\nreturn DraftIndex;`)(()=>[], {generateRandomUUID:()=> 'new-id'});
function instance(continuous=true){
  const index=new DraftIndex(); const storage={quick:'',editor:null,saveQuick(v){this.quick=v;},clearQuick(){this.quick='';},saveEditor(v){this.editor=v;},clearEditor(){this.editor=null;},loadQuick(){return this.quick;},loadEditor(){return this.editor;}};
  Object.assign(index,{store:{},tasks:[],lists:[],draftStorage:storage,quickOpen:true,quickTitle:'test task',quickContinuous:continuous,quickSaving:false,quickDraftDirty:false,editorDraftDirty:false,restoringDraft:false,busy:false,filter:'全部',newTaskDate:()=>null,newTaskList:()=>'',scheduleLocalFollowup(){},queueQuickDraft(){this.quickDraftDirty=true;},getUIContext(){return {getFocusController(){return {requestFocus(){}};}};},openEditor(task){this.original=task;this.editorOpen=true;}});
  return index;
}
(async()=>{
  const a=instance(); let finish; a.commitLocalChange=()=>new Promise(r=>{finish=r});
  const saving=a.saveQuick(); assert(a.quickOpen); assert(a.quickSaving); assert.equal(a.draftStorage.quick,'test task');
  finish(true); await saving; assert(a.quickOpen); assert(!a.quickSaving); assert.equal(a.quickTitle,''); assert.equal(a.draftStorage.quick,'');
  const b=instance(false); b.commitLocalChange=async()=>true; await b.saveQuick(); assert(!b.quickOpen);
  const c=instance(); c.commitLocalChange=async()=>false; await c.saveQuick(); assert(c.quickOpen); assert.equal(c.quickTitle,'test task'); assert.equal(c.draftStorage.quick,'test task');
  const d=instance(); d.draftStorage.quick='recovered quick'; d.restoreDrafts(); assert.equal(d.quickTitle,'recovered quick'); assert(d.quickOpen);
  const old={id:'task1',updatedAt:'old'}; const draft={taskId:'task1',baseUpdatedAt:'old',title:'unsaved edit',notes:'notes',tags:'tag',priority:1,date:'2026-12-24',listId:'',repeat:'none',workdays:false,monthAnchor:24,reminder:'',copy:false};
  d.tasks=[old]; d.draftStorage.editor=draft; d.restoreDrafts(); assert.equal(d.original,old); assert.equal(d.editorTitle,'unsaved edit'); assert(d.editorOpen);
  d.cancelEditor(); assert.equal(d.draftStorage.editor,null); assert(!d.editorOpen);
  d.tasks=[{id:'task1',updatedAt:'new'}]; d.draftStorage.editor=draft; d.restoreDrafts(); assert.equal(d.original,null); assert.match(d.editorError,/原待办已变更/); assert.equal(d.editorNotes,'notes');
  console.log('PASS: continuous add keeps input open, pending save preserves draft, default close, failure restore, safe recovered editing revision.');
})().catch(e=>{console.error(e);process.exitCode=1;});