/* RichCleaner in the RichOS window (round 145): its Settings row and its rail dot. Its setup and
   settings are a sheet in RichCleaner's own window, never here (rule 1): the Settings row opens
   that window with the sheet showing. */
(function(){
  "use strict";
  const bridge=window.RichBridge;if(!bridge)return;
  let cleaner=null,scribe=null,registered=false,reading=null,again=false;
  const call=(name,args)=>bridge.invoke(name,args || {});
  const open=()=>call("cleaner_open_window",{sheet:true});
  const library=()=>call("cleaner_open_window");
  // The Settings row says what the status button in RichCleaner's window says (rule 8).
  function paint(){
    const state=cleaner && window.RichCleanerState ? window.RichCleanerState.of(cleaner,scribe,0) : null;
    const row=document.getElementById("set-cleaner-state");
    if(row)row.textContent=state ? state.label : "";
    // Rule 9: while RichCleaner is on and something it needs is missing, the rail icon carries
    // RichScribe's gold dot and says so.
    if(state && window.RichNavRail && window.RichNavRail.setCleaner)window.RichNavRail.setCleaner({needs:state.dot});
  }
  async function read(){
    if(reading){again=true;return reading;}
    reading=(async()=>{
      try{
        [cleaner,scribe]=await Promise.all([call("cleaner_status"),call("dictation_status").catch(()=>null)]);
        if(!registered && scribe && scribe.ready && window.RichSettings){registered=true;window.RichSettings.registerCleaner({open,paint:()=>{paint();read();}});}
        paint();
      }catch(e){console.warn("[RichCleaner] "+e);}
    })();
    try{await reading;}finally{reading=null;}
    if(again){again=false;return read();}
  }
  if(bridge.listen){
    bridge.listen("rich://cleaner-status",()=>read());
    bridge.listen("rich://dictation",()=>read());
  }
  // A permission turned off in System Settings sends no event: coming back to RichOS reads again,
  // and so does RichScribe's sheet closing (RichScribe turned off or on there).
  window.addEventListener("focus",()=>read());
  for(const name of ["richos:dictation-set-up","richos:dictation-key-changed"])window.addEventListener(name,()=>read());
  new MutationObserver(records=>{if(records.some(r=>r.target.id==="dictation-sheet" && r.target.hidden))read();})
    .observe(document.body,{subtree:true,attributes:true,attributeFilter:["hidden"]});
  window.RichCleaner={open,library};read();
})();
