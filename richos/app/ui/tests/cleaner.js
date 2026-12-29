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
const BRIDGE=`window.__calls=[];window.__listeners={};window.__entry={id:'file-1',path:'/Documents/RichCleaner/Home/Kitchen/quote.png',note:"Builder's quote for the kitchen",phase:'filed',folder:'Home/Kitchen',updated:1,inbox:false,pendingSort:false,undo:'/Desktop/quote.png',identity:{size:123},projection:{mode:'embedded',reason:''}};window.__other={...window.__entry,id:'file-2',path:'/Documents/RichCleaner/board.pdf',note:'Board review'};window.__TAURI__={core:{invoke:async(name,args)=>{window.__calls.push([name,args]);if(name==='cleaner_status')return {enabled:true,setUp:true,scribeOn:true,voiceReady:true,folder:'ok',folderName:'Documents/RichCleaner',key:7,theme:'dark',fontScale:100,operation:{stage:'idle'}};if(name==='cleaner_list')return {entries:[window.__entry],total:1,next:null};if(name==='cleaner_details')return {entry:args.id==='file-2'?window.__other:window.__entry,available:true};if(name==='cleaner_action')return {...window.__entry,note:args.note||window.__entry.note};return null;}},event:{listen:async(name,fn)=>{window.__listeners[name]=fn;return ()=>{};}}};window.__say=payload=>window.__listeners['rich://cleaner']({payload});`;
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
   assert((await page.evaluate(()=>window.__calls)).some(([command,args])=>command==="cleaner_open_window" && args.sheet===true),"RichCleaner's own window opens with its settings (round 145 rule 1)");
   await page.close();
 });
 await run.check("a refused capture offers Settings and Recent without inventing a saved file",async()=>{const page=await open(true);await page.evaluate(()=>window.__say({id:'refused',stage:'error',message:'Choose your filing folder in RichCleaner settings'}));assertEqual(await page.locator('.rf-name').count(),0,"no invented target");await page.getByRole('button',{name:'RichCleaner settings',exact:true}).click();assert((await page.evaluate(()=>window.__calls)).some(([name,args])=>name==='cleaner_open_window' && args.sheet===true),"settings route: RichCleaner's own window with its sheet");assertEqual(await page.getByRole('button',{name:'Recent files',exact:true}).count(),1,"saved notes remain reachable");await page.close();});
 // Round 140.1 rule 4: what happened, then what to do with the key drawn as a key, only a button that
 // fixes it, and the line that nothing was saved.
 await run.check("capture problems say what happened, then what to do (round 140.1)", async () => {
   const page = await open(true);
   const file = {path:"/Desktop/quote.png",name:"quote.png"};
   await page.evaluate(file => window.__say({id:"capture-1",stage:"error",message:"no-sound",key:7,file}), file);
   await page.getByText("I can't hear anything", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").innerText(), "Check that your microphone is on, then tap F7 and talk.", "the action, with the key");
   assertEqual(await page.locator(".rf-sub kbd.dov-kcap").innerText(), "F7", "the key is drawn as a key");
   assertEqual(await page.locator(".rf-panel.is-problem .dh-orb svg").count(), 1, "the outlined problem orb carries a microphone");
   assertEqual(await page.locator(".kd-now").innerText(), "Nothing was saved and the file stays where it is.", "nothing was saved");
   assertEqual(await page.getByRole("button", {name:"RichCleaner settings", exact:true}).count(), 0, "settings cannot fix a microphone");
   assertEqual(await page.getByRole("button", {name:"Recent files", exact:true}).count(), 0, "Recent files cannot fix a microphone");
   assertEqual(await page.getByText("no-sound", {exact:true}).count(), 0, "the panel keeps the wire code out of the UI");
   await page.getByRole("button", {name:"Sound settings", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name]) => name === "cleaner_open_sound"), "Sound settings opens macOS Sound");
   await page.evaluate(file => window.__say({id:"capture-1b",stage:"error",message:"no-sound",input:"Capture <card>",key:7,file}), file);
   await page.getByText("Check that Capture <card> is on, then tap", {exact:false}).waitFor();
   await page.evaluate(file => window.__say({id:"capture-2",stage:"error",message:"did-not-catch",key:7,file}), file);
   await page.getByText("I didn't catch anything", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").innerText(), "Tap F7 and say your note again.", "say it again");
   assertEqual(await page.locator(".rf-acts").count(), 0, "no button that cannot help");
   await page.evaluate(file => window.__say({id:"capture-3",stage:"error",message:"no-microphone",key:7,file}), file);
   await page.getByRole("button", {name:"Allow microphone", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_open_main" && args.surface === "scribe"), "Allow microphone goes where RichScribe's Fix goes");
   await page.evaluate(file => window.__say({id:"capture-4",stage:"error",message:"model-missing",key:7,file}), file);
   await page.getByText("The voice AI is still downloading", {exact:true}).waitFor();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_panel_leave" && args.seconds === 10), "a problem leaves after 10 seconds");
   await page.close();
 });
 await run.check("every finished panel closes with its close button and with Escape, and leaves by itself (round 140.1 rule 0)", async () => {
   const page = await open(true);
   await page.evaluate(() => window.__say({id:"c",stage:"listening",key:7,shown:4,file:{path:"/Desktop/quote.png",name:"quote.png"}}));
   assertEqual(await page.locator(".kd-close").count(), 0, "a listening panel has no close button");
   await page.evaluate(() => window.__say({id:"c",stage:"filed",entry:window.__entry,noteSaved:true,shown:5}));
   const close = page.getByRole("button", {name:"Close", exact:true});
   assertEqual(await close.count(), 1, "the close button beside the RichCleaner mark");
   assertEqual(await page.locator(".rf-file .kd-corner .rf-mark + .kd-close").count(), 1, "in the panel's top-right corner");
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_panel_leave" && args.shown === 5 && args.seconds === 5), "it leaves by itself after 5 seconds");
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_prefetch" && args.id === "file-1"), "macOS is asked for the contents of the file it shows");
   await close.click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_panel_dismiss" && args.shown === 5), "the close button dismisses this panel");
   await page.evaluate(() => { window.__calls = []; document.querySelector(".rf-panel").setAttribute("tabindex", "-1"); document.querySelector(".rf-panel").focus(); });
   await page.keyboard.press("Escape");
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_panel_dismiss" && args.shown === 5), "Escape dismisses it too");
   await page.evaluate(() => window.__listeners["cleaner-leave"]({payload:{shown:5}}));
   assertEqual(await page.locator(".rf-panel.kd-leaving").count(), 1, "it fades as it leaves");
   await page.close();
 });
 await run.check("Open whose contents are not here yet keeps its place: Opening… with a turning ring (round 140.1 rule 3)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_action" && args.action === "open"
       ? new Promise(resolve => { window.__opened = () => resolve(window.__entry); }) : invoke(name, args);
     window.__say({id:"c",stage:"scheduled",noteSaved:true,entry:{...window.__entry,path:"/Desktop/quote.png",
       scheduled:{dueAt:Date.now()+86400000,choice:"day",destination:{Category:{folder:"Board"}}}}});
   });
   assert((await page.locator(".dh-label").innerText()).startsWith("Note saved. On your Desktop until tomorrow at"), "the saved panel");
   await page.getByRole("button", {name:"Open", exact:true}).click();
   await page.evaluate(() => window.__listeners["rich://cleaner-download"]({payload:{id:"file-1"}}));
   const busy = page.locator('.rf-open.is-busy[data-action="open"]');
   assertEqual(await busy.innerText(), "Opening…", "one short word");
   assertEqual(await busy.locator(".kd-spin").count(), 1, "a small turning ring");
   assertEqual(await busy.getAttribute("aria-disabled"), "true", "not pressable while it waits");
   assert(!(await page.locator("body").innerText()).includes("iCloud"), "the word iCloud never appears");
   await page.evaluate(() => window.__opened());
   await page.getByRole("button", {name:"Open", exact:true}).waitFor();
   await page.close();
 });
 await run.check("Move it now that finds a different file says so in the panel itself (round 140.1 rules 6 and 7)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_action" && args.action === "move-time:now"
       ? Promise.resolve({...window.__entry,path:"/Desktop/quote.png",phase:"draft",scheduled:null,notMoved:"different-file"}) : invoke(name, args);
     window.__say({id:"c",stage:"scheduled",noteSaved:true,entry:{...window.__entry,path:"/Desktop/quote.png",
       scheduled:{dueAt:Date.now()+86400000,choice:"day",destination:{Category:{folder:"Board"}}}}});
   });
   await page.getByRole("button", {name:"Move it now", exact:true}).click();
   await page.getByText("Not moved: this is a different file now", {exact:true}).waitFor();
   assert((await page.evaluate(() => window.__calls)).some(([name]) => name === "cleaner_panel_busy"), "while it moves, the panel is not let go");
   assertEqual(await page.locator(".rf-sub").first().innerText(), "A different file now has this name, so RichCleaner left it on your Desktop. Your note is kept in Recent files.", "why, and that the note is kept");
   assertEqual(await page.locator(".rf-error").count(), 0, "never a box above the panel");
   assertEqual(await page.getByRole("button", {name:"Move it now", exact:true}).count(), 0, "no promise to move it");
   await page.getByRole("button", {name:"Show on Desktop", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_action" && args.action === "show-place"), "Show on Desktop shows its place");
   assert(!/timer|RichOS/.test(await page.locator(".rf-panel").innerText()), "no timer, no RichOS in RichCleaner's words");
   await page.close();
 });
 await run.check("Move it now that macOS refuses says so plainly, never a raw error (review of round 140.1)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_action" && args.action === "move-time:now"
       ? Promise.resolve({...window.__entry,path:"/Desktop/quote.png",phase:"draft",scheduled:{dueAt:Date.now()+60000,choice:"day",failed:true},notMoved:"refused"}) : invoke(name, args);
     window.__say({id:"c",stage:"scheduled",noteSaved:true,entry:{...window.__entry,path:"/Desktop/quote.png",
       scheduled:{dueAt:Date.now()+86400000,choice:"day",destination:{Category:{folder:"Board"}}}}});
   });
   await page.getByRole("button", {name:"Move it now", exact:true}).click();
   await page.getByText("Not moved", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").first().innerText(), "macOS didn't let RichCleaner move it, so it stays on your Desktop. RichCleaner tries again in a minute.", "what happened, plainly");
   assertEqual(await page.getByRole("button", {name:"Show on Desktop", exact:true}).count(), 1, "where it is");
   assertEqual(await page.locator(".kd-now.is-told, .rf-error").count(), 0, "no raw error line");
   await page.close();
 });
 await run.check("several files: each kind of file not moved is told in its own words, and every row can be reached (review of round 140.1)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const dueAt = Date.now() + 86400000;
     const names = Array.from({length:20}, (_, i) => `File ${i + 1}.pdf`);
     const files = names.map((file, i) => ({...window.__entry, id:"m" + i, path:"/Documents/RichCleaner/Board/" + file, original:"/Desktop/" + file, phase:"filed", folder:"Board", scheduled:null}));
     files[19] = {...files[19], path:"/Desktop/File 20.pdf", phase:"draft", scheduled:null, notMoved:"different-file"};
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_details" && args.batch ? Promise.resolve({entries:files}) : invoke(name, args);
     window.__say({id:"batch-9",stage:"batch-result",batch:{total:20,names},noteSaved:true,batchNote:"Board pack",batchResult:{scheduled:20},moveAt:dueAt,moveTime:"day",moveFolder:"Board"});
   });
   await page.evaluate(() => window.__say({stage:"library-changed"}));
   await page.getByText("19 of 20 moved to Board", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").first().innerText(), "A different file now has the name File 20.pdf, so RichCleaner left it on your Desktop.", "the replacement's own words");
   assertEqual(await page.locator(".kd-files li").count(), 20, "one row per file");
   assertEqual(await page.locator(".kd-files").evaluate(list => getComputedStyle(list).overflowY), "auto", "the list scrolls");
   await page.locator(".kd-files li").last().scrollIntoViewIfNeeded();
   assert(await page.locator(".kd-files li").last().isVisible(), "the last row can be reached");
   assertEqual(await page.locator(".kd-files li").last().innerText().then(t => t.replace(/\s+/g, " ").trim()), "File 20.pdf Not moved", "its status");
   await page.close();
 });
 await run.check("the key on a file already described says so, with its time and the six choices (round 140.1 rule 10)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => name === "cleaner_action" && args.action === "move-time:week"
       ? (window.__calls.push([name, args]), Promise.resolve({...window.__waiting,scheduled:{...window.__waiting.scheduled,choice:"week",dueAt:Date.now()+7*86400000}})) : invoke(name, args);
     const due = new Date(); due.setHours(23, 58, 0, 0);
     window.__waiting = {...window.__entry,path:"/Desktop/lease.pdf",phase:"draft",scheduled:{dueAt:due.getTime(),choice:"day",destination:{Category:{folder:"Legal"}}}};
     window.__say({id:"c",stage:"scheduled",already:true,noteSaved:true,entry:window.__waiting});
   });
   await page.getByText("You already described this file", {exact:true}).waitFor();
   assert((await page.locator(".rf-sub").first().innerText()).startsWith("It moves to Legal today at"), "when it moves");
   assert((await page.locator(".rf-sub").first().innerText()).endsWith("Choose another time below or Edit note to change what you said."), "what to do");
   assertEqual(await page.locator(".kd-seg button").count(), 6, "round 140's six choices");
   assertEqual(await page.locator(".kd-seg button.is-gold").innerText(), "In 1 day", "gold on the file's choice");
   assertEqual(await page.locator(".kd kbd").count(), 0, "no space key: nothing is listening");
   assertEqual(await page.getByRole("button", {name:"Move it now", exact:true}).count(), 0, "Move now is one of the six");
   await page.getByRole("button", {name:"In 1 week", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_action" && args.action === "move-time:week" && args.id === "file-1"), "the choice counts from now");
   await page.waitForFunction(() => document.querySelector(".kd-seg button.is-gold")?.textContent === "In 1 week");
   await page.close();
 });
 await run.check("after Undo filing, the key on the restored file offers the six choices and a pick schedules it (round 140.1 rule 10)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     // Described with Move now and filed, then Undo filing: back on the Desktop with its note, no time.
     window.__restored = {...window.__entry,path:"/Desktop/quote.png",phase:"draft",folder:"",undo:null,scheduled:null};
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => {
       if (name === "cleaner_action" && args.action === "undo") { window.__calls.push([name, args]); return Promise.resolve(window.__restored); }
       if (name === "cleaner_action" && args.action === "move-time:day") { window.__calls.push([name, args]); return Promise.resolve({started:true}); }
       return invoke(name, args);
     };
     window.__say({id:"c1",stage:"filed",entry:window.__entry,noteSaved:true});
   });
   await page.getByRole("button", {name:"Undo filing", exact:true}).click();
   await page.getByText("Filing undone. Your note is kept.", {exact:true}).waitFor();
   // The file is selected again and the key pressed: the owner's view of a described Desktop file.
   await page.evaluate(() => window.__say({id:"c2",stage:"draft",already:true,noteSaved:true,entry:window.__restored,
     file:{path:window.__restored.path,name:"quote.png"}}));
   await page.getByText("You already described this file", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").first().innerText(), "RichCleaner does not move it. Choose another time below or Edit note to change what you said.", "it stays until a time is picked");
   assertEqual(await page.locator(".kd-seg button").count(), 6, "round 140's six choices");
   assertEqual(await page.locator(".kd-seg button.is-gold").innerText(), "Never", "it stays on the Desktop: Never, in gold");
   assertEqual(await page.locator(".dh-orb").innerText(), "✓", "the described file's check, as for one with a time");
   assertEqual(await page.getByText("Note saved, not filed", {exact:true}).count(), 0, "not the plain draft line");
   await page.getByRole("button", {name:"In 1 day", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_action" && args.action === "move-time:day" && args.id === "file-1"), "the pick goes to the owner");
   await page.waitForFunction(() => !document.querySelector(".kd-seg button[disabled]"));
   assertEqual(await page.locator(".dh-label").innerText(), "You already described this file", "the started reply paints nothing of its own");
   const dueAt = Date.now() + 86400000;
   await page.evaluate(() => window.__say({id:"r1",stage:"choosing",noteSaved:true,entry:window.__restored,file:{path:window.__restored.path,name:"quote.png"}}));
   await page.getByText("Choosing a folder\u2026", {exact:true}).waitFor();
   await page.evaluate(dueAt => window.__say({id:"r1",stage:"scheduled",noteSaved:true,
     entry:{...window.__restored,scheduled:{dueAt,choice:"day",destination:{Category:{folder:"Home/Kitchen"}}}}}), dueAt);
   assert((await page.locator(".dh-label").innerText()).startsWith("Note saved. On your Desktop until tomorrow at"), "scheduled");
   assertEqual(await page.locator(".rf-sub").first().innerText(), "Then RichCleaner moves it to Home/Kitchen.", "where it goes");
   await page.close();
 });
 await run.check("several files count and use plural words; one not found is told file by file (round 140.1 rule 9)", async () => {
   const page = await open(true);
   await page.evaluate(() => {
     const dueAt = Date.now() + 86400000;
     const files = ["Slides for Friday.png", "Revenue model.xlsx", "Budget 2027.pdf"].map((file, i) => ({...window.__entry, id:"b" + i, path:"/Desktop/" + file, phase:"draft", scheduled:{dueAt,choice:"day"}}));
     window.__batchEntries = files;
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => {
       if (name === "cleaner_action" && args.action === "move-batch-now") {
         window.__batchEntries = files.map((file, i) => i < 2 ? {...file, phase:"filed", folder:"Board", path:"/Documents/RichCleaner/Board/" + file.path.split("/").pop(), scheduled:null}
           : {...file, scheduled:{...file.scheduled, failed:true}, notMoved:"missing"});
         window.__calls.push([name, args]);
         return Promise.resolve({filed:2, failed:1});
       }
       return name === "cleaner_details" && args.batch ? Promise.resolve({entries:window.__batchEntries}) : invoke(name, args);
     };
     window.__say({id:"batch-1",stage:"batch-result",batch:{total:3,names:files.map(f => f.path.split("/").pop())},noteSaved:true,batchNote:"Material for Friday's board review.",
       batchResult:{scheduled:3},moveAt:dueAt,moveTime:"day",moveFolder:"Board"});
   });
   assert((await page.locator(".dh-label").innerText()).startsWith("Note saved. All 3 stay on your Desktop until tomorrow at"), "the count, plural");
   assertEqual(await page.locator(".rf-sub").first().innerText(), "Then RichCleaner moves them to Board.", "them, not it");
   await page.getByRole("button", {name:"Move them now", exact:true}).click();
   await page.getByText("2 of 3 moved to Board", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-sub").first().innerText(), "Budget 2027.pdf is no longer on your Desktop, so it wasn't moved. If you moved or deleted it yourself, there's nothing to do.", "which file and why");
   assertEqual(await page.locator(".kd-files li").allInnerTexts().then(rows => rows.map(row => row.replace(/\s+/g, " ").trim())).then(rows => rows.join(" | ")),
     "Slides for Friday.png Moved to Board | Revenue model.xlsx Moved to Board | Budget 2027.pdf Not found", "one row per file");
   assertEqual(await page.getByRole("button", {name:"Move them now", exact:true}).count(), 0, "not offered again");
   await page.getByRole("button", {name:"Locate original", exact:true}).click();
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_action" && args.action === "locate" && args.id === "b2"), "Locate original for the file not found");
   await page.close();
 });
 await run.check("a paused preview says the recording goes on (round 140.1 rule 5)", async () => {
   const page = await open(true);
   await page.evaluate(() => window.__say({id:"c",stage:"listening",key:7,file:{path:"/Desktop/quote.png",name:"quote.png"}}));
   await page.evaluate(() => window.__listeners["cleaner-preview"]({payload:{id:"c",preview:{paused:true,text:""}}}));
   assertEqual(await page.locator(".dhx-paused").innerText(), "Preview paused", "RichScribe's own tag");
   assertEqual(await page.locator(".dhx-words").innerText(), "Still listening. Every word you say is kept.", "where the words go");
   await page.close();
 });
 await run.check("the window: a file not moved says why in plain words, a waiting file as round 140 drew it, a gone note as a quiet row (round 140.1 rules 7, 11, 12)", async () => {
   const page = await browser.newPage({viewport:{width:1000,height:700}});
   await page.addInitScript(BRIDGE);
   await page.addInitScript(() => {
     const due = Date.now() + 3 * 86400000;
     window.__lease = {...window.__entry, id:"w1", path:"/Desktop/Lease renewal - signed.pdf", phase:"draft", folder:"", note:"Signed lease renewal",
       scheduled:{dueAt:due, choice:"day", failed:true, destination:{Category:{folder:"Legal"}}}, notMoved:"missing"};
     window.__deck = {...window.__entry, id:"w2", path:"/Desktop/Q4 board deck draft.pptx", phase:"draft", folder:"", note:"Draft deck",
       scheduled:{dueAt:due, choice:"week", destination:{Category:{folder:"Board"}}}};
     window.__other2 = {...window.__entry, id:"w3", path:"/Desktop/Contract.pdf", phase:"draft", folder:"", note:"Contract", notMoved:"different-file"};
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = async (name, args) => {
       if (name === "cleaner_list") return {entries:[window.__other2, window.__entry], waiting:[window.__lease, window.__deck], total:4, next:null};
       if (name === "cleaner_details") {
         if (args.id === "gone") throw "Couldn't open the requested note";
         return {entry:[window.__lease, window.__deck, window.__other2, window.__entry].find(e => e.id === args.id), available:true};
       }
       return invoke(name, args);
     };
   });
   await page.goto("file://" + path.join(UI_DIR, "cleaner.html") + "?edit=gone");
   await page.getByText("That note isn't in RichCleaner anymore, so there is nothing to edit. It may have been removed.", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-win > .rf-win-bar + .kd-notice").count(), 1, "a quiet row inside the window, under its title bar");
   assertEqual(await page.locator(".rf-error").count(), 0, "never a box above the title bar");
   await page.locator(".kd-notice").getByRole("button", {name:"OK", exact:true}).click();
   assertEqual(await page.locator(".kd-notice").count(), 0, "OK dismisses it");
   const chipOf = id => page.locator(`[data-select="${id}"] .rf-chip`).innerText();
   assertEqual(await chipOf("w1"), "Couldn't move", "a file that is gone");
   assertEqual(await page.locator('[data-select="w1"] .rf-chip.is-warn svg').count(), 1, "the attention mark");
   assertEqual(await chipOf("w3"), "Not moved", "a different file has its name");
   await page.getByText("RichCleaner couldn't find it", {exact:true}).waitFor();
   const details = page.locator("#cleaner-details");
   assertEqual(await details.locator(".rf-sec-t").first().innerText(), "Not moved", "it leads with Not moved");
   assertEqual(await details.locator(".kd-why").innerText(), "It's no longer on your Desktop. If you moved or deleted it yourself, there's nothing to do. If not, show RichCleaner where it is.", "what to do");
   assertEqual(await details.locator(".kd-seg").count(), 0, "no six choices for a file that cannot move");
   assertEqual(await details.getByRole("button", {name:"Locate original", exact:true}).count(), 1, "Locate original");
   assert(!/No such file|iCloud|RichOS/.test(await details.innerText()), "no system error, no iCloud, no RichOS");
   await page.locator('[data-select="w3"]').click();
   await page.getByText("A different file has its name now", {exact:true}).waitFor();
   await page.locator('[data-select="w2"]').click();
   await details.getByRole("heading", {name:"Still on your Desktop", exact:true}).waitFor();
   assertEqual(await details.locator(".rf-sec p").nth(1).innerText(), "Then RichCleaner moves it to Board. To change that, choose again:", "round 140's sentence");
   await details.getByRole("button", {name:"Show on Desktop", exact:true}).waitFor();
   assertEqual(await details.getByRole("heading", {name:"Where it is", exact:true}).count(), 0, "no Where it is for a waiting file");
   assertEqual(await details.getByRole("heading", {name:"Filing", exact:true}).count(), 0, "no Filing for a waiting file");
   assert((await page.evaluate(() => window.__calls)).some(([name, args]) => name === "cleaner_prefetch" && args.id === "w2"), "a selected row asks macOS for its contents");
   await page.close();
 });
 await run.check("no iCloud anywhere in RichCleaner's words (round 140.1 rule 1)", async () => {
   const fs = require("fs");
   for (const file of ["cleaner.js", "rich-files.js"]) assert(!/iCloud/.test(fs.readFileSync(path.join(UI_DIR, file), "utf8").replace(/\/\/.*$/gm, "")), file + " says iCloud");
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
 await run.check("a note removed while its panel shows keeps the panel quiet", async () => {
   const panel = await open(true);
   await panel.evaluate(() => {
     const scheduled = {dueAt: Date.now() + 10800000};
     window.__say({id:"capture-1",stage:"scheduled",entry:{...window.__entry,path:"/Desktop/quote.png",scheduled},noteSaved:true});
     const invoke = window.__TAURI__.core.invoke;
     window.__TAURI__.core.invoke = (name, args) => {
       if (name !== "cleaner_details") return invoke(name, args);
       window.__detailsAsked = true;
       return Promise.reject("Query returned no rows");
     };
   });
   await panel.getByRole("button", {name:"Move it now",exact:true}).waitFor();
   await panel.evaluate(() => window.__say({stage:"library-changed"}));
   await panel.waitForFunction(() => window.__detailsAsked === true);
   // Two painted frames after the refused lookup: any text it was going to write is on screen.
   await panel.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
   assertEqual(await panel.getByText("Query returned no rows").count(), 0, "no lookup error text in the panel");
   assertEqual(await panel.getByRole("button", {name:"Edit note",exact:true}).count(), 1, "Edit note is still offered");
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
   await page.getByRole("button", {name:"Move them now",exact:true}).waitFor();
   const move = page.getByRole("button", {name:"Move it now",exact:true});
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
 // ROUND 145 (richos-hq design/mockups/rounds/round-145): RichCleaner from the click on the rail. Its
 // setup and settings are a sheet in its own window; the state is beside its name; one row says what
 // is missing; the smallest window shows one pane at a time. `windowWith` is a stateful owner.
 const WINDOW_BRIDGE = S => `(() => {
   const S = Object.assign({enabled:false, setUp:false, scribeOn:true, mic:"allowed", ax:"allowed", owner:"self", folder:"ok", voiceReady:true, files:0, key:7, inboxFirst:false}, ${JSON.stringify(S)});
   window.__S = S; window.__calls = []; window.__listeners = {};
   const status = () => ({enabled:S.enabled, setUp:S.setUp, root:"/Users/dana/Documents/RichCleaner", folderName:"Documents/RichCleaner", folder:S.folder, voiceReady:S.voiceReady, scribeOn:S.scribeOn, key:S.key, theme:"dark", fontScale:100, inboxFirst:S.inboxFirst, operation:{stage:"idle"}});
   const scribe = () => ({ready:true, on:S.scribeOn, key:S.key, mic:S.mic, ax:S.ax, owner:S.owner, keyTap:true});
   const entry = i => ({id:"file-" + i, path:"/Users/dana/Documents/RichCleaner/Board/deck-" + i + ".pdf", note:"Board deck " + i, phase:"filed", folder:"Board", updated:1, inbox:false, pendingSort:false, undo:null, identity:{size:100 + i}, projection:{mode:"embedded", reason:""}});
   window.__TAURI__ = {core:{invoke: async (name, args) => { window.__calls.push([name, args || {}]);
     switch (name) {
       case "cleaner_status": return status();
       case "dictation_status": return scribe();
       case "cleaner_list": { const all = Array.from({length:S.files}, (_, i) => entry(i + 1)); const q = (args.query || "").trim(); const found = q ? all.filter(e => e.note.includes(q)) : all; return {entries:found, total:found.length, next:null, waiting:[]}; }
       case "cleaner_details": return {entry:entry(Number(args.id.split("-")[1])), available:true};
       case "cleaner_set_enabled": if (args.enabled && !S.scribeOn) throw "Turn on RichScribe first"; S.enabled = args.enabled; if (args.enabled) S.setUp = true; return status();
       case "cleaner_set_inbox_first": S.inboxFirst = args.on; return status();
       case "cleaner_choose_root": { const v = status(); if (S.refuse) v.refused = {folderName:"Backup/Archive", disk:"Macintosh HD"}; else S.folder = "ok"; return v; }
       case "dictation_set_on": S.scribeOn = args.on; S.voiceReady = false; if (!S.downloading) setTimeout(() => { S.voiceReady = true; }, 300); return scribe();
       case "dictation_set_key": S.key = args.key; return scribe();
       case "dictation_ask_microphone": S.mic = "asking"; setTimeout(() => { S.mic = "allowed"; }, 400); return scribe();
       case "dictation_ask_accessibility": return false;
       case "dictation_open_settings": if (args.pane === "accessibility") setTimeout(() => { S.ax = "allowed"; }, 400); if (args.pane === "microphone") setTimeout(() => { S.mic = "allowed"; }, 400); return null;
       default: return null;
     } }},
     event:{listen: async (name, fn) => { window.__listeners[name] = fn; return () => {}; }}};
 })();`;
 async function windowWith(S, {width = 900, height = 580, sheet = false} = {}) {
   const page = await browser.newPage({viewport:{width, height}});
   await page.addInitScript(WINDOW_BRIDGE(S));
   await page.goto("file://" + path.join(UI_DIR, "cleaner.html") + (sheet ? "?sheet=1" : ""));
   await page.locator("#cleaner-state:not([hidden])").waitFor();
   return page;
 }
 const called = (page, name, test) => page.evaluate(([name, test]) => window.__calls.some(([n, a]) => n === name && Object.entries(test || {}).every(([k, v]) => a[k] === v)), [name, test]);
 const golds = page => page.locator(".cs-btn.is-gold:visible").allInnerTexts();
 await run.check("Settings in RichOS opens RichCleaner's own window with its sheet, and the rail icon carries the gold dot while RichCleaner needs the user (round 145 rules 1, 9)", async () => {
   const page = await open(false);
   await page.evaluate(() => {
     window.__S = {enabled:true, setUp:true, scribeOn:true, voiceReady:true, folder:"ok"};
     window.__rail = [];
     window.RichNavRail = {setCleaner: state => window.__rail.push(state)};
     window.RichSettings = {registerCleaner: host => { window.__host = host; }};
     window.RichBridge = {invoke: async (name, args) => { window.__calls.push([name, args || {}]); if (name === "cleaner_status") return window.__S;
       if (name === "dictation_status") return {ready:true, on:true, key:7, mic:"denied", ax:"allowed", owner:"self"}; return null; }, listen: async () => () => {}};
   });
   await page.addScriptTag({path:path.join(UI_DIR, "cleaner-settings.js")});
   await page.waitForFunction(() => window.__rail.length > 0 && !!window.__host);
   assertEqual(JSON.stringify(await page.evaluate(() => window.__rail.at(-1))), JSON.stringify({needs:true}), "on and missing the microphone: the dot");
   await page.evaluate(() => window.__host.open());
   assert(await called(page, "cleaner_open_window", {sheet:true}), "the Settings row opens RichCleaner's window with its sheet");
   assert(!(await called(page, "cleaner_open_main")), "nothing opens in the RichOS window");
   assertEqual(await page.locator("#cleaner-settings").count(), 0, "no RichCleaner sheet in the RichOS window");
   await page.evaluate(() => { window.__S.enabled = false; window.dispatchEvent(new Event("focus")); });
   await page.waitForFunction(() => window.__rail.at(-1).needs === false);
   await page.close();
   // The rail item itself, in the RichOS window.
   const main = await browser.newPage({viewport:{width:1400, height:900}});
   await main.goto("file://" + path.join(UI_DIR, "index.html"));
   await leaveHome(main);
   await main.evaluate(() => window.RichNavRail.setCleaner({needs:true}));
   assertEqual(await main.locator("#nr-cleaner .nr-dot").isVisible(), true, "the gold dot RichScribe uses");
   assertEqual(await main.locator("#nr-cleaner").getAttribute("aria-label"), "RichCleaner, needs you", "said, not only shown");
   await main.evaluate(() => window.RichNavRail.setCleaner({needs:false}));
   assertEqual(await main.locator("#nr-cleaner .nr-dot").isVisible(), false, "gone once nothing is missing");
   assertEqual(await main.locator("#nr-cleaner").getAttribute("aria-label"), "RichCleaner", "its plain name again");
   await main.close();
 });
 await run.check("the first click opens setup in the window, and its one gold button always does the next thing, in place (round 145 rules 2, 4, 5)", async () => {
   const page = await windowWith({scribeOn:false, mic:"unknown", ax:"unknown"});
   await page.getByRole("dialog", {name:"Set up RichCleaner"}).waitFor();
   assertEqual(await page.locator("#cleaner-state").innerText(), "Not set up", "the state beside the name");
   assertEqual((await page.locator(".cs-foot p").innerText()).trim(), "Three things left before you start.", "how much is left");
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Turn on RichScribe"]), "one gold button: RichScribe first");
   assertEqual(await page.locator(".cs-row.is-warn .cs-t").first().innerText(), "RichScribe is off", "the missing row says what it is");
   await page.locator(".cs-foot .cs-btn.is-gold").click();
   assert(await called(page, "dictation_set_on", {on:true}), "RichScribe turns on with its own switch's call, without leaving the window");
   await page.waitForFunction(() => document.querySelector(".cs-foot .is-gold")?.textContent === "Allow microphone");
   await page.locator(".cs-foot .cs-btn.is-gold").click();
   assert(await called(page, "dictation_ask_microphone"), "Allow microphone asks macOS");
   await page.getByText("Answer macOS", {exact:true}).waitFor();
   await page.waitForFunction(() => document.querySelector(".cs-foot .is-gold")?.textContent === "Open System Settings");
   assert(await called(page, "dictation_permissions_changed", {forward:false}), "macOS's answer is noticed with no second press, and the window stays where it is");
   await page.locator(".cs-foot .cs-btn.is-gold").click();
   assert(await called(page, "dictation_open_settings", {pane:"accessibility"}), "Open System Settings opens Privacy & Security, Accessibility");
   await page.getByText("Turn on RichOS in System Settings", {exact:true}).waitFor();
   await page.waitForFunction(() => document.querySelector(".cs-foot .is-gold")?.textContent === "Turn on RichCleaner");
   assertEqual((await page.locator(".cs-foot p").innerText()).trim(), "Everything is ready.", "nothing left");
   assertEqual(await page.locator(".cs-row.is-ok").count(), 3, "every ready item is one line with a check");
   assertEqual(await page.locator(".cs-row.is-warn, .cs-row.is-busy").count(), 0, "nothing missing or waiting");
   await page.locator(".cs-foot .cs-btn.is-gold").click();
   assert(await called(page, "cleaner_set_enabled", {enabled:true}), "Turn on RichCleaner turns it on");
   await page.getByRole("heading", {name:"A clear Desktop starts here", exact:true}).waitFor();
   assertEqual(await page.locator(".cs-sheet").count(), 0, "the sheet closes on the window that shows how to use it");
   assertEqual(await page.locator(".cs-empty .cs-steps").innerText().then(t => t.includes("Tap F7 again. RichCleaner will take care of it.")), true, "the steps carry the user's own key");
   assertEqual(await page.locator("#cleaner-state").innerText(), "On", "On beside the name");
   assertEqual(await page.locator("#cleaner-search").isDisabled(), true, "nothing to search yet");
   await page.close();
 });
 await run.check("setup closed without turning on says so and offers it again; nothing waits on the voice download (round 145 rule 7)", async () => {
   let page = await windowWith({});
   await page.getByRole("button", {name:"Close", exact:true}).click();
   await page.getByRole("heading", {name:"RichCleaner isn't set up yet", exact:true}).waitFor();
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Set up RichCleaner"]), "the one gold button sets it up");
   await page.getByRole("button", {name:"Set up RichCleaner", exact:true}).click();
   await page.getByRole("dialog", {name:"Set up RichCleaner"}).waitFor();
   await page.close();
   page = await windowWith({voiceReady:false});
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Turn on RichCleaner"]), "Turn on is still offered while the voice downloads");
   assertEqual(await page.locator(".cs-row.is-busy .cs-t").innerText(), "RichScribe is getting its voice ready", "one quiet row says so");
   await page.locator(".cs-foot .cs-btn.is-gold").click();
   await page.locator("#cleaner-state.is-busy").waitFor();
   assertEqual(await page.locator("#cleaner-state").innerText(), "Getting ready", "Getting ready beside the name");
   assertEqual(await page.locator("#cleaner-need").innerText(), "RichScribe is getting its voice ready. RichCleaner starts listening when it's done.", "and one quiet row under the title bar");
   await page.close();
 });
 // During the voice download every press of the gold button used to do nothing. Each progress
 // announcement read the state again and rebuilt the sheet, so press and release fell on two copies of
 // the button. Here the download announces itself every 4 ms and every press is held 120 ms, as a hand does.
 await run.check("every button in the window and its sheet works while the voice download announces its progress (round 145 rule 7)", async () => {
   const storm = page => page.evaluate(() => { let received = 0; window.__storm = setInterval(() => window.__listeners["rich://voice-model"]({payload:{phase:"downloading", modelId:"small.en", received:received += 2438071, total:487614201}}), 4); });
   async function press(page, selector, then) {
     // Found, scrolled to and measured in one go: on main the node is replaced every few milliseconds.
     const box = await page.evaluate(selector => { const node = document.querySelector(selector); node.scrollIntoView({block:"nearest"}); const r = node.getBoundingClientRect(); return {x:r.x, y:r.y, width:r.width, height:r.height}; }, selector);
     await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
     await page.mouse.down(); await page.waitForTimeout(120); await page.mouse.up();
     await page.waitForFunction(then.fn || (([name, test]) => window.__calls.some(([n, a]) => n === name && Object.entries(test || {}).every(([k, v]) => a[k] === v))), then.fn ? undefined : [then.call, then.args])
       .catch(() => { throw new Error(`${selector} pressed during the download did nothing (${then.call || then.fn})`); });
   }
   const gold = text => ({fn: new Function(`return document.querySelector(".cs-foot .is-gold")?.textContent === ${JSON.stringify(text)}`)});
   const shown = selector => ({fn: new Function(`return !!document.querySelector(${JSON.stringify(selector)})`)});
   const gone = selector => ({fn: new Function(`return !document.querySelector(${JSON.stringify(selector)})`)});
   let page = await windowWith({scribeOn:false, mic:"unknown", ax:"unknown", voiceReady:false, downloading:true});
   await page.getByRole("dialog", {name:"Set up RichCleaner"}).waitFor();
   await storm(page);
   const before = await page.evaluate(() => window.__calls.filter(([n]) => n === "cleaner_status").length);
   await press(page, ".cs-foot .cs-btn.is-gold", {call:"dictation_set_on", args:{on:true}});
   assert(await page.evaluate(n => window.__calls.filter(([c]) => c === "cleaner_status").length > n + 5, before), "the window read its state again and again while the button was held");
   await page.waitForFunction(gold("Allow microphone").fn);
   await press(page, ".cs-foot .cs-btn.is-gold", {call:"dictation_ask_microphone"});
   await page.waitForFunction(gold("Open System Settings").fn);
   await press(page, ".cs-foot .cs-btn.is-gold", {call:"dictation_open_settings", args:{pane:"accessibility"}});
   await page.waitForFunction(gold("Turn on RichCleaner").fn);
   assertEqual(await page.locator(".cs-row.is-busy .cs-t").first().innerText(), "RichScribe is getting its voice ready", "the download still shows in its row");
   await press(page, ".cs-foot .cs-btn.is-gold", {call:"cleaner_set_enabled", args:{enabled:true}});
   await page.waitForFunction(gone(".cs-sheet").fn);
   await press(page, "#cleaner-state", shown('[role="dialog"][aria-labelledby="cs-title"]'));
   await press(page, '.cs-sheet [data-action="keys"]', shown(".cs-keys"));
   await press(page, '.cs-keys [data-k="9"]', {call:"dictation_set_key", args:{key:9}});
   await press(page, '.cs-sheet [data-action="inbox"]', {call:"cleaner_set_inbox_first", args:{on:true}});
   await press(page, '.cs-sheet [data-row="folder"] .cs-btn', {call:"cleaner_choose_root"});
   await press(page, '.cs-sheet [data-action="toggle"]', {call:"cleaner_set_enabled", args:{enabled:false}});
   await press(page, '.cs-foot [data-action="close-sheet"]', gone(".cs-sheet"));
   await press(page, '.cs-empty [data-action="turn-on"]', {fn: () => window.__calls.filter(([n, a]) => n === "cleaner_set_enabled" && a.enabled === true).length === 2});
   await press(page, "#cleaner-state", shown(".cs-sheet"));
   await press(page, ".cs-sheet .cs-x", gone(".cs-sheet"));
   await page.evaluate(() => { window.__S.mic = "denied"; });
   await page.waitForFunction(shown('#cleaner-need [data-action="allow-mic"]').fn);
   await press(page, '#cleaner-need [data-action="allow-mic"]', {call:"dictation_open_settings", args:{pane:"microphone"}});
   await page.close();
   page = await windowWith({voiceReady:false, downloading:true});
   await page.getByRole("dialog", {name:"Set up RichCleaner"}).waitFor();
   await storm(page);
   await press(page, ".cs-sheet .cs-x", gone(".cs-sheet"));
   await press(page, '.cs-empty [data-action="setup"]', shown(".cs-sheet"));
   await page.close();
 });
 await run.check("settings: the switch, the key chosen in place, Clear my Desktop right away, and Escape closing from the top (round 145 rules 5, 14)", async () => {
   const page = await windowWith({enabled:true, setUp:true, files:3});
   assertEqual(await page.locator(".cs-sheet").count(), 0, "set up: the window opens on the files");
   await page.locator("#cleaner-state").click();
   await page.getByRole("dialog", {name:"RichCleaner settings"}).waitFor();
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Done"]), "nothing needs the user: Done is the gold one");
   assertEqual(await page.locator(".dict-card-title").innerText(), "RichCleaner is on", "the switch card");
   await page.getByRole("button", {name:"Change", exact:true}).first().click();
   assertEqual(await page.locator(".cs-keys button").count(), 19, "F1 to F19, as RichScribe allows");
   assertEqual(await page.locator('.cs-keys button[aria-pressed="true"]').innerText(), "F7", "the current key");
   assertEqual(await page.locator(".cs-keys p").innerText(), "Changing it here changes it in RichScribe too.", "says it is RichScribe's key too");
   await page.keyboard.press("Escape");
   assertEqual(await page.locator(".cs-keys").count(), 0, "Escape closes the key chooser first");
   assertEqual(await page.locator(".cs-sheet").count(), 1, "and leaves the sheet");
   await page.getByRole("button", {name:"Change", exact:true}).first().click();
   await page.locator('.cs-keys button[data-k="9"]').click();
   assert(await called(page, "dictation_set_key", {key:9}), "the key is chosen in place");
   await page.waitForFunction(() => document.getElementById("cleaner-note")?.nextElementSibling?.textContent.includes("tap F9"));
   await page.waitForFunction(() => document.querySelector(".dict-card-sub kbd")?.textContent === "F9");
   await page.getByRole("switch", {name:"Clear my Desktop right away"}).click();
   assert(await called(page, "cleaner_set_inbox_first", {on:true}), "Clear my Desktop right away is saved");
   await page.evaluate(() => { window.__S.scribeOn = false; });
   await page.getByRole("switch", {name:"RichCleaner", exact:true}).click();
   assert(await called(page, "cleaner_set_enabled", {enabled:false}), "the switch turns it off");
   await page.waitForFunction(() => document.querySelector(".dict-card-title")?.textContent === "RichCleaner is off");
   await page.keyboard.press("Escape");
   assertEqual(await page.locator(".cs-sheet").count(), 0, "then Escape closes the sheet");
   assertEqual(await page.locator("#cleaner-need").innerText().then(t => t.startsWith("RichCleaner is off. Nothing new is filed")), true, "turned off with files: one row says so");
   await page.locator("#cleaner-need").getByRole("button", {name:"Turn on", exact:true}).click();
   assert(await called(page, "dictation_set_on", {on:true}), "RichScribe off: Turn on turns it on first");
   assert(await called(page, "cleaner_set_enabled", {enabled:true}), "and turns RichCleaner back on");
   await page.close();
 });
 await run.check("Needs you: the status button and one row fix it, and settings opened from it shows that row with the only gold button (round 145 rules 8, 9)", async () => {
   const page = await windowWith({enabled:true, setUp:true, files:3, mic:"denied"}, {width:650, height:480});
   assertEqual(await page.locator("#cleaner-state").innerText(), "Needs you", "Needs you beside the name");
   assertEqual(await page.locator("#cleaner-need p").innerText(), "RichCleaner can't hear you: the microphone isn't allowed.", "one row names the missing thing");
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Allow microphone"]), "with the button that fixes it");
   await page.locator("#cleaner-state").click();
   await page.getByRole("dialog", {name:"RichCleaner settings"}).waitFor();
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Allow microphone"]), "under the sheet the row's button is not gold; the sheet's row has the only gold one");
   const inView = await page.evaluate(() => { const body = document.querySelector(".cs-body"), row = document.querySelector('.cs-sheet [data-row="needs"]'); const b = body.getBoundingClientRect(), r = row.getBoundingClientRect(); return r.top >= b.top - 1 && r.top < b.bottom - 40; });
   assert(inView, "the sheet opens scrolled to What RichCleaner needs");
   await page.locator(".cs-sheet .cs-btn.is-gold").click();
   assert(await called(page, "dictation_open_settings", {pane:"microphone"}), "asked before and refused: System Settings, Microphone");
   await page.waitForFunction(() => document.querySelector("#cleaner-state")?.textContent === "On");
   await page.close();
 });
 await run.check("the folder: one on another disk is refused in its row, a gone one is said in its row and under the title bar (round 145 rule 10)", async () => {
   let page = await windowWith({enabled:true, setUp:true, files:3, refuse:true});
   await page.locator("#cleaner-state").click();
   await page.locator('.cs-sheet [data-row="folder"] .cs-btn').click();
   await page.getByText("Backup/Archive is on another disk", {exact:true}).waitFor();
   assertEqual(await page.locator('.cs-row[data-row="folder"] .cs-s').innerText(), "Choose a folder on Macintosh HD, the disk your Desktop is on, so files are moved, never copied.", "in the row, naming the disk");
   assertEqual(JSON.stringify(await golds(page)), JSON.stringify(["Choose a folder"]), "its button is the gold one");
   await page.close();
   page = await windowWith({enabled:true, setUp:true, files:3, folder:"missing", refuse:true});
   await page.locator("#cleaner-need .cs-btn").click();
   await page.getByText("Backup/Archive is on another disk", {exact:true}).waitFor();
   assertEqual(await page.locator(".cs-sheet").count(), 1, "chosen from the notice row, the refusal is said in the sheet's folder row");
   await page.close();
   page = await windowWith({enabled:true, setUp:true, files:3, folder:"missing"});
   assertEqual(await page.locator("#cleaner-need p").innerText(), "Your RichCleaner folder isn't there anymore, so new files stay on your Desktop.", "under the title bar");
   await page.locator("#cleaner-state").click();
   await page.getByText("Documents/RichCleaner isn't there anymore", {exact:true}).waitFor();
   await page.close();
 });
 await run.check("the sheet never leaves the window, at the default and the smallest size: its foot shows and its last line scrolls into view (round 145 rules 3, 13)", async () => {
   for (const [width, height] of [[900, 580], [650, 480]]) for (const S of [{scribeOn:false, mic:"unknown", ax:"unknown"}, {enabled:true, setUp:true, files:3, mic:"denied"}]) {
     const page = await windowWith(S, {width, height, sheet:true});
     await page.locator(".cs-sheet").waitFor();
     const fit = await page.evaluate(() => {
       const sheet = document.querySelector(".cs-sheet"), body = sheet.querySelector(".cs-body"), foot = sheet.querySelector(".cs-foot"), bar = document.querySelector(".rf-win-bar");
       body.scrollTop = body.scrollHeight;
       const s = sheet.getBoundingClientRect(), f = foot.getBoundingClientRect(), b = body.getBoundingClientRect(), last = body.lastElementChild.getBoundingClientRect();
       return {top: Math.round(s.top - bar.getBoundingClientRect().bottom), bottom: Math.round(innerHeight - s.bottom), foot: f.bottom <= innerHeight && f.top >= 0, last: last.bottom <= b.bottom + 1,
         art: [...sheet.querySelectorAll(".cs-steps svg")].filter(n => n.getClientRects().length).length};
     });
     assertEqual(fit.top, 0, `${width}×${height}: it hangs from the title bar`);
     assert(fit.bottom >= 12, `${width}×${height}: never taller than the window minus 12 px (${fit.bottom} px left)`);
     assert(fit.foot, `${width}×${height}: its foot is in view`);
     assert(fit.last, `${width}×${height}: its last line scrolls into view`);
     if (!S.setUp) assertEqual(fit.art, height < 540 ? 0 : 3, `${width}×${height}: ${height < 540 ? "a short window's steps are one numbered line" : "the steps drawn"}`);
     await page.close();
   }
 });
 await run.check("the smallest window shows one pane at a time: the list, then a row's details over it with All files (round 145 rule 11)", async () => {
   const page = await windowWith({enabled:true, setUp:true, files:3}, {width:650, height:480});
   await page.locator('[data-select="file-1"]').waitFor();
   assertEqual(await page.locator("#cleaner-list").isVisible(), true, "the list first");
   assertEqual(await page.locator("#cleaner-details").isVisible(), false, "no details beside it");
   await page.locator('[data-select="file-2"]').click();
   await page.getByRole("button", {name:"All files", exact:true}).waitFor();
   assertEqual(await page.locator("#cleaner-list").isVisible(), false, "the details over the list");
   await page.getByRole("button", {name:"All files", exact:true}).click();
   assertEqual(await page.locator("#cleaner-list").isVisible(), true, "All files goes back");
   await page.locator('[data-select="file-3"]').click();
   await page.getByRole("button", {name:"All files", exact:true}).waitFor();
   await page.keyboard.press("Escape");
   assertEqual(await page.locator("#cleaner-list").isVisible(), true, "Escape goes back too");
   await page.evaluate(() => window.__listeners["rich://cleaner-edit"]({payload:"file-2"}));
   await page.getByRole("textbox", {name:"Your note"}).waitFor();
   assertEqual(await page.locator("#cleaner-list").isVisible(), false, "Edit note from the capture panel opens the note itself, over the list");
   await page.setViewportSize({width:900, height:580});
   assertEqual(await page.getByRole("button", {name:"All files", exact:true}).isVisible(), false, "a wide window shows both, with no way back to show");
   await page.close();
 });
 await run.check("off and empty, the window says so and turns it on in place; a search that finds nothing says so in the app's words (round 145)", async () => {
   let page = await windowWith({enabled:false, setUp:true});
   await page.getByRole("heading", {name:"RichCleaner is off", exact:true}).waitFor();
   await assertCleanerIcon(page, ".rf-win-bar .app-title-icon", "window title icon");
   await assertCleanerIcon(page, ".rf-empty img", "off state icon");
   assertEqual(await page.locator("#cleaner-state").innerText(), "Off", "Off beside the name");
   await page.getByRole("button", {name:"Turn on RichCleaner", exact:true}).click();
   assert(await called(page, "cleaner_set_enabled", {enabled:true}), "Turn on RichCleaner turns it on, in the window");
   assert(!(await called(page, "cleaner_open_main")), "never in the RichOS window");
   await page.getByRole("heading", {name:"A clear Desktop starts here", exact:true}).waitFor();
   await page.close();
   page = await windowWith({enabled:true, setUp:true, files:3});
   await page.getByRole("searchbox").fill("insurance");
   await page.getByText("Search results", {exact:true}).waitFor();
   assertEqual(await page.locator(".rf-empty h3").innerText(), "No matching files", "no-results heading");
   assertEqual(await page.locator(".rf-empty p").innerText(), "Try a different filename or words from your note.", "no-results help");
   await assertCleanerIcon(page, ".rf-empty img", "no search matches icon");
   await page.close();
 });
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
