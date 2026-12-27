import Foundation

/// JavaScript shims injected into Arena pages after load.
///
/// These mirror the Android client's shims in `MainActivity.java`:
/// the share shim wires `navigator.share`/`navigator.canShare` to the native
/// share sheet, the viewport shim reports when the page is scrolled to the very
/// top (pull-to-refresh gating), and the blob shim intercepts `blob:`/`data:`
/// downloads — which `WKWebView` cannot save on its own — and hands the bytes
/// to native code through the `arenaNative` script message handler.
///
/// The share/viewport shims were ported from the Android `WebMessageListener`
/// bridge (`window.arenaAndroid`) to `WKScriptMessageHandler`
/// (`window.webkit.messageHandlers.arenaNative`); the same per-shim page-side
/// guards (`window.__arenaNativeShim`, `window.__arenaViewportShim`) are kept.
enum WebShims {

    static let share = #"""(function(){try{if(window.__arenaNativeShim){return;}window.__arenaNativeShim=true;var handler=(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.arenaNative);if(!handler){return;}function send(payload){try{handler.postMessage(payload);}catch(e){}}if(typeof navigator.share!=='function'){navigator.share=function(data){data=data||{};send({type:'share',title:data.title||'',text:data.text||'',url:data.url||''});return Promise.resolve();};navigator.canShare=function(){return true;};}}catch(e){}})();"""#

    static let viewport = #"""(function(){try{if(window.__arenaViewportShim){return;}window.__arenaViewportShim=true;var handler=(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.arenaNative);if(!handler){return;}var last=null,scrolled=[],pending=false,lastReport=0,ready=false;function root(){var d=document.scrollingElement||document.documentElement;return (window.pageYOffset||(d&&d.scrollTop)||0)<=0;}function track(el){if(!el||el.nodeType!==1){return;}var i=scrolled.indexOf(el);if(el.scrollTop>1){if(i<0){scrolled.push(el);}}else if(i>=0){scrolled.splice(i,1);}}function compute(){if(!root()){return false;}for(var i=scrolled.length-1;i>=0;i--){var el=scrolled[i];if(!el.isConnected||el.scrollTop<=1){scrolled.splice(i,1);continue;}var r=el.getBoundingClientRect();if(r.bottom>0&&r.top<window.innerHeight&&r.right>0&&r.left<window.innerWidth){return false;}}return true;}function report(){pending=false;var now=Date.now();if(now-lastReport<120){schedule();return;}lastReport=now;var atTop=ready&&compute();if(atTop===last){return;}last=atTop;try{handler.postMessage({type:'viewport',atTop:atTop});}catch(e){}}function schedule(){if(pending){return;}pending=true;var wait=120-(Date.now()-lastReport);if(wait>0){setTimeout(report,wait);return;}(window.requestAnimationFrame||function(cb){setTimeout(cb,16);})(report);}window.addEventListener('scroll',function(e){ready=true;track(e.target===document?(document.scrollingElement||document.documentElement):e.target);schedule();},{capture:true,passive:true});window.addEventListener('touchstart',function(e){var el=e.target;while(el&&el!==document){track(el);el=el.parentElement;}ready=true;schedule();},{passive:true});window.addEventListener('resize',schedule,{passive:true});window.addEventListener('load',schedule);setTimeout(schedule,0);setTimeout(schedule,400);setTimeout(schedule,1500);}catch(e){}})();"""#

    static let blobDownload = #"""(function(){try{
if(window.__arenaBlobShim){return;}window.__arenaBlobShim=true;
var handler=(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.arenaNative);
if(!handler){return;}
function send(p){try{handler.postMessage(p);}catch(e){}}
function handleBlob(url,filename){
send({type:'blobStart'});
fetch(url).then(function(r){return r.blob();}).then(function(b){
var fr=new FileReader();
fr.onload=function(){send({type:'blobDownload',dataUrl:fr.result,filename:filename||'',mime:b.type||''});};
fr.onerror=function(){send({type:'blobError'});};
fr.readAsDataURL(b);
}).catch(function(){send({type:'blobError'});});
}
document.addEventListener('click',function(e){
var t=e.target;
var a=(t&&t.closest)?t.closest('a'):null;
if(!a){return;}
var href=a.getAttribute('href')||'';
var lower=href.toLowerCase();
if(lower.indexOf('blob:')===0){e.preventDefault();e.stopPropagation();handleBlob(href,a.getAttribute('download')||'');}
else if(lower.indexOf('data:')===0){e.preventDefault();e.stopPropagation();send({type:'dataDownload',url:href,filename:a.getAttribute('download')||''});}
},true);
var proto=window.HTMLAnchorElement&&window.HTMLAnchorElement.prototype;
if(proto&&proto.click&&!proto.__arenaPatched){
var orig=proto.click;
proto.__arenaPatched=true;
proto.click=function(){
try{
var href=this.getAttribute('href')||'';
var lower=href.toLowerCase();
if(lower.indexOf('blob:')===0){handleBlob(href,this.getAttribute('download')||'');return;}
if(lower.indexOf('data:')===0){send({type:'dataDownload',url:href,filename:this.getAttribute('download')||''});return;}
}catch(e){}
return orig.apply(this,arguments);
};
}
}catch(e){}})();"""#

    /// Captures page JavaScript errors (including hydration failures from
    /// features missing in older WebKit builds) and forwards them to the
    /// crash log as `jserror` messages. Injected at document start via a
    /// WKUserScript so early parse/hydration errors are caught too; the
    /// native side throttles and origin-locks handling.
    static let errorCapture = #"""(function(){try{
if(window.__arenaErrorShim){return;}window.__arenaErrorShim=true;
var handler=(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.arenaNative);
if(!handler){return;}
function send(p){try{handler.postMessage(p);}catch(e){}}
function clip(v){return String(v||'').slice(0,1200);}
window.addEventListener('error',function(e){
send({type:'jserror',message:clip(e.message),source:clip(e.filename),line:e.lineno||0,col:e.colno||0,error:clip(e.error&&e.error.stack)});
},true);
window.addEventListener('unhandledrejection',function(e){
var r=e.reason;
send({type:'jserror',message:clip('Unhandled rejection: '+(r&&r.message||r)),source:'',line:0,col:0,error:clip(r&&r.stack)});
},true);
}catch(e){}})();"""#

    /// Feature-detected polyfills for APIs missing in older WebKit builds
    /// (e.g. iOS 16.3), injected at document start for the main frame.
    /// Each is a no-op when the API already exists. These cover common
    /// *runtime* gaps only — they cannot fix syntax the old parser
    /// rejects (that is what the `jserror` log is for), and they do not
    /// make the engine any newer (for that, see the Reynard note in
    /// ios/README.md).
    static let polyfills = #"""(function(){try{
if(window.__arenaPolyfills){return;}window.__arenaPolyfills=true;
if(!('hasOwn' in Object)){Object.hasOwn=function(o,p){return Object.prototype.hasOwnProperty.call(o,p);};}
if(typeof structuredClone!=='function'){window.structuredClone=function(v){return v===undefined?undefined:JSON.parse(JSON.stringify(v));};}
if(!URL.canParse){URL.canParse=function(u){try{new URL(u);return true;}catch(e){return false;}};}
if(!Promise.withResolvers){Promise.withResolvers=function(){var resolve,reject;var promise=new Promise(function(res,rej){resolve=res;reject=rej;});return {promise:promise,resolve:resolve,reject:reject};};}
if(!Array.prototype.at){Array.prototype.at=function(n){var len=this.length;var i=n<0?len+n:n;return (i<0||i>=len)?undefined:this[i];};}
if(!String.prototype.replaceAll){String.prototype.replaceAll=function(s,r){return this.split(s).join(r);};}
}catch(e){}})();"""#
}
