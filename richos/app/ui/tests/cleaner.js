// Owner-driven capture, id-bound controls and ordinary local retrieval in the real renderer.
"use strict";
const path=require("path");
const {loadPlaywright,createRun,assert,assertEqual,UI_DIR,leaveHome}=require("./lib/harness");

const CLEANER_ICON = "assets/app-icons/richcleaner-128.png";

async function assertCleanerIcon(page, selector, surface) {
  const image = page.locator(selector);
  assertEqual(await image.getAttribute("src"), CLEANER_ICON, surface);
  await image.evaluate(img => img.decode());
}
const BRIDGE=`window.__calls=[];window.__listeners={};window.__entry={id:'file-1',path:'/Documents/RichCleaner/Home/Kitchen/quote.png',note:"Builder's quote for the kitchen",phase:'filed',folder:'Home/Kitchen',updated:1,inbox:false,pendingSort:false,undo:'/Desktop/quote.png',identity:{size:123},projection:{mode:'embedded',reason:''}};window.__other={...window.__entry,id:'file-2',path:'/Documents/RichCleaner/board.pdf',note:'Board review'};window.__TAURI__={core:{invoke:async(name,args)=>{window.__calls.push([name,args]);if(name==='cleaner_status')return {key:7,theme:'dark',fontScale:100,operation:{stage:'idle'}};if(name==='cleaner_list')return {entries:[window.__entry],total:1,next:null};if(name==='cleaner_details')return {entry:args.id==='file-2'?window.__other:window.__entry,available:true};if(name==='cleaner_action')return {...window.__entry,note:args.note||window.__entry.note};return null;}},event:{listen:async(name,fn)=>{window.__listeners[name]=fn;return ()=>{};}}};window.__say=payload=>window.__listeners['rich://cleaner']({payload});`;
async function main(){
 const run=createRun("RichCleaner"),{webkit}=loadPlaywright(),browser=await webkit.launch({headless:true});
 async function open(panel){const page=await browser.newPage({viewport:{width:1000,height:700}});await page.addInitScript(BRIDGE);await page.goto("file://"+path.join(UI_DIR,"cleaner.html")+(panel?"?panel=1":""));await page.waitForFunction(()=>!!window.__listeners['rich://cleaner']);return page;}
 await run.check("checking invents no target or saved note",async()=>{const page=await open(true);await page.evaluate(()=>window.__say({id:'capture-1',stage:'checking',key:7}));assertEqual(await page.locator('.rf-name').count(),0,"no guessed file");assertEqual(await page.evaluate(()=>getComputedStyle(document.documentElement).backgroundColor),"rgba(0, 0, 0, 0)","Desktop stays visible around the native panel");assertEqual(await page.getByRole("button",{name:"Settings",exact:true}).isVisible(),false,"transient capture has no overlapping settings menu");assert((await page.locator('body').innerText()).includes('Checking the file'),"feedback");assertEqual(await page.locator('[data-action=finish]').count(),0,"no premature Done");await page.close();});
 await run.check("an unavailable filing folder keeps the note and offers Settings",async()=>{
   const page=await open(true);
   await page.evaluate(()=>window.__say({id:"root-error",stage:"error",entry:window.__entry,
     noteSaved:true,needsFilingFolder:true,message:"The configured filing folder is unavailable"}));
   assert((await page.locator(".rf-note").innerText()).includes("Builder's quote"),"the saved note stays visible");
   await page.getByRole("button",{name:"RichCleaner settings",exact:true}).click();
   assert((await page.evaluate(()=>window.__calls)).some(([command,args])=>command==="cleaner_open_main" && args.surface==="cleaner"),"the existing folder settings open");
   await page.close();
 });
 await run.check("a refused capture offers Settings and Recent without inventing a saved file",async()=>{const page=await open(true);await page.evaluate(()=>window.__say({id:'refused',stage:'error',message:'Choose your filing folder in RichCleaner settings'}));assertEqual(await page.locator('.rf-name').count(),0,"no invented target");await page.getByRole('button',{name:'RichCleaner settings',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_open_main' && args.surface==='cleaner'),"settings route");assertEqual(await page.getByRole('button',{name:'Recent files',exact:true}).count(),1,"saved notes remain reachable");await page.close();});
 await run.check("capture problems are explained in words", async () => {
   const page = await open(true);
   await page.evaluate(() => window.__say({id:"capture-1",stage:"error",message:"no-sound"}));
   await page.getByText("I can't hear anything. Check that your microphone is on.", {exact:true}).waitFor();
   assertEqual(await page.getByText("no-sound", {exact:true}).count(), 0, "the panel keeps the wire code out of the UI");
   await page.close();
 });
 await run.check("Done and Cancel name their capture and reuse the configured key",async()=>{const page=await open(true);await page.evaluate(()=>window.__say({id:'capture-1',stage:'listening',key:7,file:{path:'/Desktop/quote.png',name:'quote.png'}}));await assertCleanerIcon(page, ".rf-mark img", "capture panel icon");assert((await page.locator('body').innerText()).includes('Tap F7 to finish'),"configured key");await page.getByRole('button',{name:'Done',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_capture_control' && args.id==='capture-1' && args.action==='finish'),"scoped finish");await page.evaluate(()=>window.__say({id:'capture-1',stage:'choosing',noteSaved:true,entry:window.__entry}));assert((await page.locator('body').innerText()).includes("Builder's quote"),"saved note");await page.getByRole('button',{name:'Cancel',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_capture_control' && args.action==='cancel'),"cancel routed");await page.close();});
 await run.check("atomic Filing has no Cancel; Filed names its actual folder and Undo",async()=>{const page=await open(true);await page.evaluate(()=>window.__say({id:'c',stage:'filing',folder:'Home/Kitchen',entry:window.__entry,noteSaved:true}));assertEqual(await page.locator('[data-action=cancel]').count(),0,"no cancellation promise");await page.evaluate(()=>window.__say({id:'c',stage:'filed',entry:window.__entry,noteSaved:true}));assertEqual(await page.getByRole('button',{name:'Undo filing',exact:true}).count(),1,"Undo visible");assert((await page.locator('body').innerText()).includes('/Documents/RichCleaner/Home/Kitchen/quote.png'),"actual final path");await page.close();});
 await run.check("a batch uses one capture and reports actual mixed outcomes",async()=>{
   const page=await open(true);
   await page.evaluate(()=>window.__say({id:"batch-1",stage:"listening",batch:{total:3,names:["<Slides>.png","Model.xlsx","Budget.pdf"]}}));
   assertEqual(await page.locator(".rf-name").innerText(),"3 Desktop files","selection count");
   assert((await page.locator(".rf-where").innerText()).includes("<Slides>.png"),"selected names remain literal");
   await page.getByRole("button",{name:"Done",exact:true}).click();
   assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==="cleaner_capture_control" && args.id==="batch-1" && args.action==="finish"),"one scoped Finish");
   await page.evaluate(()=>window.__say({id:"batch-2",stage:"listening",batch:{total:20,names:Array.from({length:20},(_,i)=>"W".repeat(220)+i+".pdf")}}));
   const preview=await page.locator(".rf-where").innerText();
   assert(preview.length<100 && preview.endsWith("and 18 more"),"long selections fit the existing panel");
   assert((await page.locator(".rf-where").getAttribute("title")).endsWith("19.pdf"),"all names are available in the tooltip");
   await page.evaluate(()=>window.__say({id:"batch-1",stage:"batch-result",batch:{total:3},noteSaved:true,batchNote:"Friday board review",folder:"Acme/Board",batchResult:{filed:1,inbox:1,draft:0,skipped:0,failed:1,localNote:1}}));
   assertEqual(await page.locator(".dh-label").innerText(),"1 file filed to Acme/Board. 1 file in Inbox. 1 file needs attention","actual outcome for each file");
   assert((await page.locator(".rf-note").innerText()).includes("Friday board review"),"one saved note");
   assert((await page.locator(".rf-sub").innerText()).includes("saved in RichOS only for 1 file"),"catalog-only outcome is explicit");
   assertEqual(await page.getByRole("button",{name:"Undo filing",exact:true}).count(),0,"Undo acts on individual originals in Recent");
   await page.getByRole("button",{name:"Recent files",exact:true}).click();
   assert((await page.evaluate(()=>window.__calls)).some(([name])=>name==="cleaner_open_window"),"existing Recent route");
   await page.close();
 });
 await run.check("Recent offers search, editing and persistent Undo",async()=>{
   const page=await open(false);
   await page.getByRole("textbox",{name:"Your note"}).waitFor();
   const search=page.getByRole("searchbox");
   assertEqual(await search.getAttribute("placeholder"),"Search filed Desktop files","visible search scope");
   assertEqual(await page.getByRole("searchbox",{name:"Search filed Desktop files",exact:true}).count(),1,"accessible search scope");
   await page.getByRole("button",{name:"Undo filing",exact:true}).click();
   assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==="cleaner_action" && args.id==="file-1" && args.action==="undo"),"id-bound Undo");
   await page.close();
 });
 await run.check("completion Edit note selects and focuses the captured file in the library",async()=>{
   const panel=await open(true);
   await panel.evaluate(()=>window.__say({id:"capture",stage:"filed",entry:window.__other,noteSaved:true}));
   await panel.getByRole("button",{name:"Edit note",exact:true}).click();
   assert((await panel.evaluate(()=>window.__calls)).some(([name,args])=>name==="cleaner_open_window" && args.id==="file-2"),"the panel hands off the exact captured ID");
   await panel.close();
   const library=await open(false);
   await library.getByRole("heading",{name:"quote.png",exact:true}).waitFor();
   await library.evaluate(()=>window.__listeners["rich://cleaner-edit"]({payload:"file-2"}));
   await library.waitForFunction(()=>document.activeElement?.dataset.id==="file-2");
   assertEqual(await library.getByRole("textbox",{name:"Your note"}).inputValue(),"Board review","the requested note is focused even outside the first page");
   await library.goto("file://"+path.join(UI_DIR,"cleaner.html")+"?edit=file-2");
   await library.waitForFunction(()=>document.activeElement?.dataset.id==="file-2");
   assertEqual(await library.getByRole("textbox",{name:"Your note"}).inputValue(),"Board review","a new library opens the same focused editor");
   await library.close();
 });
 await run.check("filing a waiting entry elsewhere refreshes the same completion panel", async () => {
   const panel = await open(true);
   await panel.evaluate(() => {
     const scheduled = {dueAt: Date.now() + 10800000};
     window.__say({id:"capture-1",stage:"scheduled",entry:{...window.__entry,path:"/Desktop/quote.png",scheduled},noteSaved:true});
   });
   await panel.getByRole("button", {name:"Move it now",exact:true}).waitFor();
   await panel.evaluate(() => window.__say({stage:"library-changed"}));
   await panel.getByText("Filed to Home/Kitchen", {exact:true}).waitFor();
   assertEqual(await panel.getByRole("button", {name:"Move it now",exact:true}).count(), 0, "the filed file has no pending move");
   assertEqual(await panel.locator(".rf-where").innerText(), "/Documents/RichCleaner/Home/Kitchen/quote.png", "the panel shows the filed path");
   await panel.close();
 });
 await run.check("a batch panel keeps only its remaining moves", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const dueAt = Date.now() + 10800000;
     window.__batchEntries = [
       window.__entry,
       {...window.__other, phase:"draft", scheduled:{dueAt}},
     ];
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_details" && args.batch
       ? Promise.resolve({entries:window.__batchEntries}) : invoke(name, args);
     window.__say({id:"batch-1",stage:"batch-result",batch:{total:2},noteSaved:true,batchNote:"Board notes",
       batchResult:{scheduled:2},moveAt:dueAt,moveTime:"hours",moveFolder:"Board"});
   });
   const move = page.getByRole("button", {name:"Move it now",exact:true});
   await move.waitFor();
   await page.evaluate(() => window.__say({stage:"library-changed"}));
   await page.getByText("1 file filed to Board. 1 file still on your Desktop", {exact:true}).waitFor();
   assertEqual(await move.count(), 1, "the other original can still move");
   await page.evaluate(() => {
     window.__batchEntries[1] = window.__other;
     window.__say({stage:"library-changed"});
   });
   await page.getByText("2 files filed to Board", {exact:true}).waitFor();
   assertEqual(await move.count(), 0, "the completed batch has no pending move");
   await page.close();
 });
 await run.check("spoken markup remains literal text",async()=>{const page=await open(true);await page.evaluate(()=>{window.__entry.note='<img src=x onerror=alert(1)> & private';window.__say({id:'c',stage:'saved',entry:window.__entry,noteSaved:true});});assertEqual(await page.locator('.rf-note img').count(),0,"no injected image");assert((await page.locator('.rf-note').innerText()).includes('<img'),"exact text");await page.close();});

 await run.check("a missing original has Locate rather than an unverified Open",async()=>{const page=await open(false);await page.evaluate(()=>{const invoke=window.__TAURI__.core.invoke;window.__TAURI__.core.invoke=(name,args)=>name==='cleaner_details' ? Promise.resolve({entry:window.__entry,available:false,message:'Locate the original'}) : invoke(name,args);window.__say({stage:'library-changed'});});await page.getByRole('button',{name:'Locate original',exact:true}).waitFor();assertEqual(await page.getByRole('button',{name:'Open',exact:true}).count(),0,"no guessed Open");await page.getByRole('button',{name:'Locate original',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_action' && args.action==='locate' && args.id==='file-1'),"Locate is id bound");await page.close();});
 await run.check("note edits are serialized and the newest text wins",async()=>{const page=await open(false);const field=page.getByRole('textbox',{name:'Your note'});await field.waitFor();await page.evaluate(()=>{const invoke=window.__TAURI__.core.invoke;window.__pendingSaves=[];window.__TAURI__.core.invoke=(name,args)=>{if(name==='cleaner_action' && args.action==='edit'){window.__calls.push([name,args]);return new Promise(resolve=>window.__pendingSaves.push(()=>resolve({...window.__entry,note:args.note})));}return invoke(name,args);};});await field.fill('First edit');await page.getByRole('searchbox').focus();await page.waitForFunction(()=>window.__pendingSaves.length===1);await field.fill('Latest edit');await page.getByRole('searchbox').focus();assertEqual(await page.evaluate(()=>window.__pendingSaves.length),1,"the second edit waits for the first");await page.evaluate(()=>window.__pendingSaves[0]());await page.waitForFunction(()=>window.__pendingSaves.length===2);await page.evaluate(()=>window.__pendingSaves[1]());await page.waitForFunction(()=>document.getElementById('cleaner-save-state').textContent==='Saved');assertEqual(await field.inputValue(),'Latest edit',"typed text kept");const calls=await page.evaluate(()=>window.__calls.filter(([name,args])=>name==='cleaner_action' && args.action==='edit').map(([,args])=>args.note));assertEqual(calls.join('|'),'First edit|Latest edit',"latest follows its predecessor");await page.close();});
 await run.check("global Escape uses Cleaner's own Close control when focus is outside its sheet",async()=>{const page=await browser.newPage({viewport:{width:1400,height:900}});await page.addInitScript(()=>{window.__RICHOS_MOCK_PRESET__={dictation:true,dictationView:{on:true,keyTap:true,owner:'self',mic:'allowed',ax:'allowed'}};});await page.goto('file://'+path.join(UI_DIR,'index.html'));await leaveHome(page);await page.locator('#set-btn').click();await page.locator('#set-cleaner-open').click();await page.locator('#cleaner-settings').waitFor({state:'visible'});await page.evaluate(()=>{document.body.tabIndex=-1;document.body.focus();});await page.keyboard.press('Escape');assertEqual(await page.locator('#cleaner-settings').isVisible(),false,"the actual popup owner closes");assertEqual(await page.evaluate(()=>document.activeElement.id),'set-btn',"Close restores Settings focus");await page.close();});
 await run.check("an existing first-run question keeps the window before Cleaner settings opens",async()=>{const page=await open(false);await page.evaluate(()=>{window.RichBridge={invoke:async name=>name==='cleaner_status'?{enabled:true,scribeOn:true,key:7}:name==='dictation_status'?{ready:true,keyTap:true}:null,listen:async()=>()=>{}};window.RichHome={hide:why=>window.__homeLeft=why};window.RichDismiss={question:()=>document.getElementById('pending-question')};const q=document.createElement('section');q.id='pending-question';q.setAttribute('role','dialog');q.innerHTML='<button>Not now</button>';document.body.append(q);});await page.addScriptTag({path:path.join(UI_DIR,'cleaner-settings.js')});await page.evaluate(()=>window.RichCleaner.open());assertEqual(await page.evaluate(()=>window.__homeLeft),'cleaner-settings',"the opening screen gives way");assertEqual(await page.locator('#cleaner-settings').count(),0,"no inaccessible overlay above the first-run question");await page.locator('#pending-question').evaluate(n=>n.remove());await page.evaluate(()=>window.RichCleaner.open());await page.getByRole('dialog',{name:'RichCleaner'}).waitFor();await page.close();});
 await run.check("Settings shares RichScribe's key and makes Inbox-first optional",async()=>{const page=await open(false);await page.evaluate(()=>{window.__settings={enabled:true,scribeOn:true,key:7,root:'/Documents/RichCleaner',inboxFirst:false};window.RichBridge={invoke:async(name,args)=>{window.__calls.push([name,args]);if(name==='cleaner_status')return window.__settings;if(name==='dictation_status')return {ready:true,keyTap:true};if(name==='cleaner_set_inbox_first'){window.__settings.inboxFirst=args.on;return window.__settings;}return null;},listen:async()=>()=>{}};});await page.addScriptTag({path:path.join(UI_DIR,'cleaner-settings.js')});await page.evaluate(()=>window.RichCleaner.open());await page.getByRole('dialog',{name:'RichCleaner'}).waitFor();await assertCleanerIcon(page, "#cleaner-settings-title img", "Settings sheet title icon");await assertCleanerIcon(page, ".rf-folder img", "Settings filing folder icon");assert((await page.locator('#cleaner-settings').innerText()).includes('F7'),"same configured key");assert((await page.locator(".rf-steps").innerText()).includes("Search in Recent files by filename or words from your note."),"settings explain how to find filed Desktop files");const toggle=page.getByRole('checkbox',{name:'Clear Desktop immediately'});assertEqual(await toggle.isChecked(),false,"optional default off");await toggle.check();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_set_inbox_first' && args.on===true),"setting persisted through owner");await page.close();});
 await run.check("off and empty, the window says RichCleaner is off and offers the switch; turned on elsewhere, coming back shows it on (round 58)",async()=>{const page=await browser.newPage({viewport:{width:1000,height:700}});await page.addInitScript(BRIDGE);await page.addInitScript(()=>{window.__on=false;const invoke=window.__TAURI__.core.invoke;window.__TAURI__.core.invoke=async(name,args)=>{if(name==='cleaner_status'){window.__calls.push([name,args]);return {enabled:window.__on,key:7,theme:'dark',fontScale:100,operation:{stage:'idle'}};}if(name==='cleaner_list'){window.__calls.push([name,args]);return {entries:[],total:0,next:null};}return invoke(name,args);};});await page.goto("file://"+path.join(UI_DIR,"cleaner.html"));await page.getByRole('heading',{name:'RichCleaner is off',exact:true}).waitFor();await assertCleanerIcon(page, ".rf-win-bar .app-title-icon", "window title icon");await assertCleanerIcon(page, ".rf-empty img", "off state icon");await page.getByRole('button',{name:'Turn on RichCleaner',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_open_main' && args.surface==='cleaner'),"the switch's sheet opens in the main window");await page.evaluate(()=>{window.__on=true;window.dispatchEvent(new Event('focus'));});await page.getByRole('heading',{name:'A clear Desktop starts here',exact:true}).waitFor();await assertCleanerIcon(page, ".rf-empty img", "empty library icon");await page.getByRole("searchbox").fill("missing file");await page.getByText("Search results",{exact:true}).waitFor();assertEqual(await page.locator(".rf-empty h3").innerText(),"No matching files","no-results heading");assertEqual(await page.locator(".rf-empty p").innerText(),"Try a different filename or words from your note.","no-results help");await assertCleanerIcon(page, ".rf-empty img", "no search matches icon");assertEqual(await page.getByRole('button',{name:'Turn on RichCleaner',exact:true}).count(),0,"the off offer is gone once it is on");await page.close();});
 await run.check("coming back to the window while a note is being edited keeps the editor, its focus and its text",async()=>{const page=await open(false);const field=page.getByRole('textbox',{name:'Your note'});await field.waitFor();await field.click();await page.keyboard.press('End');const before=await page.evaluate(()=>window.__calls.filter(([n])=>n==='cleaner_list').length);await page.evaluate(()=>window.dispatchEvent(new Event('focus')));await page.evaluate(()=>new Promise(r=>setTimeout(r,0)));assertEqual(await page.evaluate(()=>document.activeElement && document.activeElement.id),'cleaner-note',"focus stays in the note");assertEqual(await page.evaluate(()=>window.__calls.filter(([n])=>n==='cleaner_list').length),before,"no reload replaced the editor");await page.keyboard.type(' typed');assert((await field.inputValue()).endsWith(' typed'),"typing still goes into the note");await page.close();});
 // The rail's RichCleaner window closes with its red close button and with Escape (CEO 2026-11-15:
 // "impossible to close that window by clicking the red button"). The window API below is Tauri
 // 2.11.5's own: a page listening for close-requested holds the native close (manager/window.rs:171)
 // and its onCloseRequested then calls destroy(); close() and destroy() run only if a capability in
 // src-tauri/capabilities grants them to the "cleaner" window, read here from the real files.
 await run.check("the RichCleaner window closes with its red button and with Escape",async()=>{
   const fs=require("fs"),dir=path.join(UI_DIR,"..","src-tauri","capabilities"),granted=[];
   for(const file of fs.readdirSync(dir)){const cap=JSON.parse(fs.readFileSync(path.join(dir,file),"utf8"));if((cap.windows||[]).some(w=>w==="cleaner"||w==="*"))granted.push(...(cap.permissions||[]).map(p=>typeof p==="string"?p:p.identifier));}
   async function windowPage(){const page=await browser.newPage({viewport:{width:1000,height:700}});await page.addInitScript(BRIDGE);await page.addInitScript(granted=>{window.__closed=false;const close=[];const allow=cmd=>{if(!granted.includes("core:window:allow-"+cmd))throw new Error("window."+cmd+" not allowed. Permissions associated with this command: core:window:allow-"+cmd);};const win={listen:async(name,fn)=>{close.push(fn);return()=>{};},onCloseRequested(handler){return this.listen("tauri://close-requested",async()=>{let prevented=false;await handler({preventDefault(){prevented=true;}});if(!prevented)await this.destroy();});},close(){window.__closing=(async()=>{allow("close");await window.__redButton();})();return window.__closing;},async destroy(){allow("destroy");window.__closed=true;}};window.__redButton=async()=>{if(!close.length){window.__closed=true;return;}for(const fn of close)await fn({}).catch(e=>{window.__refused=String(e);});};window.__TAURI__.window={getCurrentWindow:()=>win};},granted);await page.goto("file://"+path.join(UI_DIR,"cleaner.html"));await page.waitForFunction(()=>!!window.__listeners['rich://cleaner']);await page.getByRole('textbox',{name:'Your note'}).waitFor();return page;}
   let page=await windowPage();
   await page.evaluate(()=>window.__redButton());
   assert(await page.evaluate(()=>window.__closed),"the red button closes the window ("+await page.evaluate(()=>window.__refused||"nothing refused")+")");
   await page.close();
   page=await windowPage();
   await page.keyboard.press("Escape");
   await page.evaluate(()=>window.__closing&&window.__closing.catch(e=>{window.__refused=String(e);}));
   assert(await page.evaluate(()=>window.__closed),"Escape closes the window ("+await page.evaluate(()=>window.__refused||"nothing refused")+")");
   await page.close();
 });
 await browser.close();process.exitCode=run.report()?1:0;
}
main().catch(e=>{console.error(e);process.exit(1);});
