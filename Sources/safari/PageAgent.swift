enum PageAgent {
    /// Returned by the call wrapper when the agent is not in the page yet.
    static let absent = "__smcp_absent__"

    /// Runs in the page's own JavaScript world: hooks console, fetch and XHR, answers
    /// dialogs, and runs `js` code. It is the extension's main.js, injected at document_start
    /// in every frame; the agent reaches it through `__smcp_q`/`__smcp_r` events from the
    /// extension's isolated world.
    static let mainSource = #"""
    (function(){
    if(window.__smcpM)return;
    var M=window.__smcpM={con:null,net:null,slots:{},v:2,abortableXHR:true};
    // safari route for this tab's own fetch/XHR, kept per tab and site in sessionStorage so they
    // apply from the start of the next load. Network rules cannot be limited to one tab in
    // Safari, so the tab's fetch/XHR are routed here. A mocked request keeps its URL plus a
    // secret marker (mk); a network rule for that marker alone sends it to the daemon's mock
    // server. Fetching the http mock server directly would be blocked on https pages.
    // The copy (M.R) is {o: tag, t: lease in ms, x: lease end, l: routes}. Routes apply only until
    // x, which the daemon renews while it runs, so a copy no daemon clears (it crashed, the tab left
    // the site, the tab was lost) stops altering requests, and sending the mock marker to the real
    // server, within one lease. The tag names the daemon and the list's version: every agent call
    // says which tag its daemon stands behind (rchk), and any other copy is dropped.
    var RK='__smcp_routes',DN=Date.now,RX=[],LEASE=2220000;M.R=null;
    function rset(s){var c=null;try{c=JSON.parse(s||'null')}catch(e){}RX=[];M.R=c&&typeof c.o==='string'&&c.t>0&&c.x>0&&c.l&&c.l.length?c:null;monline()}
    function rput(c){RX=[];M.R=c;try{c?sessionStorage.setItem(RK,JSON.stringify(c)):sessionStorage.removeItem(RK)}catch(e){}monline()}
    // safari network offline: a block-everything route flagged off; the page also reads navigator.onLine
    // false and gets offline/online events. The getter goes in only once a tab is taken offline.
    var on0=null;M.off=false;
    function monline(){var c=M.R,off=!!(c&&DN()<c.x&&c.l.some(function(r){return r.off}));if(off===M.off)return;M.off=off;
      if(off&&!on0){var d=Object.getOwnPropertyDescriptor(Navigator.prototype,'onLine');if(d&&d.get){on0=d.get;Object.defineProperty(Navigator.prototype,'onLine',{configurable:true,enumerable:true,get:function(){return M.off?false:on0.call(this)}})}}
      try{if(document.readyState!=='loading')dispatchEvent(new Event(off?'offline':'online'))}catch(e){}}
    // At load, a copy out of its lease, or a bare list from a main.js before leases, is removed.
    try{var s0=sessionStorage.getItem(RK);if(s0){rset(s0);if(!M.R||DN()>=M.R.x)rput(null)}}catch(e){}
    function rx(p){if(p.slice(0,3)==='re:')return new RegExp(p.slice(3),'i');var l=p.toLowerCase();if(p.indexOf('*')<0)return{test:function(u){return u.toLowerCase().indexOf(l)>=0}};
      return new RegExp('^'+p.replace(/[.+?^${}()|[\]\\]/g,'\\$&').replace(/\*/g,'.*')+'$','i')}
    function route(u){var c=M.R,l=c&&DN()<c.x&&c.l;if(!l)return null;var abs;try{abs=new URL(u,location.href).href}catch(e){abs=String(u)}abs=abs.split('#')[0];
      for(var i=l.length-1;i>=0;i--){var r=l[i];if(r.k==='lag')continue;try{var x=RX[i]||(RX[i]=rx(r.p));if(x.test(abs))return{r:r,abs:abs}}catch(e){}}return null}
    // safari network slow: ms to hold a matching request before it is sent (the newest lag route).
    function lag(u){var c=M.R,l=c&&DN()<c.x&&c.l;if(!l)return 0;var abs;try{abs=new URL(u,location.href).href}catch(e){abs=String(u)}
      for(var i=l.length-1;i>=0;i--){var r=l[i];if(r.k!=='lag')continue;try{var x=RX[i]||(RX[i]=rx(r.p));if(x.test(abs))return Math.max(0,+r.ms||0)}catch(e){}}return 0}
    // Where a routed request goes instead: the mock server, the --redirect target, or null (unchanged).
    function dest(t){if(t.r.k==='redirect')return t.r.to;if(t.r.k!=='mock')return null;var u=t.abs.split('#')[0];return u+(u.indexOf('?')<0?'?':'&')+t.r.mk}
    // Same-origin frames share the tab's sessionStorage: pick up routes set or cleared after they
    // loaded. A page back from the back-forward cache missed those events and reads them again.
    addEventListener('storage',function(e){if(e.key===RK||e.key===null)try{if(e.storageArea===sessionStorage)rset(e.newValue)}catch(x){}});
    addEventListener('pageshow',function(e){if(e.persisted)try{rset(sessionStorage.getItem(RK))}catch(x){}});
    // d: {o, t, l} from the daemon; an empty l clears. A bare list comes from a daemon older than
    // leases: it is tagged '?', which no newer daemon names, and gets the default lease.
    M.setRoutes=function(d){var a=Array.isArray(d);if(d!=null){var l=a?d:d.l,t=a?LEASE:+d.t||LEASE;
      rput(l&&l.length?{o:a?'?':String(d.o||'?'),t:t,x:DN()+t,l:l}:null)}var c=M.R;return a?(c?c.l.length:0):{n:c?c.l.length:0,o:c?c.o:''}};
    // An agent call names the copy its daemon stands behind for this tab (t, '' for none): any
    // other is dropped before the call runs, the named one gets a fresh lease (stored at most once
    // a minute). With mine (a daemon that is exiting), only copies whose tag starts with it go.
    M.rchk=function(t,mine){var c=M.R;if(c&&c.o!==t){if(!mine||c.o.indexOf(mine)===0)rput(c=null)}
      else if(c&&c.x-DN()<c.t-60000){c.x=DN()+c.t;rput(c)}return c?c.o:''};
    // safari emulate: prefers-color-scheme, prefers-reduced-motion and the print media type, faked
    // for the current document, renewed by the daemon after navigation. Media
    // queries are rewritten: a matched feature becomes (min-width:0px), an unmatched one
    // (max-width:0px), in matchMedia and in the @media rules of stylesheets the page may read
    // (cross-origin ones cannot be read and stay). Without emulation the browser keeps its own matchMedia.
    var MK='__smcp_media',MQT='(min-width:0px)',MQF='(max-width:0px)',morig=new WeakMap(),mhooked=0,mobs=null;M.E=null;
    function mrw(q){var f=M.E&&M.E.f;q=String(q);if(!f)return q;
      if(f.scheme)q=q.replace(/\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)/gi,function(_,v){return v.toLowerCase()===f.scheme?MQT:MQF});
      if(f.motion)q=q.replace(/\(\s*prefers-reduced-motion\s*:\s*(reduce|no-preference)\s*\)/gi,function(_,v){return(v.toLowerCase()==='reduce')===(f.motion==='reduce')?MQT:MQF});
      if(f.media)q=q.split(',').map(function(p){return p.replace(/(^|\s)(print|screen)(?=\s|$)/i,function(_,s,t){return s+(t.toLowerCase()===f.media?'all':'all and '+MQF)})}).join(',');
      return q}
    function mtext(o,ml){if(!ml)return;try{if(!morig.has(o))morig.set(o,ml.mediaText);var w=mrw(morig.get(o));if(ml.mediaText!==w)ml.mediaText=w}catch(e){}}
    function mrules(l,n){for(var i=0;i<l.length;i++){var r=l[i];if(r.media&&(r.type===4||r.type===3))mtext(r,r.media);if(r.type===3&&r.styleSheet)n.s+=msheet(r.styleSheet,n)?0:1;if(r.cssRules)mrules(r.cssRules,n)}}
    function msheet(sh,n){var l;try{l=sh.cssRules}catch(e){return false}if(sh.media&&sh.media.length)mtext(sh,sh.media);mrules(l,n);n.r++;return true}
    function mapply(){var n={r:0,s:0},a=[].slice.call(document.styleSheets).concat(document.adoptedStyleSheets||[]);a.forEach(function(sh){if(!msheet(sh,n))n.s++});return n}
    function mset(c){M.E=c&&c.x>DN()&&c.f?c:null;
      if(M.E&&!mhooked){mhooked=1;var mm=window.matchMedia;window.matchMedia=function(q){return mm.call(window,mrw(q))};
        // Stylesheets added later (<style>, <link> once loaded).
        mobs=new MutationObserver(function(rs){if(!M.E)return;rs.forEach(function(r){[].forEach.call(r.addedNodes,function(e){if(e.tagName==='LINK')e.addEventListener('load',mapply,{once:true});else if(e.tagName==='STYLE')mapply()})})});
        mobs.observe(document,{childList:true,subtree:true});addEventListener('DOMContentLoaded',function(){if(M.E)mapply()});addEventListener('load',function(){if(M.E)mapply()})}
      return mhooked?mapply():{r:0,s:0}}
    // A document must not resurrect settings from an origin visited before "emulate off".
    try{sessionStorage.removeItem(MK)}catch(e){}
    addEventListener('pagehide',function(){if(M.E)mset(null)});
    var mediaTimer;
    M.setMedia=function(d){
      clearTimeout(mediaTimer);
      var c=d&&d.f?{f:d.f,x:DN()+(+d.t||LEASE)}:null;
      if(c)mediaTimer=setTimeout(function(){mset(null)},+d.t||LEASE);
      var n=mset(c);return{r:n.r,s:n.s,on:!!M.E}};
    function hdrs(h,list){list.forEach(function(x){x[1]===''?h.delete(x[0]):h.set(x[0],x[1])});return h}
    // A CSS selector that finds e alone: test hooks and stable ids first, then a short path.
    function selOf(e){var root=e.getRootNode(),one=function(s){try{var m=root.querySelectorAll(s);return m.length===1&&m[0]===e}catch(x){return false}};
      var q=function(v){return'"'+String(v).replace(/\\/g,'\\\\').replace(/"/g,'\\"')+'"'};
      var auto=function(id){return!id||/\d{3,}|^\d|:|[0-9a-f]{8,}|^(ember|react|radix|headlessui|mui|rc_|uid|ext-gen)/i.test(id)};
      var tag=e.tagName.toLowerCase(),s=null;
      if(!auto(e.id)&&one('#'+CSS.escape(e.id)))return'#'+CSS.escape(e.id);
      ['data-testid','data-test','data-test-id','data-qa','data-cy','name','aria-label','placeholder','title','alt','href','for'].some(function(k){var v=e.getAttribute(k);
        if(v==null||v===''||v.length>80)return false;var c=tag+'['+k+'='+q(v)+']';if(one(c)){s=c;return true}return false});
      if(s)return s;
      var parts=[],n=e;
      for(var d=0;n&&n.nodeType===1&&d<10;d++,n=n.parentElement){var t=n.tagName.toLowerCase();
        if(n!==e&&!auto(n.id)&&root.querySelectorAll('#'+CSS.escape(n.id)).length===1){parts.unshift('#'+CSS.escape(n.id));if(one(parts.join(' > ')))break;parts.shift()}
        var same=n.parentElement?[].filter.call(n.parentElement.children,function(c){return c.tagName===n.tagName}):[];
        // A bare tag ("button") is unique only by luck; keep at least one parent for context.
        parts.unshift(same.length>1?t+':nth-of-type('+(same.indexOf(n)+1)+')':t);if((parts.length>1||/^(main|header|footer|nav|h1)$/.test(t))&&one(parts.join(' > ')))break}
      s=parts.join(' > ');return one(s)?s:null}
    M.loc=function(k){var e=document.querySelector('[data-smcp-el="'+k+'"]');if(!e)return null;e.removeAttribute('data-smcp-el');return selOf(e)};
    // safari record: what the user does in this tab, as safari commands. State lives in the
    // site's sessionStorage, so it carries over page loads within one site.
    M.rec=null;try{M.rec=JSON.parse(sessionStorage.getItem('__smcp_rec')||'null')}catch(e){}
    function rsave(){try{M.rec?sessionStorage.setItem('__smcp_rec',JSON.stringify(M.rec)):sessionStorage.removeItem('__smcp_rec')}catch(e){}}
    function rq(s){return"'"+String(s).replace(/'/g,"'\\''")+"'"}
    function radd(l,keep){var R=M.rec;if(!R||R.l.length>=500)return;R.l.push(l);if(!keep)R.la=Date.now();rsave()}
    function rsel(e){var s=selOf(e);return s?'--sel '+rq(s):null}
    function field(e){return e&&(e.tagName==='TEXTAREA'||(e.tagName==='INPUT'&&!/^(button|submit|reset|checkbox|radio|file|image|range|color|hidden)$/i.test(e.type)))}
    function rfill(e){var s=rsel(e);if(!s)return;var v=e.type==='password'?'"$PASSWORD"':rq(e.value);if(M.rec.v[s]===v)return;M.rec.v[s]=v;
      var L=M.rec.l,last=L[L.length-1];if(last&&last.indexOf('fill '+s+' ')===0)L.pop();radd('fill '+s+' '+v)}
    M.recStart=function(){M.rec={l:['go '+rq(location.href)],v:{}};rsave();return'recording in this tab: act in Safari, then `record --stop` prints the commands'};
    M.recStop=function(){var R=M.rec;M.rec=null;rsave();if(!R)throw new Error('not recording on this page (recording covers one site; it ends when the tab moves to another)');
      return'# replay: export SAFARI_TAB=<tab>; run each line\n'+R.l.map(function(l){return l.charAt(0)==='#'?l:'safari '+l}).join('\n')};
    if(window===top){
      if(M.rec){var R=M.rec,nav=R.bu&&R.la&&R.bu-R.la<4000;radd(nav?'# → '+location.href:'go '+rq(location.href),nav);R.bu=0;R.la=0;rsave()}
      addEventListener('beforeunload',function(){if(M.rec){M.rec.bu=Date.now();rsave()}},true);
      document.addEventListener('click',function(ev){if(!M.rec||!ev.isTrusted)return;
        var e=ev.target.closest&&ev.target.closest('a,button,input,select,textarea,label,summary,option,[role=button],[role=link],[role=tab],[role=menuitem],[role=option],[role=checkbox],[onclick],[tabindex]')||ev.target;
        if(field(e)||e.tagName==='SELECT'||e.tagName==='OPTION')return;
        // Enter in a form makes the browser click its submit button (a trusted click, detail 0): the recorded key covers it.
        if(ev.detail===0&&Date.now()-(M.rec.ke||0)<1000&&(e.type==='submit'||(e.tagName==='BUTTON'&&!e.getAttribute('type'))))return;var s=rsel(e);if(s)radd((ev.detail===2?'dblclick ':'click ')+s)},true);
      document.addEventListener('change',function(ev){if(!M.rec||!ev.isTrusted)return;var e=ev.target;
        if(e.tagName==='SELECT'){var s=rsel(e),o=e.options[e.selectedIndex];if(s&&o)radd('select '+s+' '+rq(o.text.trim()))}else if(field(e))rfill(e)},true);
      document.addEventListener('keydown',function(ev){if(!M.rec||!ev.isTrusted)return;var e=ev.target;
        if(ev.key==='Enter'&&(field(e)&&e.tagName!=='TEXTAREA'||e.tagName==='SELECT'||(e.tagName==='INPUT'&&/^(checkbox|radio)$/.test(e.type)))){M.rec.ke=Date.now();if(field(e))rfill(e);var s=rsel(e);if(s)radd('key Enter '+s)}else if(ev.key==='Escape')radd('key Escape')},true)}
    function clip(s,k){s=String(s==null?'':s).replace(/\s+/g,' ').trim();return s.length>k?s.slice(0,k-1)+'…':s}
    // The hooks below run on every page the user visits, touched by safari or not, so all they
    // store is bounded: cut() caps a string without scanning the rest of it.
    function cut(s,k){s=String(s);return s.length>k?s.slice(0,k)+'…':s}
    // Console arguments: a cheap JSON-like preview instead of a full JSON.stringify (depth 3,
    // 10 keys or items per level, ~400 chars). Reads only own enumerable properties it shows,
    // calls no toJSON/toString, and never throws.
    function pv(v,d,o){var t=typeof v;if(o.n<=0)return'…';
      if(v===null||t==='number'||t==='boolean'||t==='undefined')return String(v);
      if(t==='string')return JSON.stringify(cut(v,d?100:300));
      if(t==='bigint')return String(v)+'n';
      if(t==='symbol')return Symbol.prototype.toString.call(v);
      if(t==='function')return'ƒ '+cut(v.name||'anonymous',60);
      if(v instanceof Error)return cut(v.name+': '+v.message,300);
      if(v instanceof Date){var ms=Date.prototype.getTime.call(v);return ms===ms?new Date(ms).toISOString():'Invalid Date'}
      if(typeof Element!=='undefined'&&v instanceof Element)return'<'+v.tagName.toLowerCase()+(v.id?'#'+cut(v.id,40):'')+'>';
      if(v instanceof Map)return'Map('+v.size+')';if(v instanceof Set)return'Set('+v.size+')';
      if(ArrayBuffer.isView(v))return(v.constructor&&v.constructor.name||'View')+'('+(v.length!=null?v.length:v.byteLength)+')';
      if(v instanceof ArrayBuffer)return'ArrayBuffer('+v.byteLength+')';
      var a=Array.isArray(v);if(d>2)return a?'[…]':'{…}';
      var p=[],n=0,s,i;
      if(a){for(i=0;i<v.length&&i<10&&o.n>0;i++){s=pv(v[i],d+1,o);o.n-=s.length+1;p.push(s)}if(v.length>i)p.push('…+'+(v.length-i))}
      else for(var k in v){if(!Object.prototype.hasOwnProperty.call(v,k))continue;if(++n>10||o.n<=0){p.push('…');break}
        s=JSON.stringify(cut(k,40))+':';try{var ds=Object.getOwnPropertyDescriptor(v,k);s+=ds&&(ds.get||ds.set)?'(getter)':pv(ds?ds.value:undefined,d+1,o)}catch(e){s+='?'}o.n-=s.length+1;p.push(s)}
      return a?'['+p.join(',')+']':'{'+p.join(',')+'}'}
    function fmt(v){try{return typeof v==='string'?cut(v,300):pv(v,0,{n:400})}catch(e){return'?'}}
    function push(arr,x){arr.push(x);arr.t=(arr.t||0)+1;if(arr.length>300)arr.shift()}
    // Bodies of text/JSON responses, kept for the last 50 requests.
    var BOD=new Map(),TXT=/json|text|xml|javascript|html|csv/i,STREAM=/event-stream|ndjson|jsonl|json-seq|x-mixed-replace|grpc/i;
    function keep(id,ct,b){if(!TXT.test(ct||''))return;BOD.set(id,{c:ct,b:String(b).slice(0,4000)});if(BOD.size>50)BOD.delete(BOD.keys().next().value)}
    // Headers both ways and the start of the request body, for logs --id; the last 50 requests.
    // Credentials never get stored: such header values are kept as (hidden).
    var HD=new Map(),SECRET=/^(authorization|proxy-authorization|cookie|set-cookie|x-api-key|x-auth.*|x-csrf.*|x-xsrf.*)$|token|secret|passw|session/i;
    function hl(k,v){return cut(k,60)+': '+(SECRET.test(k)?'(hidden)':cut(v,200))}
    function hlist(h){var o=[];try{if(!h)return o;if(typeof h.forEach==='function'&&!Array.isArray(h))h.forEach(function(v,k){if(o.length<20)o.push(hl(k,v))});
      else if(Array.isArray(h))h.slice(0,20).forEach(function(x){o.push(hl(String(x[0]),String(x[1])))});else Object.keys(h).slice(0,20).forEach(function(k){o.push(hl(k,String(h[k])))})}catch(e){}return o}
    function bhead(b){try{if(b==null)return'';if(typeof b==='string')return cut(b,1000);if(b instanceof URLSearchParams)return cut(b.toString(),1000);
      if(typeof FormData!=='undefined'&&b instanceof FormData){var k=[];b.forEach(function(v,n){if(k.length<20)k.push(n)});return'(form data: '+k.join(', ')+')'}
      if(typeof Blob!=='undefined'&&b instanceof Blob)return'(blob, '+b.size+' bytes)';if(b instanceof ArrayBuffer||ArrayBuffer.isView(b))return'(binary, '+b.byteLength+' bytes)';
      if(typeof ReadableStream!=='undefined'&&b instanceof ReadableStream)return'(stream)';return'('+(b.constructor&&b.constructor.name||typeof b)+')'}catch(e){return'?'}}
    function hput(id,k,v){try{var e=HD.get(id);if(!e){e={};HD.set(id,e);if(HD.size>50)HD.delete(HD.keys().next().value)}e[k]=v}catch(x){}}
    // Reads at most ~4000 chars from a clone of r. Streams (SSE, ndjson) are never cloned: a
    // clone tees the body, and an unread or endless branch would hold it all in memory.
    // Cancelling the clone's branch of the tee leaves the page's own branch running.
    function keepHead(id,ct,r){if(STREAM.test(ct)){keep(id,ct,'(streamed response; body not kept)');return}
      var b=r.clone().body;if(!b||typeof b.getReader!=='function'||typeof TextDecoder==='undefined')return;
      var rd=b.getReader(),dec=new TextDecoder(),s='';
      function stop(){try{rd.cancel().catch(function(){})}catch(e){}}
      function step(x){if(x.done){keep(id,ct,s+dec.decode());return}
        s+=dec.decode(x.value,{stream:true});if(s.length>=4000){keep(id,ct,s);stop();return}return rd.read().then(step)}
      rd.read().then(step).catch(stop)}
    // The console hook goes in only on pages safari has touched (armed, see below): a wrapper makes
    // the Web Inspector attribute every console line to main.js, so ordinary browsing never gets it.
    var booted=0;
    function hookCon(){if(M.con)return false;M.con=[];M.late=booted?Math.max(1,Math.round(performance.now())):0;
      ['log','info','warn','error','debug'].forEach(function(l){var o=console[l];console[l]=function(){
        try{var n=arguments.length,t=[].slice.call(arguments,0,20).map(fmt).join(' ');push(M.con,l+' '+cut(n>20?t+' …':t,2000))}catch(e){}return o.apply(console,arguments)}});
      addEventListener('error',function(e){push(M.con,'exception '+cut(e.message||(e.target&&(e.target.src||e.target.href))||'',1000)+(e.filename?' @'+cut(e.filename.slice(e.filename.lastIndexOf('/')+1),200)+':'+e.lineno:''))},true);
      addEventListener('unhandledrejection',function(e){push(M.con,'rejection '+fmt(e.reason))});
      return true}
    // Logging here must never change what the page sees: a getter or an odd abort reason that
    // throws is caught, and the page gets the original result or rejection.
    function hook(){M.net=[];M.nn=0;M.cur={};
      var f=window.fetch;
      if(f)window.fetch=function(i,o){var u,m,t=performance.now(),id='n'+(++M.nn),args=arguments,self=this;
        try{u=typeof i==='string'?i:String((i&&i.url)||i);m=String((o&&o.method)||(i&&i.method)||'GET')}catch(e){u=null;m='GET'}
        var rt=u==null?null:route(u),tag='';u=cut(u,2000);if(rt){tag=' (mocked)';var k=rt.r.k;
          if(k==='block'){push(M.net,id+' '+m+' ERR '+u+' 0ms (blocked)');return Promise.reject(new TypeError('Load failed'))}
          var to=dest(rt);if(to)args=[i instanceof Request?new Request(to,i):to,o];
          if(rt.r.hq){var h=hdrs(new Headers((o&&o.headers)||(i instanceof Request?i.headers:undefined)),rt.r.hq);args=[args[0],Object.assign({},o,{headers:h})]}}
        var hs=rt&&rt.r.k==='headers'&&rt.r.hs,ms=u==null?0:lag(u),go=function(){return f.apply(self,args)};if(ms&&!rt)tag=' (slowed)';
        try{var q0=args[1]||{},rq=i instanceof Request?i:null;hput(id,'q',hlist(q0.headers||(rq&&rq.headers)));hput(id,'qb',q0.body!=null?bhead(q0.body):rq&&rq.body?'(request body not read)':'')}catch(e){}
        return(ms>0?new Promise(function(r){setTimeout(r,ms)}).then(go):go()).then(function(r){try{hput(id,'s',hlist(r.headers))}catch(e){}if(hs)r=new Response(r.body,{status:r.status,statusText:r.statusText,headers:hdrs(new Headers(r.headers),hs)});
          push(M.net,id+' '+m+' '+r.status+' '+u+' '+Math.round(performance.now()-t)+'ms'+tag);
          try{var ct=r.headers.get('content-type');if(TXT.test(ct||''))keepHead(id,ct,r)}catch(e){}return r},
          function(e){try{push(M.net,id+' '+m+' ERR '+u+' '+cut(e,200))}catch(x){push(M.net,id+' '+m+' ERR '+u)}throw e})};
      var pendingXHR=new WeakMap(),xa=XMLHttpRequest.prototype.abort;
      function cancelSend(x){var p=pendingXHR.get(x);if(!p)return false;
        clearTimeout(p.timer);pendingXHR.delete(x);x.removeEventListener('loadend',p.end);return true}
      XMLHttpRequest.prototype.abort=function(){
        var delayed=cancelSend(this),r=xa.apply(this,arguments);
        if(delayed){this.dispatchEvent(new ProgressEvent('abort'));this.dispatchEvent(new ProgressEvent('loadend'))}
        return r};
      var xo=XMLHttpRequest.prototype.open,xs=XMLHttpRequest.prototype.send,xh=XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader=function(k,v){try{(this.__h||(this.__h=[])).length<20&&this.__h.push([String(k),String(v)])}catch(e){}return xh.apply(this,arguments)};
      XMLHttpRequest.prototype.open=function(m,u){cancelSend(this);this.__h=[];this.__q=[m,cut(u,2000)];var rt=route(u),a=[].slice.call(arguments);this.__rt=rt;this.__lag=a[2]===false?0:lag(u);
        if(rt){var to=dest(rt);if(to)a[1]=to}return xo.apply(this,a)};
      XMLHttpRequest.prototype.send=function(){
        if(pendingXHR.has(this))throw new DOMException('Request already sent','InvalidStateError');
        if(this.readyState!==1)return xs.apply(this,arguments);
        var x=this,t=performance.now(),id='n'+(++M.nn),rt=x.__rt;
        if(rt&&rt.r.k==='block'){push(M.net,id+' '+x.__q[0]+' ERR '+x.__q[1]+' 0ms (blocked)');setTimeout(function(){['error','loadend'].forEach(function(e){x.dispatchEvent(new ProgressEvent(e))})},0);return}
        if(rt&&rt.r.hq)rt.r.hq.forEach(function(h){if(h[1]!=='')try{x.setRequestHeader(h[0],h[1])}catch(e){}});
        var q=x.__q;try{hput(id,'q',hlist(x.__h||[]));hput(id,'qb',bhead(arguments[0]))}catch(e){}
        var end=function(){if(!q)return;try{hput(id,'s',(x.getAllResponseHeaders()||'').trim().split(/\r?\n/).filter(Boolean).slice(0,20).map(function(l){var i=l.indexOf(':');return hl(l.slice(0,i).trim(),l.slice(i+1).trim())}))}catch(e){}
          try{push(M.net,id+' '+q[0]+' '+(x.status||'ERR')+' '+q[1]+' '+Math.round(performance.now()-t)+'ms'+(rt?' (mocked)':x.__lag?' (slowed)':''));var ct=x.getResponseHeader('content-type');if((x.responseType===''||x.responseType==='text')&&TXT.test(ct||''))keep(id,ct,x.responseText)}catch(e){}};
        x.addEventListener('loadend',end,{once:true});
        var A=arguments;if(x.__lag>0){
          var p={end:end};pendingXHR.set(x,p);
          p.timer=setTimeout(function(){
            if(pendingXHR.get(x)!==p)return;
            pendingXHR.delete(x);
            try{xs.apply(x,A)}catch(e){x.dispatchEvent(new ProgressEvent('error'));x.dispatchEvent(new ProgressEvent('loadend'))}
          },x.__lag);return}
        return xs.apply(this,A)};
      return true}
    var STATIC=/^(img|css|link|script|font|video|audio|image|icon|stylesheet|media)$/;
    function logs(a){hookCon();var net=a.kind==='network'||!!a.id,fresh=!net&&M.late,kind=net?'net':'con',arr=net?M.net:M.con,note='';if(fresh)M.late=0;
      if(net&&a.id){var b=BOD.get(a.id),l=M.net.find(function(x){return x.indexOf(a.id+' ')===0});
        if(!l)throw new Error('no request '+a.id+' in the log');
        var h=HD.get(a.id)||{},out=clip(l,300);
        (h.q||[]).forEach(function(x){out+='\n> '+x});if(h.qb)out+='\n> body: '+h.qb;
        (h.s||[]).forEach(function(x){out+='\n< '+x});
        return out+(b?'\n'+b.c+'\n'+b.b.slice(0,(a.limit||40)*100):'\n(no body kept: only text/JSON bodies of the last 50 requests)')}
      var from=a.new&&M.cur[kind]!=null?arr.length-Math.min(arr.length,arr.t-M.cur[kind]):0;M.cur[kind]=arr.t||0;arr=arr.slice(from);
      // With the extension, wr is every request of the tab since it started loading (from webRequest).
      if(net&&a.wr){var all=a.wr,from0=a.new?Math.min(M.wrc||0,all.length):0,hid=0;M.wrc=all.length;
        var w=all.slice(from0).filter(function(l){var t=l.split(' ')[0];if(/^(xmlhttprequest|fetch|ping|beacon)$/.test(t))return false;if(!a.pattern&&STATIC.test(t)){hid++;return false}return true});
        arr=w.concat(arr);if(hid)note='('+hid+' images/scripts/styles hidden; pass -p to include them)\n'}
      else if(net&&!M.nseen){M.nseen=1;var hid=0,res=performance.getEntriesByType('resource').filter(function(e){if(!a.pattern&&STATIC.test(e.initiatorType)){hid++;return false}return true});
        arr=res.map(function(e){return(e.initiatorType||'res')+' '+(e.responseStatus||'-')+' '+e.name+' '+Math.round(e.duration)+'ms'}).concat(arr);
        note='(lines without an id were loaded before safari first touched this page; no bodies'+(hid?'; '+hid+' images/scripts/styles hidden, pass -p to include them':'')+')\n'}
      else if(fresh)note='(console capture started '+fresh+' ms into the page load; earlier output is not available)\n';
      if(!net&&a.level){var lv=a.level==='error'?/^(error|exception|rejection) /:/^(error|exception|rejection|warn) /;arr=arr.filter(function(l){return lv.test(l)})}
      if(a.pattern){var re;try{re=new RegExp(a.pattern,'i')}catch(e){}var p=a.pattern.toLowerCase();arr=arr.filter(function(l){return re?re.test(l):l.toLowerCase().indexOf(p)>=0})}
      var out=arr.slice(-(a.limit||30)).map(function(l){return clip(l,180)}).join('\n');
      if(a.clear){M.con.length=0;M.net.length=0;BOD.clear();HD.clear()}
      return note+(out||(a.new?'(nothing new)':'(no entries)'))}

    // Page dialogs would block every call until someone clicks them. Answer them here instead:
    // alert is acknowledged; confirm and prompt are dismissed unless act dialog chose otherwise.
    // Only pages the server works in are armed: everywhere else (the user's own browsing)
    // dialogs stay Safari's own. Arming reaches child frames by postMessage, and their
    // answered dialogs are reported back to the top frame.
    // The flag survives same-site navigations in the tab, so a dialog during the next load is answered too.
    M.dlg=[];M.dp=null;M.armed=false;try{M.armed=sessionStorage.getItem('__smcp_armed')==='1'}catch(e){}
    function arm(dp){M.armed=true;hookCon();try{sessionStorage.setItem('__smcp_armed','1')}catch(e){}if(dp!==undefined)M.dp=dp;
      // A prompt's text goes only to same-origin frames; a cross-origin one hears just accept or dismiss.
      for(var i=0;i<frames.length;i++){var f=frames[i],same=false;try{if(f.__smcpM){f.__smcpM.policy(dp);same=true}}catch(e){}
        if(!same)try{f.postMessage({__smcp:'arm',dp:dp==null||dp==='dismiss'||dp==='accept'?dp:'accept'},'*')}catch(e){}}}
    addEventListener('message',function(e){var d=e.data;if(!d||typeof d!=='object')return;
      if(d.__smcp==='arm'&&e.source===parent&&window!==top)arm(d.dp);
      else if(d.__smcp==='dlg'&&window===top&&typeof d.r==='string'){if(M.dlg.length<50)M.dlg.push(cut(d.r,500));if(M.dp!=null)arm(null)}});
    ['alert','confirm','prompt'].forEach(function(t){var orig=window[t];window[t]=function(m,d){if(!M.armed)return orig.apply(window,arguments);
      var p=M.dp,acc=t==='alert'||(p!=null&&p!=='dismiss'),v;M.dp=null;
      // The answer was for one dialog: frames that were told it must not keep it for a later one.
      if(p!=null&&window===top)arm(null);
      if(t==='confirm')v=acc;else if(t==='prompt')v=acc?(p&&p!=='accept'?p:d==null?'':String(d)):null;
      var r=t+' '+JSON.stringify(clip(m,120))+' \u2192 '+(t==='prompt'&&acc?JSON.stringify(cut(v,200)):acc?'accepted':'dismissed');
      if(window===top){if(M.dlg.length<50)M.dlg.push(r)}else try{top.postMessage({__smcp:'dlg',r:'(frame) '+r},'*')}catch(e){}
      return v}});
    M.arm=function(){if(!M.armed)arm()};
    // Popups the page opens while armed: their address, and whether Safari blocked them (a
    // dispatched click is no user gesture). act reports blocked ones; the daemon adopts the rest.
    M.opens=[];var wo=window.open;
    if(wo)window.open=function(u){var w=wo.apply(window,arguments);
      if(M.armed&&M.opens.length<20)try{M.opens.push({u:u?new URL(String(u),location.href).href:'about:blank',b:w?0:1})}catch(e){}return w};
    M.popTake=function(){return M.opens.splice(0)};
    function ser(v){if(v===undefined)return'undefined';if(v instanceof Element)return el(v);if(typeof v==='function')return String(v).slice(0,200);
      try{var j=JSON.stringify(v,function(k,x){return x instanceof Element?el(x):typeof x==='bigint'?String(x):x});return j===undefined?String(v):j}catch(e){return String(v)}}
    function el(e){return'<'+e.tagName.toLowerCase()+(e.id?'#'+e.id:'')+'> '+JSON.stringify(clip(e.innerText||e.textContent||e.value||'',50))}
    M.logs=logs;
    M.dlgTake=function(){return M.dlg.splice(0)};
    // Requests answered with 4xx/5xx since the counter was n, for act results.
    M.ncount=function(){return M.net?M.net.t||0:0};
    // fetch/XHR requests started after request n0 and not answered yet (older long polls do not count).
    M.nn0=function(){return M.nn||0};
    M.pend=function(n0){if(!M.net)return 0;var done=0;for(var i=M.net.length-1;i>=0;i--){var k=+M.net[i].slice(1,M.net[i].indexOf(' '));if(k>n0)done++}
      return Math.max(0,(M.nn||0)-n0-done)};
    M.fails=function(n){if(!M.net)return'';var k=Math.min(M.net.length,(M.net.t||0)-n);if(k<=0)return'';
      // Only HTTP errors: ERR (no response) is mostly an aborted beacon or a blocked tracker.
      return M.net.slice(-k).map(function(l){var p=l.split(' '),u;try{u=new URL(p[3],location.href)}catch(e){return null}
          var own=u.origin===location.origin;if(!(+p[2]>=400))return null;
          return p[0]+' '+p[1]+' '+p[2]+' '+clip(own?u.pathname+u.search:u.host+u.pathname,70)}).filter(Boolean).slice(-3).join(', ')};
    M.policy=function(p){arm(p)};
    // Page CSP may forbid compiling code here; the caller then runs it in its own world.
    M.run=function(id,code){var f;try{f=new Function('return(async function(){'+code+'\n})()')}catch(e){return e instanceof SyntaxError?'syntax: '+e.message:'csp'}
      var s=M.slots[id]={d:0};try{f().then(function(v){s.d=1;s.v=ser(v)},function(e){s.d=1;s.e=String(e)})}catch(e){s.d=1;s.e=String(e)}return'ok'};
    M.take=function(id){var s=M.slots[id];if(!s)return'{"x":1}';if(!s.d)return'{"p":1}';delete M.slots[id];return JSON.stringify(s.e?{e:s.e}:{v:s.v})};
    document.addEventListener('__smcp_q',function(e){var r;try{var q=JSON.parse(e.detail);M.arm();r={v:M[q.op].apply(null,q.a||[])}}catch(x){r={e:String(x&&x.message||x)}}
      document.dispatchEvent(new CustomEvent('__smcp_r',{detail:JSON.stringify(r)}))});
    // Closed shadow roots are made open for safari's own (isolated) world, which reads them like
    // open ones, while this page's world still sees them closed: no host.shadowRoot, mode 'closed'.
    // Stateless: nothing is kept. Roots declared in HTML (shadowrootmode) are built by the parser.
    var AS=Element.prototype.attachShadow;
    if(AS){var nat=Function.prototype.toString.call(AS),sh=function attachShadow(init){
      if(!init||init.mode!=='closed')return AS.apply(this,arguments);
      var r=AS.call(this,Object.assign({},init,{mode:'open'}));
      try{Object.defineProperty(this,'shadowRoot',{configurable:true,get:function(){return null}});Object.defineProperty(r,'mode',{configurable:true,get:function(){return'closed'}})}catch(e){}
      return r};
      try{Object.defineProperty(sh,'toString',{value:function(){return nat}});Object.defineProperty(Element.prototype,'attachShadow',{value:sh,writable:true,configurable:true,enumerable:true})}catch(e){}}
    hook();if(M.armed)hookCon();booted=1;
    })()
    """#

    /// Injected once per page. Everything the tools need from the DOM lives here so a
    /// normal call is a single extension message carrying a few bytes.
    static let source = #"""
    (function(){
    if(window.__smcp)return;
    var S=window.__smcp={h:'',slots:{},con:null,net:null,last:{}};
    var R=new Map(),W=new WeakMap(),n=0;
    function ref(el){var id=W.get(el);if(!id){id='e'+(++n);W.set(el,id);R.set(id,new WeakRef(el))}return id}
    function get(id){var w=R.get(id),el=w&&w.deref();if(!w&&!(+String(id).slice(1)<=n))throw new Error('ref '+id+' is not from this page (refs die when the page changes); read again');if(!el||!el.isConnected)throw new Error('ref '+id+' is stale (page changed or element removed); call read again');return el}
    function clip(s,k){s=String(s==null?'':s).replace(/\s+/g,' ').trim();return s.length>k?s.slice(0,k-1)+'\u2026':s}
    var IR=/^(button|link|checkbox|radio|tab|menuitem|menuitemcheckbox|menuitemradio|option|switch|combobox|textbox|searchbox|slider|spinbutton|treeitem)$/;
    var SKIP={SCRIPT:1,STYLE:1,NOSCRIPT:1,TEMPLATE:1,HEAD:1,LINK:1,META:1,svg:1,SVG:1};
    var PROSE={P:1,BLOCKQUOTE:1,PRE:1,FIGCAPTION:1,DD:1,LI:2,TD:2,TH:2,DT:2};
    var TR={BUTTON:'button',SELECT:'combobox',TEXTAREA:'textbox',SUMMARY:'button',A:'link'};
    function ceRoot(el){return el.isContentEditable&&!(el.parentElement&&el.parentElement.isContentEditable)}
    function role(el){var r=el.getAttribute('role');if(r)return r;var t=el.tagName;if(ceRoot(el))return'textbox';
      if(t==='INPUT'){var y=(el.type||'text').toLowerCase();return y==='checkbox'||y==='radio'||y==='file'?y:/^(submit|button|reset|image)$/.test(y)?'button':y==='range'?'slider':y==='search'?'searchbox':'textbox'}
      return TR[t]||t.toLowerCase()}
    function native(el){var t=el.tagName;return t==='BUTTON'||t==='SELECT'||t==='TEXTAREA'||t==='SUMMARY'||(t==='A'&&el.hasAttribute('href'))||(t==='INPUT'&&el.type!=='hidden')}
    function secret(el){return (el.type||'').toLowerCase()==='password'||/cc-|one-time|password/.test(el.getAttribute('autocomplete')||'')}
    function sib(el,fwd){var s='',d=fwd?'nextSibling':'previousSibling';
      for(var n=el[d];n;n=n[d]){if(n.nodeType===1&&(/^(INPUT|BR|SELECT|TEXTAREA|BUTTON)$/.test(n.tagName)||n.querySelector('input,select,textarea,button')))break;
        if(n.nodeType===1||n.nodeType===3)s=fwd?s+n.textContent:n.textContent+s;if(s.trim().length>80)break}
      return s.replace(/\s+/g,' ').trim()}
    function name(el,k){var a=el.getAttribute('aria-label');if(a)return clip(a,k);
      var lb=el.getAttribute('aria-labelledby');if(lb){var s=lb.split(/\s+/).map(function(i){var e=document.getElementById(i);return e?e.textContent:''}).join(' ');if(s.trim())return clip(s,k)}
      var t=el.tagName;
      if(ceRoot(el))return clip(el.getAttribute('aria-placeholder')||el.getAttribute('data-placeholder')||el.title||'',k);
      if(t==='INPUT'&&/^(submit|button|reset)$/.test(el.type))return clip(el.value,k);
      if(t==='INPUT'||t==='SELECT'||t==='TEXTAREA'){if(el.labels&&el.labels[0])return clip(el.labels[0].textContent,k);
        if(el.placeholder||el.title)return clip(el.placeholder||el.title,k);
        // Unlabelled: the text right after the box (or before it), else the parent's if it holds only this box.
        if(/^(checkbox|radio)$/.test(el.type)){var sx=sib(el,1)||sib(el,0);if(sx)return clip(sx,k);
          var pe=el.parentElement,px=pe&&(pe.innerText||'').trim();if(px&&px.length<=80&&pe.querySelectorAll('input').length===1)return clip(px,k)}
        return clip(el.name||el.id||'',k)}
      if(t==='IMG')return clip(el.alt||el.title||'',k);
      var x=el.innerText||el.textContent||el.title;
      if(!x||!x.trim()){var im=el.querySelector('img[alt]');x=(im&&im.alt)||iconName(el)||(el.getAttribute('href')||'').split(/[?#]/)[0].split('/').filter(Boolean).pop()||el.id||String(el.getAttribute('class')||'').split(/\s+/)[0]||''}
      if(/(^|[\s_-])(danger|delete|remove|destroy|trash)([\s_-]|$)/i.test(String(el.getAttribute('class')||''))&&!/delete|remove|trash|danger/i.test(x))x+=' (danger)';
      return clip(x,k)}
    // A control with no text: what its icon or test hooks say (a trash icon, data-test="delete").
    var ICONSTOP=/^(solid|regular|light|thin|brands|duotone|sharp|fw|lg|xl|xs|sm|[0-9]+x|spin|pulse|inverse|border|pull|stack|outlined|round|filled|two|tone|icon|icons|fill|line)$/;
    function iconName(el){
      var d=el.querySelector('[aria-label],[title]');if(d){var v=d.getAttribute('aria-label')||d.getAttribute('title');if(v&&v.trim())return v}
      var st=el.querySelector('svg title');if(st&&st.textContent.trim())return st.textContent;
      var dt=el.getAttribute('data-test')||el.getAttribute('data-testid')||el.getAttribute('data-qa')||el.getAttribute('data-cy');if(dt)return dt.replace(/[-_]+/g,' ');
      var cs=[el].concat([].slice.call(el.querySelectorAll('i,svg,span,use,em')));
      for(var i=0;i<cs.length&&i<12;i++){var c=cs[i],di=c.getAttribute('data-icon');if(di)return di.replace(/[-_]+/g,' ');
        var txt=String(c.getAttribute('class')||'')+' '+(c.getAttribute('href')||c.getAttribute('xlink:href')||''),re=/(?:^|[\s#])(?:fa[srlbdt]?|fas|far|bi|icon|icons|glyphicon|ti|ri|lucide|mdi|ion|feather|octicon|la|las)[-_]([a-z][a-z0-9-]*)/gi,m;
        while((m=re.exec(txt))){var w=m[1].toLowerCase();if(!ICONSTOP.test(w))return w.replace(/-/g,' ')}}
      return ''}
    function state(el){var t=el.tagName,s='';
      if(t==='INPUT'||t==='TEXTAREA'||t==='SELECT'){var y=(el.type||'').toLowerCase();
        if(y==='checkbox'||y==='radio'){if(el.checked)s+=' checked'}
        else if(!/^(submit|button|reset|image)$/.test(y)){var v;if(secret(el))v=el.value?'\u2022\u2022\u2022':'';else if(t==='SELECT'){var o=el.selectedOptions[0];v=o?o.text:''}else v=el.value;if(v)s+=' ='+JSON.stringify(VM>60?String(v).slice(0,VM):clip(v,VM))}}
      if(ceRoot(el)){var cv=clip(el.innerText,VM);s+=' ='+JSON.stringify(cv)}
      if(el.disabled||el.getAttribute('aria-disabled')==='true')s+=' disabled';
      var x=el.getAttribute('aria-expanded');if(x)s+=x==='true'?' expanded':' collapsed';
      if(el.getAttribute('aria-selected')==='true'||el.getAttribute('aria-checked')==='true'||el.getAttribute('aria-current'))s+=' selected';
      return s}
    function desc(el){return ref(el)+' '+role(el)+' '+JSON.stringify(name(el,50))}

    function scan(o){
      var out=[],c=0,all=o.mode==='all',vw=innerWidth,vh=innerHeight;
      function rec(el,inI,noText){
        if(++c>6000)return;
        var t=el.tagName;if(SKIP[t]||el.getAttribute('aria-hidden')==='true')return;
        var shown=true;
        if(el.checkVisibility&&!el.checkVisibility({visibilityProperty:true,checkVisibilityCSS:true})){if(getComputedStyle(el).display!=='contents')return;shown=false}
        var r=shown?el.getBoundingClientRect():null;
        var vis=shown&&(r.width>0||r.height>0),inv=vis&&r.bottom>0&&r.right>0&&r.top<vh&&r.left<vw,ok=vis&&(o.full||inv);
        var ro=el.getAttribute('role'),leaf=native(el)||(ro&&IR.test(ro)),ti=el.getAttribute('tabindex');
        // A role-only control that holds real ones (a menuitem <li> with its dropdown links): list those too.
        var hold=leaf&&!native(el)&&!!el.querySelector('a,button,input,select,textarea,[role=menuitem],[role=option],[role=link],[role=button]');if(hold)leaf=false;
        var I=hold||leaf||el.hasAttribute('onclick')||(ti!==null&&ti!=='-1')||(el.isContentEditable&&!(el.parentElement&&el.parentElement.isContentEditable));
        // A clickable-looking element; inside a listed control only an <a> without href (dropdown items).
        if(!I&&inI&&t==='A'&&ok)I=true;
        if(!I&&(!inI||t==='A')&&ok&&el.children.length<6&&t!=='BODY'&&t!=='HTML'&&getComputedStyle(el).cursor==='pointer')I=true;
        if(I&&vis&&!ok)o.off=(o.off||0)+1;
        if(I&&ok){var nm=name(el,leaf?80:50);out.push({el:el,inv:inv,k:role(el)+' '+nm,nm:nm,s:ref(el)+' '+role(el)+' '+JSON.stringify(nm)+state(el)});if(leaf)return;inI=true}
        else if(I&&leaf)return;
        else if(all&&ok&&/^H[1-6]$/.test(t)){out.push({el:el,inv:inv,s:ref(el)+' '+t.toLowerCase()+' '+JSON.stringify(name(el,120))});return}
        else if(all&&ok&&t==='IMG'){if(el.alt)out.push({s:'img '+JSON.stringify(clip(el.alt,80))});return}
        else if(all&&ok&&!inI&&!el.querySelector('slot')&&(PROSE[t]===1||(PROSE[t]===2&&!el.querySelector('a[href],button,input,select,textarea')))){var p=clip(el.innerText,400);if(p.length>1)out.push({s:p,tel:el});if(!o.links)return;noText=true}
        // A slot shows the host's children assigned to it (innerText of the shadow side is empty).
        var sl=t==='SLOT'&&el.assignedNodes({flatten:true}),kids=sl&&sl.length?sl:el.shadowRoot?el.shadowRoot.childNodes:el.childNodes;
        for(var i=0;i<kids.length;i++){var k=kids[i];
          if(k.nodeType===1)rec(k,inI,noText);
          else if(all&&ok&&!I&&!noText&&k.nodeType===3){var x=k.nodeValue.trim();if(x.length>1||/[0-9A-Za-z]/.test(x))out.push({s:clip(x,160),tel:el})}}
      }
      rec(o.root||document.body,false);ctx(out);return out}
    // Controls with the same role and name (three "Add to cart"): name the part of the page each is in,
    // from the first text line of its largest ancestor that holds no other one of them.
    function ctx(out){var g=new Map();out.forEach(function(x){if(x.k){var l=g.get(x.k);if(l)l.push(x);else g.set(x.k,[x])}});
      g.forEach(function(l){if(l.length<2||l.length>30)return;var els=l.map(function(x){return x.el});
        l.forEach(function(x){var card=null;for(var p=x.el.parentElement,i=0;p&&p!==document.body&&i<10;p=p.parentElement,i++){if(els.some(function(e){return e!==x.el&&p.contains(e)}))break;card=p}
          if(!card)return;var ln=(card.innerText||'').split('\n').map(function(t){return t.trim()}).filter(function(t){return t.length>1&&t!==x.nm})[0];
          if(ln)x.s+=' (in '+JSON.stringify(clip(ln,40))+')'})})}

    // Lines are matched by ref when they have one, else by their text.
    function dk(l){var m=/^(e\d+) /.exec(l);return m?m[1]:l}
    function diff(o,b){var om=new Map(),out=[],same=0;
      o.split('\n').forEach(function(l){var k=dk(l),v=om.get(k);if(v)v.push(l);else om.set(k,[l])});
      b.split('\n').forEach(function(l){var k=dk(l),v=om.get(k),p=v&&v.shift();if(v&&!v.length)om.delete(k);
        if(p===undefined)out.push('+ '+l);else if(p===l)same++;else out.push('~ '+l)});
      var gone=[];om.forEach(function(v,k){v.forEach(function(l){if(k===l)out.push('- '+clip(l,80));else gone.push(k)})});
      if(gone.length)out.push('- '+gone.join(' '));
      return(out.length?out.join('\n')+'\n':'no changes ')+'('+same+' unchanged)'}

    // Markdown of the readable content. Links become text[n] with the URLs listed once at the end.
    var BLK={P:1,DIV:1,SECTION:1,ARTICLE:1,MAIN:1,HEADER:1,FOOTER:1,NAV:1,ASIDE:1,FORM:1,FIELDSET:1,FIGURE:1,FIGCAPTION:1,BLOCKQUOTE:1,DL:1,DT:1,DD:1,ADDRESS:1,DETAILS:1,SUMMARY:1,HR:1,TR:1,CAPTION:1};
    var NOISE={NAV:1,HEADER:1,FOOTER:1,ASIDE:1,navigation:1,banner:1,contentinfo:1,complementary:1,search:1};
    function short(h){var u;try{u=new URL(h,location.href)}catch(e){return''}
      if(!/^(https?|file):$/.test(u.protocol))return'';return u.origin===location.origin?(u.pathname+u.search+u.hash):u.href}
    function md(root,fit,all){
      var lines=[],U=new Map(),buf='',pf='',ind='',c=0,il=0;
      function flush(){var t=buf.replace(/[ \t\n\r ]+/g,' ').trim();buf='';if(t){lines.push(pf+t);pf=ind}}
      var here=location.pathname+location.search;
      function url(h){var s=short(h);if(!s||s.indexOf(here+'#')===0||s[0]==='#')return 0;if(!U.has(s))U.set(s,U.size+1);return U.get(s)}
      function kids(el){var s=el.tagName==='SLOT'&&el.assignedNodes({flatten:true});return s&&s.length?s:el.shadowRoot?el.shadowRoot.childNodes:el.childNodes}
      function inner(el){var b=buf;buf='';il++;walk(el);il--;var t=buf.replace(/[ \t\n\r ]+/g,' ').trim();buf=b;return t}
      function walk(n){var ks=kids(n);for(var i=0;i<ks.length;i++)node(ks[i])}
      function node(n){
        if(n.nodeType===3){buf+=n.nodeValue;return}
        if(n.nodeType!==1||++c>20000)return;
        var t=n.tagName,ro=n.getAttribute('role');
        // Field values, so a cart's quantities or a form's contents show in the text.
        if((t==='INPUT'||t==='SELECT'||t==='TEXTAREA')&&(!n.checkVisibility||n.checkVisibility())){var y=(n.type||'').toLowerCase();
          if(y==='checkbox'||y==='radio')buf+=n.checked?' [x] ':' [ ] ';
          else if(!/^(hidden|submit|button|reset|image|file)$/.test(y)){var v=secret(n)?(n.value?'\u2022\u2022\u2022':''):t==='SELECT'?(n.selectedOptions[0]?n.selectedOptions[0].text:''):n.value;if(v)buf+=' [='+clip(v,40)+'] '}
          return}
        if(SKIP[t]||/^(INPUT|SELECT|TEXTAREA|BUTTON|OPTION|IFRAME|CANVAS|VIDEO|AUDIO|DIALOG)$/.test(t)||n.getAttribute('aria-hidden')==='true')return;
        if(n.checkVisibility&&!n.checkVisibility({visibilityProperty:true,checkVisibilityCSS:true})&&getComputedStyle(n).display!=='contents')return;
        if(n!==root&&(t==='NAV'||ro==='navigation'))return;
        if(fit&&(NOISE[t]||NOISE[ro]))return;
        // Formatting inside editors, so bold or italic set there can be checked with text.
        var FM=n.isContentEditable&&{STRONG:['**','**'],B:['**','**'],EM:['_','_'],I:['_','_'],U:['<u>','</u>'],S:['~~','~~']}[t];
        if(FM){buf+=FM[0];walk(n);buf+=FM[1];return}
        if(il){if(t==='IMG'){if(n.alt)buf+=' '+n.alt+' '}else{walk(n);if(BLK[t]||/^(LI|TD|TH)$/.test(t))buf+=' '}return}
        var h=/^H([1-6])$/.exec(t);
        if(h){flush();pf=ind+'#'.repeat(+h[1])+' ';walk(n);flush();pf=ind;return}
        if(t==='BR'){buf+=' ';return}
        if(t==='IMG'){if(n.alt&&n.closest('a'))buf+=' '+n.alt+' ';return}
        if(t==='PRE'){flush();lines.push(ind+'```');String(n.innerText).slice(0,3000).replace(/\n+$/,'').split('\n').forEach(function(l){lines.push(ind+l)});lines.push(ind+'```');return}
        if(t==='CODE'){var x=n.textContent.trim();if(x)buf+=' `'+clip(x,200)+'` ';return}
        if(t==='A'&&n.hasAttribute('href')){var b=inner(n),k=b&&url(n.getAttribute('href'));buf+=' '+b+(k?'['+k+']':'')+' ';return}
        if(t==='UL'||t==='OL'){flush();var sv=ind,j=0,ks=kids(n);
          for(var i=0;i<ks.length;i++){var li=ks[i];if(li.nodeType!==1)continue;if(li.tagName!=='LI'){node(li);continue}
            j++;pf=sv+(t==='OL'?j+'. ':'- ');ind=sv+'  ';walk(li);flush();ind=sv;pf=sv}
          return}
        // Up to 60 rows with text (all with --max 0); empty spacer rows do not count.
        if(t==='TABLE'&&!n.querySelector('table')&&!layout(n)){flush();var rows=[].slice.call(n.rows),cols=0,j=0,left=0;
          rows.forEach(function(r){if(!all&&j>=60){if(/\S/.test(r.textContent))left++;return}
            var cs=[].map.call(r.cells,function(x){return clip(inner(x),200).replace(/\|/g,'\\|')});
            if(!cs.join(''))return;j++;lines.push(ind+'| '+cs.join(' | ')+' |');if(!cols){cols=cs.length;lines.push(ind+'|'+' --- |'.repeat(cols))}});
          if(left)lines.push(ind+'(… '+left+' more rows: --max 0, or table)');return}
        var blk=BLK[t]||t==='LI'||(t.indexOf('-')>0&&/^(block|flex|grid|list-item|table)/.test(getComputedStyle(n).display));
        if(blk)flush();walk(n);if(blk)flush();else if(t==='TD'||t==='TH')buf+=' '}
      node(root);flush();return{lines:lines,urls:[...U.keys()]}}
    // A table used for page layout (long cells holding paragraphs, as on Hacker News) is read
    // as text, so its cells are not cut short like data cells.
    function layout(n){return [].some.call(n.querySelectorAll('td,th'),function(c){return c.textContent.length>200&&!!c.querySelector('div,p,ul,ol,pre,blockquote')})}
    function text(root,all){
      if(root)return md(root,false,all);
      // One article is the content; several (search results, feeds) are items of a list.
      var m=document.querySelector('main,[role=main]'),as=m?[]:document.querySelectorAll('article');
      if(!m&&as.length===1)m=as[0];
      var r=m&&md(m,false,all);
      if(r&&r.lines.join('').length>=200)return r;
      r=md(document.body,true,all);return r.lines.join('').length>=200?r:md(document.body,false,all)}
    function foot(m,used){var f=[];m.urls.forEach(function(u,i){if(!used||used.has(i+1))f.push('['+(i+1)+']: '+u)});return f.length?'\n\n'+f.join('\n'):''}
    // BM25 over the markdown lines; the best ones are returned in page order, each under its nearest heading.
    // -q "/re/flags" is a regular expression; anything else is words.
    function qshow(q){return /^\/.+\/[a-z]*$/s.test(q||'')?q:JSON.stringify(q)}
    function qre(q){var m=/^\/(.+)\/([a-z]*)$/s.exec(q||'');if(!m)return null;try{return new RegExp(m[1],m[2].replace(/[gy]/g,''))}catch(e){throw new Error('bad regular expression '+q+': '+e.message)}}
    function rank(m,q,max){
      var tok=function(s){return s.toLowerCase().match(/[\p{L}\p{N}]+/gu)||[]},L=m.lines,N=L.length,df={},docs=[],avg=0;
      L.forEach(function(l){var tf={},ts=tok(l);ts.forEach(function(w){tf[w]=(tf[w]||0)+1});for(var w in tf)df[w]=(df[w]||0)+1;docs.push({tf:tf,n:ts.length});avg+=ts.length});
      avg=avg/Math.max(N,1)||1;var qs=tok(q),sc=[],re=qre(q),lim=re?500:30;
      if(re)L.forEach(function(l,i){if(re.test(l))sc.push({i:i,s:1})});else docs.forEach(function(d,i){var s=0;if(/^\s*#/.test(L[i]))return;qs.forEach(function(w){var f=d.tf[w];if(!f)return;var idf=Math.log(1+(N-df[w]+0.5)/(df[w]+0.5));s+=idf*f*2.2/(f+1.2*(0.25+0.75*d.n/avg))});if(s>0)sc.push({i:i,s:s})});
      if(!sc.length)return'no text matches '+qshow(q);
      if(!re)sc.sort(function(x,y){return y.s-x.s});
      var pick=new Set(),size=0;
      for(var k=0;k<sc.length&&k<lim;k++){var len=L[sc[k].i].length;if(size+len>max&&pick.size)break;pick.add(sc[k].i);size+=len}
      var out=[],hd=-1,prev=-2;
      [...pick].sort(function(x,y){return x-y}).forEach(function(i){
        for(var h=i;h>=0;h--)if(/^\s*#/.test(L[h]))break;
        if(h>=0&&h!==hd&&h!==i){out.push(L[h]);hd=h}else if(prev>=0&&i!==prev+1)out.push('…');
        out.push(L[i]);prev=i});
      return out.join('\n')}
    function links(root,q){
      var seen=new Set(),inn=[],re=qre(q),ws=q&&!re?q.toLowerCase().split(/\s+/).filter(Boolean):[];
      root.querySelectorAll('a[href]').forEach(function(el){var u=short(el.getAttribute('href'));if(!u||seen.has(u))return;
        if(el.checkVisibility&&!el.checkVisibility({visibilityProperty:true,checkVisibilityCSS:true}))return;
        var nm=name(el,60),hay=(nm+' '+u).toLowerCase();if(re?!re.test(nm+' '+u):ws.some(function(w){return hay.indexOf(w)<0}))return;
        seen.add(u);inn.push(ref(el)+' '+JSON.stringify(nm)+' '+u)});
      return inn.join('\n')||(q?'no link matches '+qshow(q):'(no links)')}

    // One window of a long result. The continuation note starts with \x1e: the client prints
    // such lines to stderr, so data piped to a file stays clean; page text cannot carry one.
    // max_chars 0 = everything.
    function nox(s){return String(s).replace(/\x1e/g,'')}
    function chunk(body,a){body=nox(body);var off=a.offset||0,max=a.max_chars===0?1/0:(a.max_chars||6000),tot=body.length,cut=body.slice(off,off+max);
      if(off+max<tot){var nl=cut.lastIndexOf('\n');if(nl>max*0.6)cut=cut.slice(0,nl);cut+='\n\x1e… '+(tot-off-cut.length)+' more chars; --offset '+(off+cut.length)+' (or --max 0, -o FILE)'}
      return cut}

    // Rows of the biggest visible table (or of --rows matches) as TSV or JSON, with each row's
    // main link and id when it has them.
    function table(a){
      var root=a.ref?get(a.ref):a.selector?document.querySelector(a.selector):null;
      if(a.selector&&!root)throw new Error('selector matched nothing');
      function vis(e){return e.getClientRects().length>0}
      // Cell text; a cut-off link text ("A Light in the ...") is completed from its title attribute.
      // Buttons inside a cell (Add to basket, Star) are left out; noscript markup never counts.
      function ct(e){var t=(e.innerText!=null?e.innerText:e.textContent||'').replace(/\s+/g,' ').trim();
        if(t&&!/^(BUTTON|SELECT)$/.test(e.tagName))e.querySelectorAll('button,[role=button],input[type=submit],input[type=button]').forEach(function(b){
          var v=(b.innerText||b.value||'').replace(/\s+/g,' ').trim();if(v)t=t.replace(v,'').replace(/\s+/g,' ').trim()});
        if(/(\.\.\.|…)/.test(t))e.querySelectorAll('[title]').forEach(function(x){var v=(x.innerText||'').replace(/\s+/g,' ').trim(),b=v.replace(/\s*(\.\.\.|…)$/,''),ti=x.getAttribute('title').replace(/\s+/g,' ').trim();
          if(b&&b!==v&&ti.indexOf(b)===0&&t.indexOf(v)>=0)t=t.replace(v,ti)});
        return t}
      // The row's main link: most letters and digits, icon-only links skipped, action links (vote,
      // hide, cart; ?how=, ?do=) and bare host or URL texts ("(github.com)" after a title) down-weighted,
      // links in a title or name counted twice.
      function mainLink(el){var best=null,bs=0,first=null;
        [].forEach.call(el.querySelectorAll('a[href]'),function(x){var h=x.getAttribute('href'),u;if(!h||h[0]==='#'||/^(javascript|mailto|tel):/i.test(h))return;
          if(!first)first=x;if(!vis(x))return;var s=(ct(x).match(/[\p{L}\p{N}]/gu)||[]).length;if(s<2)return;try{u=new URL(x.href)}catch(e){return}
          if(/(^|\/)(vote|upvote|downvote|login|logout|signin|signup|hide|flag|report|fave|favorite|like|share|subscribe|follow|cart|wishlist)(\.\w+)?(\/|$)/i.test(u.pathname)||/[?&](how|action|act|do)=/i.test(u.search)||/^(https?:\/\/)?[\w-]+(\.[\w-]+)+(\/\S*)?$/i.test(ct(x)))s/=10;
          var c=x.closest('h1,h2,h3,h4,h5,h6,[class*=title],[class*=name]');if(c&&el.contains(c))s*=2;
          if(s>bs){bs=s;best=x}});
        best=best||first;return best?best.href:''}
      function cells(el){var c=[].filter.call(el.children,vis);return(c.length?c:[el]).map(ct)}
      // Siblings sharing tag and first class (a product grid, search results), each followed down
      // through single-child wrappers (li > article). Menus fall out: one cell, short text, or nav.
      function cards(){var skip='nav,header,footer,select,[role=navigation],[role=menu],[role=menubar],[role=tablist]',top=null;
        function sig(e){var c=e.classList&&e.classList[0];return e.tagName.toLowerCase()+(c?'.'+CSS.escape(c):'')}
        function down(e){for(var c;(c=[].filter.call(e.children,vis)).length===1&&c[0].children.length;)e=c[0];return e}
        [root||document.body].concat([].slice.call((root||document.body).querySelectorAll('*'))).forEach(function(p){
          if(p.children.length<3)return;var g={},big=null;
          [].forEach.call(p.children,function(c){var k=sig(c);(g[k]=g[k]||[]).push(c);if(!big||g[k].length>g[big].length)big=k});
          var its=g[big].filter(vis);if(its.length<3||p.closest(skip))return;
          var rs=its.map(function(it){var el=down(it);return{el:el,it:it,c:cells(el)}}),full=0,ln=0,lk=0;
          rs.forEach(function(r){var n=r.c.filter(Boolean).length;if(n>=2)full++;ln+=r.c.join(' ').length;if(r.el.querySelector('a[href]')||r.el.closest('a[href]'))lk++});
          if(full*2<=rs.length||ln/rs.length<8)return;
          var sc=rs.length*Math.min(6,rs.reduce(function(s,r){return s+r.c.filter(Boolean).length},0)/rs.length)*(lk*2>rs.length?1.5:1);
          if(!top||sc>top.sc)top={sc:sc,rows:rs,p:p}});
        if(!top)return null;
        // A selector for --rows / crawl that matches these cards and nothing else.
        var e0=top.rows[0].el,it=top.rows[0].it,n=top.rows.length,pin=false,sel=sig(e0);
        function cnt(q){try{return[].filter.call(document.querySelectorAll(q),vis).length}catch(x){return-1}}
        if(cnt(sel)!==n){var q=sig(top.p)+' > '+sig(it)+(it!==e0?' > '+sig(e0):'');if(cnt(q)===n)sel=q;else sel=null}
        if(sel)pin=true;else sel=sig(e0);
        return{rows:top.rows,sel:sel,pin:pin}}
      var head=null,rows=[],src,tb=false;
      if(a.rows){
        var els=[].filter.call((root||document).querySelectorAll(a.rows),vis);
        if(!els.length)throw new Error('no visible element matches '+a.rows);
        rows=els.map(function(el){return{el:el,c:cells(el)}});src=a.rows;
      }else{
        var t=root&&root.tagName==='TABLE'?root:null,best=0,cs;
        if(!t)(root||document).querySelectorAll('table').forEach(function(x){var n=[].filter.call(x.rows,vis).length;if(n>best){best=n;t=x}});
        // A real table wins; without one (or with only a tiny one), repeated cards.
        if(!t||best<3&&!(root&&root.tagName==='TABLE'))cs=cards();
        if(cs){rows=cs.rows;src='cards '+cs.sel+(cs.pin?' (guessed; pin with --rows \''+cs.sel+'\')':' (guessed)')}
        else if(!t)throw new Error('no table or repeated cards here; give --rows CSS (one match per row)');
      }
      // Card columns are named after the first card's cells (h3, price_color), when those differ.
      if(src&&rows.length){var hn=[].filter.call(rows[0].el.children,vis).map(function(e){return(e.classList[0]||e.tagName.toLowerCase()).replace(/[\t\n]/g,'')});
        if(hn.length>1&&new Set(hn).size===hn.length)head=hn}
      if(!src){
        // Expand colspan and rowspan into a plain grid, so columns line up. Leading header rows
        // (in thead, or all th) are merged into one name per column ("Height m").
        var hold=[],heads=[];
        [].forEach.call(t.rows,function(tr){if(!vis(tr))return;var cs=[],col=0,n=tr.cells.length;
          function carry(){while(hold[col]&&hold[col].left>0){cs[col]=hold[col].t;hold[col].left--;n++;col++}}
          carry();[].forEach.call(tr.cells,function(td){var sp=Math.min(td.colSpan||1,50),rs=Math.min(td.rowSpan||1,1000),tx=ct(td);
            for(var k=0;k<sp;k++){cs[col]=tx;hold[col]=rs>1?{left:rs-1,t:tx}:null;col++;carry()}});
          if(!rows.length&&(tr.parentNode.tagName==='THEAD'||[].every.call(tr.cells,function(c){return c.tagName==='TH'})))heads.push(cs);else rows.push({el:tr,c:cs,n:n})});
        if(heads.length)head=[];heads.forEach(function(h){h.forEach(function(x,i){x=x.replace(/\[[^\]]{1,12}\]/g,'').trim();if(x&&head[i]!==x&&(head[i]||'').split(' ').pop()!==x)head[i]=head[i]?head[i]+' '+x:x})});
        tb=true;src='table'+(t.id?'#'+t.id:t.className?'.'+String(t.className).trim().split(/\s+/)[0]:'');
      }
      // Separator and ad rows have far fewer cells than the usual row.
      var cnt,w;
      function sep(){cnt={};w=0;rows.forEach(function(r){cnt[r.c.length]=(cnt[r.c.length]||0)+1});for(var k in cnt)if(!w||cnt[k]>cnt[w])w=+k;
        rows=rows.filter(function(r){return(r.n||r.c.length)*2>w&&r.c.some(Boolean)})}
      sep();
      // Two-row records (a title row, then a row of details under an empty first cell, as on
      // Hacker News) become one row, when at least a third of the rows are such continuations.
      if(tb&&!a.rows){var cont=rows.map(function(r,i){var p=rows[i-1];return i>0&&!r.c[0]&&!!p.c[0]});
        if(cont.filter(Boolean).length*3>=rows.length){var m=[];
          rows.forEach(function(r,i){var p=m[m.length-1];if(cont[i]&&p&&!p.mg){p.c=p.c.concat(r.c.filter(Boolean));p.n=0;p.mg=1}else m.push(r)});
          rows=m;sep()}}
      if(!rows.length)throw new Error('the table has no data rows');
      rows.forEach(function(r){while(r.c.length<w)r.c.push('');r.c.length=w;
        var id=r.el.getAttribute('data-id')||'';if(!id)[].some.call(r.el.attributes,function(x){if(/^data-[\w-]*id$/i.test(x.name)&&x.value){id=x.value;return true}});
        if(!id&&/\d/.test(r.el.id)&&r.el.id.length<=40)id=r.el.id;r.id=id;r.l=mainLink(r.el)});
      head=(head||[]).slice(0,w);while(head.length<w)head.push('');
      // Columns empty in every row (images, checkboxes) are left out.
      var keep=[];for(var i=0;i<w;i++)if(rows.some(function(r){return r.c[i]}))keep.push(i);
      var names=keep.map(function(i,j){return head[i]||'c'+(j+1)}),hasId=rows.some(function(r){return r.id}),hasL=rows.some(function(r){return r.l});
      // Reserve metadata keys before naming source columns. Use the same names in TSV and JSON.
      var used=new Set(),suffix=new Map();if(hasL)used.add('link');if(hasId)used.add('id');
      names=names.map(function(base){var name=base,i=suffix.get(base)||2;
        while(used.has(name))name=base+'_'+i++;suffix.set(base,i);used.add(name);return name});
      if(hasL)names.push('link');if(hasId)names.push('id');
      var out=rows.map(function(r){var v=keep.map(function(i){return r.c[i]});if(hasL)v.push(r.l);if(hasId)v.push(r.id);return v});
      var note='\n\x1e'+rows.length+' rows from '+nox(src).replace(/\s+/g,' ');
      if(a.json){
        // Count array delimiters and commas in the cap. Never slice a JSON value.
        var parts=[],size=2;
        for(var j=0;j<out.length;j++){
          var o=Object.create(null);names.forEach(function(n,i){o[n]=out[j][i]});
          var part=JSON.stringify(o);size+=part.length+(j?1:0);
          if(a.max_chars>0&&size>a.max_chars){note+='\n\x1e'+(out.length-j)+(out.length-j===1?' row':' rows')+' omitted (--max 0 for all)';break}
          parts.push(part)}
        return '['+parts.join(',')+']'+note}
      var body=[names].concat(out).map(function(v){return v.map(function(c){return String(c).replace(/[\t\r\n]+/g,' ')}).join('\t')}).join('\n');
      return chunk(body,a)+note}

    var VM=60;
    function read(a){
      var root=a.ref?get(a.ref):a.selector?document.querySelector(a.selector):null;
      if(a.selector&&!root)throw new Error('selector matched nothing');
      // A read scoped to one field shows its whole value; elsewhere values are cut at 60 chars.
      VM=root&&(/^(INPUT|TEXTAREA|SELECT)$/.test(root.tagName)||ceRoot(root))?20000:60;
      var body,md0=null,so=null,qm=a.query&&a.mode!=='text'&&a.mode!=='links';
      if(qm){
        var q=a.query.toLowerCase().trim(),ws=q.split(/\s+/).filter(Boolean),hits=[],re=qre(a.query);
        var wb=ws.map(function(w){return new RegExp('(^|[^a-z0-9])'+w.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')+'($|[^a-z0-9])')});
        scan({mode:'all',full:true,links:true,root:root}).forEach(function(x){var el=x.el;if(!el&&!x.tel)return;
          var nm=x.s.toLowerCase(),at=!el?'':((el.id||'')+' '+(el.getAttribute('name')||'')+' '+(el.getAttribute('placeholder')||'')+' '+(el.getAttribute('href')||'').replace(/^[a-z]+:\/\/[^\/]+/i,'')+' '+(el.title||'')).toLowerCase();
          if(re){var nq=el&&/"((?:[^"\\]|\\.)*)"/.exec(x.s);if(!(nq&&re.test(nq[1]))&&!re.test(x.s)&&!(at&&re.test(at)))return;x.all=true;if(!el){var r0=x.tel.getBoundingClientRect();x.inv=r0.bottom>0&&r0.top<innerHeight}hits.push({sc:-hits.length,x:x});return}
          var sc=0,hit=0;ws.forEach(function(w,i){if(wb[i].test(nm)){sc+=3;hit++}else if(nm.indexOf(w)>=0){sc+=2;hit++}else if(at.indexOf(w)>=0){sc++;hit++}});
          if(!hit)return;if(nm.indexOf(q)>=0)sc+=2;if(nm.indexOf('"'+q+'"')>=0)sc+=4;x.all=hit===ws.length;
          if(!el){var r=x.tel.getBoundingClientRect();x.inv=r.bottom>0&&r.top<innerHeight;sc-=0.25}
          if(x.inv)sc+=0.5;hits.push({sc:sc,x:x})});
        if(hits.some(function(h){return h.x.all}))hits=hits.filter(function(h){return h.x.all});
        hits.sort(function(p,r){return r.sc-p.sc});
        body=hits.slice(0,10).map(function(h){var x=h.x;return(x.el?x.s:ref(x.tel)+' text '+JSON.stringify(clip(x.s,100)))+(x.inv?'':' (offscreen)')}).join('\n')||'no match for '+qshow(a.query);
      }else if(a.mode==='text'){
        md0=text(root,a.max_chars===0);body=a.query?rank(md0,a.query,a.max_chars||6000):md0.lines.join('\n')||(root?'(no text there: try read --all, or shot for images and canvas)':'(no text on the page)');
      }else if(a.mode==='links'){
        body=links(root||document.body,a.query);
      }else{
        var so={mode:a.mode,full:a.full,root:root};
        body=scan(so).map(function(x){return x.s}).join('\n')||(a.full?'(nothing found)':'(nothing in viewport; scroll or use --full)');
      }
      if(!qm){
        var k=(a.mode||'interactive')+'|'+(a.ref||a.selector||'')+'|'+(a.full?1:0)+'|'+(a.query||''),old=S.last[k];S.last[k]=body;
        if(a.diff)body=old==null?'(first read of this page in this mode; full result)\n'+body:diff(old,body)}
      var cut=chunk(body,a);
      // Each chunk lists the URLs of the [n] links it contains.
      if(md0){var used=new Set();cut.replace(/\[(\d+)\]/g,function(_,n){used.add(+n)});cut+=foot(md0,used)}
      // Say what this read left out, so the model does not go looking for it with js.
      if(so&&so.off)cut+='\n(+'+so.off+' controls off-screen: --full or -q)';
      var de=document.documentElement;
      return(document.title?nox(clip(document.title,80))+' | ':'')+location.href.slice(0,200)+' | scroll '+Math.round(scrollY)+'/'+Math.max(0,de.scrollHeight-innerHeight)+(document.readyState==='complete'?'':' | still loading')+'\n'+cut}

    function deep(x,y){var e=document.elementFromPoint(x,y);while(e&&e.shadowRoot){var n=e.shadowRoot.elementFromPoint(x,y);if(!n||n===e)break;e=n}return e}
    function inside(el,c){for(;c;c=c.parentNode||c.host)if(c===el)return true;return false}
    function target(a){var el;
      if(!a.ref&&a.selector){var ms=document.querySelectorAll(a.selector);el=ms[0];if(!el)throw new Error('no element matches '+a.selector);
        if(ms.length>1)S.note=' (1 of '+ms.length+' matches)';a.ref=ref(el)}
      if(a.ref){el=get(a.ref);var r=el.getBoundingClientRect();
        if(r.top<0||r.left<0||r.bottom>innerHeight||r.right>innerWidth){el.scrollIntoView({block:'center',inline:'center'});r=el.getBoundingClientRect()}
        // Events go to the innermost element under the pointer, as a real click would, so
        // a link or button nested in the referenced element still activates.
        var x=r.left+r.width/2,y=r.top+r.height/2,h=deep(x,y);
        return{el:el,to:h&&inside(el,h)?h:el,x:x,y:y,r:r}}
      if(a.x!=null&&a.y!=null){el=deep(a.x,a.y);if(!el)throw new Error('nothing at '+a.x+','+a.y);return{el:el,to:el,x:a.x,y:a.y}}
      return null}
    function need(a){var t=target(a);if(!t)throw new Error('pass a ref, --sel or --xy (find the element with read -q "…")'+(a.action==='click'&&a.text!=null?'; --answer on click only answers a dialog':''));return t}
    function mev(el,type,x,y,more){var P=type.indexOf('pointer')===0,C=P&&window.PointerEvent?PointerEvent:MouseEvent;
      var i={bubbles:!/enter|leave/.test(type),cancelable:true,composed:true,view:window,clientX:x,clientY:y,screenX:x+screenX,screenY:y+screenY,button:0,buttons:/down/.test(type)?1:0,detail:1};
      if(P){i.pointerId=1;i.pointerType='mouse';i.isPrimary=true}
      if(more)for(var k in more)i[k]=more[k];
      return el.dispatchEvent(new C(type,i))}
    function watch(pf){S.fx=0;var mo=new MutationObserver(hit),ev=['input','change','scroll','hashchange','submit'];
      function stop(){mo.disconnect();ev.forEach(function(e){removeEventListener(e,hit,true)})}
      // Moving focus off an edited field makes the browser fire its change: not a reaction to this click.
      function hit(e){if(pf&&e&&e.type==='change'&&e.target===pf)return;S.fx=1;stop()}
      mo.observe(document,{subtree:true,childList:true,attributes:true,characterData:true});ev.forEach(function(e){addEventListener(e,hit,true)});setTimeout(stop,3000)}
    // While Safari's window is in the background (the usual case here), focus() moves focus
    // without firing focus/blur. Forms that commit on blur (Angular) then never see the
    // value, so send those events ourselves, as moving focus would.
    // Like a real press, focus goes to the nearest focusable ancestor, or leaves the old element;
    // a cancelled mousedown (keep) moves nothing. p is the focus from before the action: the
    // page may have moved focus itself meanwhile (sliders do, in mousedown), silently too.
    function foc(el,p,keep){if(p===undefined)p=document.activeElement;
      if(!keep){var f=el;while(f&&!(f.tabIndex>=0||f.isContentEditable))f=f.parentElement||(f.getRootNode&&f.getRootNode().host);
        if(f!==document.activeElement){if(f)try{f.focus({preventScroll:true})}catch(e){}else if(p&&p.blur)p.blur()}}
      fsync(p)}
    // Fire the focus events a focus change from p to the current element would have fired.
    function fsync(p){var now=document.activeElement;if(document.hasFocus()||now===p)return;
      if(p&&p!==document.body){p.dispatchEvent(new FocusEvent('blur',{relatedTarget:now}));p.dispatchEvent(new FocusEvent('focusout',{bubbles:true,composed:true,relatedTarget:now}))}
      if(now&&now!==document.body){now.dispatchEvent(new FocusEvent('focus',{relatedTarget:p}));now.dispatchEvent(new FocusEvent('focusin',{bubbles:true,composed:true,relatedTarget:p}))}}
    function press(t,d){var el=t.to||t.el,p=document.activeElement;
      mev(el,'pointerdown',t.x,t.y,d);var go=mev(el,'mousedown',t.x,t.y,d);
      foc(el,p,!go);
      mev(el,'pointerup',t.x,t.y,d);mev(el,'mouseup',t.x,t.y,d);return mev(el,'click',t.x,t.y,d)}
    function setv(el,v){var p=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(p,'value').set.call(el,v);
      el.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText',data:v}));el.dispatchEvent(new Event('change',{bubbles:true}))}
    function edit(a){var t=target(a),el=t?t.el:document.activeElement,fill=a.action==='fill',text=a.text==null?'':String(a.text);
      if(!t&&(!el||el===document.body))throw new Error('nothing is focused; pass a ref');
      var inp=el.tagName==='INPUT'||el.tagName==='TEXTAREA';
      if(!inp&&!el.isContentEditable)throw new Error(desc(el)+' is not editable');
      if(inp&&(el.readOnly||el.matches(':disabled')))throw new Error('field is readonly or disabled');
      foc(el);
      if(fill){if(inp)el.select();else getSelection().selectAllChildren(el)}
      else if(inp)try{el.setSelectionRange(el.value.length,el.value.length)}catch(e){}
      else{var g=getSelection();g.selectAllChildren(el);g.collapseToEnd()}
      var before=inp?el.value:null,ok=false,keys=!fill&&text&&text.length<=500,held=0;
      // type sends each character as keys (keydown, keypress, the insertion, keyup), as a person
      // typing would, so key handlers (suggestions, masks) run; a key the page cancels is not typed.
      if(keys)held=typeKeys(el,text);
      else{try{ok=text?document.execCommand('insertText',false,text):(fill?document.execCommand('delete'):true)}catch(e){}
        if(inp){if(fill&&(!ok||el.value!==text&&el.value===before))setv(el,text)}
        else if(!ok)el.textContent=(fill?'':el.textContent)+text}
      if(!fill&&inp&&text&&!held&&el.value===before)throw new Error('the field rejected the input');
      if(!fill&&inp&&a.submit&&el.value!==before+text)throw new Error('input changed or was rejected; not submitted');
      return(fill?'filled ':'typed into ')+desc(el)+(inp?state(el):' ='+JSON.stringify(clip(el.innerText,60)))+
        (held?' ('+held+' key'+(held>1?'s':'')+' cancelled by the page)':'')+(!fill&&text.length>500?' (over 500 chars: typed at once, no key events)':'')}
    function typeKeys(el,text){var held=0;
      Array.from(text).forEach(function(ch){var k=ch==='\n'?'Enter':ch,i=kinit(k,{bubbles:true,cancelable:true,composed:true,view:window});
        if(ch!==ch.toLowerCase())i.shiftKey=true;
        var go=el.dispatchEvent(new KeyboardEvent('keydown',i));
        if(go)go=el.dispatchEvent(new KeyboardEvent('keypress',i));
        if(go){if(!(k==='Enter'&&el.tagName==='INPUT'))keydef(el,k,i)}else held++;
        el.dispatchEvent(new KeyboardEvent('keyup',i))});
      return held}
    function kinit(k,i){i.key=k;i.code=k===' '?'Space':k.length===1?(/[0-9]/.test(k)?'Digit'+k:/[a-z]/i.test(k)?'Key'+k.toUpperCase():''):k.length>2?k:'';
      i.keyCode=i.which=KC[k]||(k.length===1?k.toUpperCase().charCodeAt(0):0);return i}
    var KC={Enter:13,Tab:9,Escape:27,Backspace:8,Delete:46,' ':32,ArrowLeft:37,ArrowUp:38,ArrowRight:39,ArrowDown:40,Home:36,End:35,PageUp:33,PageDown:34};
    var KN={space:' ',return:'Enter',esc:'Escape',left:'ArrowLeft',right:'ArrowRight',up:'ArrowUp',down:'ArrowDown',del:'Delete',pgup:'PageUp',pgdn:'PageDown'};
    Object.keys(KC).forEach(function(k){KN[k.toLowerCase()]=k});
    function key(a){var t=target(a),el=t?t.el:(document.activeElement||document.body);
      if(t)foc(el);
      var ps=String(a.key||'').split('+'),k=ps.pop()||'+',i={bubbles:true,cancelable:true,composed:true,view:window};
      if(k.length>1)k=KN[k.toLowerCase()]||k;
      ps.forEach(function(p){p=p.toLowerCase();i[p==='cmd'||p==='meta'?'metaKey':p==='ctrl'?'ctrlKey':p==='alt'||p==='option'?'altKey':'shiftKey']=true});
      kinit(k,i);
      var go=el.dispatchEvent(new KeyboardEvent('keydown',i));
      if(go&&(k.length===1||k==='Enter'))go=el.dispatchEvent(new KeyboardEvent('keypress',i))&&go;
      if(go&&k==='Enter'&&el.tagName==='INPUT'&&el.form){if(el.form.requestSubmit)el.form.requestSubmit();else el.form.submit()}
      // Tab's default action, which a dispatched event does not perform: move focus on.
      var moved='';
      if(go&&k==='Tab'){var p0=document.activeElement,L=[].filter.call(document.querySelectorAll('a[href],button,input,select,textarea,[tabindex],[contenteditable]'),function(e){return e.tabIndex>=0&&!e.disabled&&(!e.checkVisibility||e.checkVisibility())});
        var j=L.indexOf(el),nx=L.length?L[(j+(i.shiftKey?-1:1)+L.length)%L.length]:null;
        if(nx){try{nx.focus({preventScroll:true})}catch(e){}fsync(p0);if(document.activeElement===nx)moved=' (focus: '+desc(nx)+')'}}
      // Sliders: report the value; a native range input also needs the key's default action.
      var sl=el.getAttribute('role')==='slider'||el.tagName==='INPUT'&&el.type==='range';S.slider=sl;
      if(sl&&go&&el.tagName==='INPUT')rangeKey(el,k,i);
      var ed=sl?' ='+JSON.stringify(clip(el.getAttribute('aria-valuetext')||el.getAttribute('aria-valuenow')||el.value||'',30)):k==='Tab'?'':go?keydef(el,k,i):/^(Backspace|Delete|Enter)$|^.$/.test(k)&&(el.isContentEditable||el.tagName==='TEXTAREA'||el.tagName==='INPUT')?fval(el)+(el.isContentEditable?fmt(k,i):''):'';if(ed)S.fx=1;
      el.dispatchEvent(new KeyboardEvent('keyup',i));
      return'key '+a.key+(go?'':' (handled by page)')+moved+ed}
    // Formatting shortcuts (cmd+b/i/u): the state at the selection afterwards.
    var FMT={b:'bold',i:'italic',u:'underline'};
    function fmt(k,i){var c=(i.metaKey||i.ctrlKey)&&!i.altKey&&FMT[k.toLowerCase()];if(!c)return'';
      var on;try{on=document.queryCommandState(c)}catch(e){}return on==null?'':' ('+c+(on?' on)':' off)')}
    function seltext(){var t=String(getSelection());return t?' (selected '+JSON.stringify(clip(t,60))+')':''}
    function fval(el){var inp=el.tagName==='INPUT'||el.tagName==='TEXTAREA';return' ='+JSON.stringify(inp&&secret(el)?(el.value?'\u2022\u2022\u2022':''):clip(inp?el.value:el.innerText,60))}
    function rangeKey(el,k,i){var mn=el.min===''?0:+el.min,mx=el.max===''?100:+el.max,st=!el.step||el.step==='any'?1:+el.step,v=+el.value,big=Math.max(st,(mx-mn)/10);
      var n={ArrowRight:v+st,ArrowUp:v+st,ArrowLeft:v-st,ArrowDown:v-st,PageUp:v+big,PageDown:v-big,Home:mn,End:mx}[k];if(n==null||i.metaKey||i.ctrlKey)return;
      n=Math.min(mx,Math.max(mn,n));if(n===v)return;
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(el,String(n));
      el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}))}
    // select on a text field or editor: select the first match of the text (case-insensitive fallback).
    function seltxt(el,want){if(!want)throw new Error('select needs the text to select in '+desc(el));
      foc(el);var inp=!el.isContentEditable,all,ns=[];
      if(inp)all=el.value;else{var w=document.createTreeWalker(el,NodeFilter.SHOW_TEXT),n;all='';while((n=w.nextNode())){ns.push([n,all.length]);all+=n.data}}
      var x=all.indexOf(want);if(x<0)x=all.toLowerCase().indexOf(want.toLowerCase());
      if(x<0)throw new Error('no text '+JSON.stringify(want)+' in '+desc(el)+' ='+JSON.stringify(clip(all,60)));
      if(inp){el.setSelectionRange(x,x+want.length);return'selected '+JSON.stringify(all.substr(x,want.length))+' in '+desc(el)}
      function at(o,end){for(var j=0;j<ns.length;j++){var s=ns[j][1],L=ns[j][0].data.length;if(end?o>s&&o<=s+L:o>=s&&o<s+L)return[ns[j][0],o-s]}}
      var p=at(x,false),q=at(x+want.length,true),r=document.createRange(),g=getSelection();
      r.setStart(p[0],p[1]);r.setEnd(q[0],q[1]);g.removeAllRanges();g.addRange(r);
      return'selected '+JSON.stringify(clip(String(g),60))+' in '+desc(el)}
    // Default actions of editing keys in fields, which dispatched key events do not perform.
    function keydef(el,k,i){var inp=el.tagName==='TEXTAREA'||el.tagName==='INPUT'&&!/^(checkbox|radio|file|range|color|submit|button|reset|image|hidden)$/i.test(el.type);
      if(!inp&&!el.isContentEditable)return'';
      var mod=i.metaKey||i.ctrlKey,sh=i.shiftKey,g=getSelection(),before=inp?el.value:el.innerHTML,ok=false;
      function val(){return fval(el)}
      if(!inp&&(!g.rangeCount||!inside(el,g.anchorNode))){g.selectAllChildren(el);g.collapseToEnd()}
      if(mod&&!i.altKey&&/^a$/i.test(k)){if(inp)el.select();else g.selectAllChildren(el);return' (all selected)'}
      // Formatting shortcuts the page left alone (an editor in a frame that cannot take focus).
      if(!inp&&mod&&!i.altKey&&FMT[k.toLowerCase()]){if(g.isCollapsed||!inside(el,g.anchorNode))return' (nothing selected: select R "text" first)';
        try{document.execCommand(FMT[k.toLowerCase()])}catch(e){}return val()+fmt(k,i)}
      if(mod||i.altKey){if(!/^Arrow/.test(k))return''}
      if(inp&&/^Arrow(Up|Down)$/.test(k))return'';
      if(k==='Backspace'||k==='Delete'){try{ok=document.execCommand(k==='Backspace'?'delete':'forwardDelete')}catch(e){}
        return val()}
      if(/^(Arrow(Left|Right|Up|Down)|Home|End)$/.test(k)){var back=/Left|Up|Home/.test(k),line=k==='Home'||k==='End'||i.metaKey,vert=/Up|Down/.test(k);
        if(!inp){try{g.modify(sh?'extend':'move',back?'backward':'forward',vert?(i.metaKey?'documentboundary':'line'):line?'lineboundary':i.altKey?'word':'character')}catch(e){}return sh?seltext():''}
        var L=el.value.length,s=el.selectionStart,e=el.selectionEnd;if(s==null)return'';
        var bw=el.selectionDirection==='backward',f=sh?(bw?s:e):(back?s:e),an=sh?(bw?e:s):null;
        if(sh||s===e||line)f=line?(back?0:L):Math.max(0,Math.min(L,f+(back?-1:1)));
        try{if(sh)el.setSelectionRange(Math.min(an,f),Math.max(an,f),f<an?'backward':'forward');else el.setSelectionRange(f,f)}catch(x){}
        return' (caret '+el.selectionStart+(el.selectionEnd!==el.selectionStart?'-'+el.selectionEnd:'')+'/'+L+')'}
      if(k==='Enter'){if(el.tagName==='INPUT')return'';try{ok=document.execCommand(inp?'insertText':'insertParagraph',false,'\n')}catch(e){}
        return val()}
      if(Array.from(k).length===1){try{ok=document.execCommand('insertText',false,k)}catch(e){}
        return val()}
      return''}
    function pick(a){var el=need(a).el,want=String(a.text==null?'':a.text);
      if(el.tagName!=='SELECT'){if(el.isContentEditable||el.tagName==='TEXTAREA'||el.tagName==='INPUT'&&typeof el.selectionStart==='number')return seltxt(el,want);
        throw new Error(desc(el)+' is not a <select> or text field; click it instead')}
      var os=[].slice.call(el.options),o=os.find(function(o){return o.value===want||o.text.trim()===want})||os.find(function(o){return o.text.toLowerCase().indexOf(want.toLowerCase())>=0});
      if(!o){var tx=os.map(function(o){return o.text.trim()});throw new Error('no option '+JSON.stringify(want)+'; '+tx.length+' options: '+(tx.length>20?tx.slice(0,10).join(' | ')+' | … | '+tx.slice(-5).join(' | '):tx.join(' | ')))}
      foc(el);
      // The prototype setter, so frameworks that track the value (React) see a change.
      Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value').set.call(el,o.value);
      el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));
      var now=el.selectedOptions[0];
      if(el.value!==o.value)return'tried '+JSON.stringify(o.text.trim())+' but the page kept '+JSON.stringify(now?now.text.trim():el.value)+' in '+desc(el);
      return'selected '+JSON.stringify(o.text.trim())+' in '+desc(el)}
    function scroll(a){var de=document.documentElement,pos=function(){return'scroll '+Math.round(scrollY)+'/'+Math.max(0,de.scrollHeight-innerHeight)};
      if(a.ref&&a.dy==null){get(a.ref).scrollIntoView({block:'center'});return pos()}
      var dy=a.dy==null?Math.round(innerHeight*0.8):a.dy,t=target(a),el=t&&t.el;
      while(el&&el!==document.body&&el!==de){var cs=getComputedStyle(el);if(el.scrollHeight>el.clientHeight+1&&/auto|scroll/.test(cs.overflowY)){el.scrollBy(0,dy);return'scrolled '+desc(el)+' to '+Math.round(el.scrollTop)+'/'+(el.scrollHeight-el.clientHeight)}el=el.parentElement}
      scrollBy(0,dy);return pos()}
    function checked(el){return el.type==='checkbox'||el.type==='radio'?el.checked:el.getAttribute('aria-checked')==='true'}
    // Sets a checkbox or radio to the wanted state; safe to repeat.
    function tick(t,want){var el=t.el;if(!/^(checkbox|radio)$/.test(el.type||'')&&!/^(checkbox|radio|switch|menuitemcheckbox|menuitemradio)$/.test(el.getAttribute('role')||''))throw new Error(desc(el)+' is not a checkbox or radio');if(!want&&checked(el)&&(el.type==='radio'||el.getAttribute('role')==='radio'))throw new Error(desc(el)+' is a radio: it cannot be unchecked; check another option of its group');if(checked(el)!==want)press(t);return(checked(el)===want?'':'! not changed: ')+desc(el)+(checked(el)?' checked':' unchecked')}
    function form(f){return Object.keys(f).map(function(r){try{var v=f[r],el=get(r),y=(el.type||'').toLowerCase();
        if(typeof v==='boolean'||y==='checkbox'||y==='radio'||el.getAttribute('role')==='checkbox')return tick(target({ref:r}),v===true||v==='true'||v==='on');
        if(el.tagName==='SELECT')return pick({ref:r,text:v});
        return edit({action:'fill',ref:r,text:v})}catch(e){return'! '+r+': '+(e.message||e)}}).join('\n')}
    function mkfiles(a){var dt=new DataTransfer();(a.files||[]).forEach(function(f){var b=atob(f.b),u=new Uint8Array(b.length);for(var i=0;i<b.length;i++)u[i]=b.charCodeAt(i);dt.items.add(new File([u],f.n,{type:f.t}))});return dt}
    // Files (or text) dropped from outside the page onto a drop zone that has no file input.
    function dropOn(a){var t=need(a),dt=mkfiles(a);if(a.text!=null)dt.setData('text/plain',a.text);
      var de=function(ty){return t.to.dispatchEvent(new DragEvent(ty,{bubbles:true,cancelable:true,composed:true,clientX:t.x,clientY:t.y,dataTransfer:dt}))};
      de('dragenter');de('dragover');var took=!de('drop');var n=(a.files||[]).length;
      return'dropped '+(n?n+' file(s)':'text')+' on '+desc(t.el)+(took?'':' (no drop handler took it: wrong element?)')}
    function upload(a){var el=need(a).el;
      if(el.tagName!=='INPUT'||el.type!=='file')throw new Error(desc(el)+' is not a file input');
      var dt=mkfiles(a);
      el.files=dt.files;el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));
      return'set '+el.files.length+' file(s) on '+desc(el)}
    // For waits: is the text, ref or selector present (and visible)?
    function has(a){var el;
      if(a.ref){var w=R.get(a.ref);el=w&&w.deref();if(el&&!el.isConnected)el=null}
      else if(a.selector)el=document.querySelector(a.selector);
      else return(document.body.innerText||'').toLowerCase().indexOf(String(a.text||'').toLowerCase())>=0;
      return!!el&&(!el.checkVisibility||el.checkVisibility({visibilityProperty:true,checkVisibilityCSS:true}))}
    // Visible text lines before a click or key, to report what appeared after it (delta).
    function lines(){return(document.body&&document.body.innerText||'').split('\n').map(function(l){return l.trim()})}
    // Fields a fill/select/type changed besides its target (an address lookup, a reset).
    function fv(e){return e.type==='checkbox'||e.type==='radio'?String(e.checked):e.value}
    function fsnap(a){var el=null;try{el=a.ref?get(a.ref):a.selector?document.querySelector(a.selector):a.fields?get(Object.keys(a.fields)[0]):null}catch(e){}
      if(!el)el=document.activeElement;var root=el&&el.form||document;S.fa=a;S.fel=el;
      S.f0=[].slice.call(root.querySelectorAll('input:not([type=hidden]),select,textarea'),0,200).map(function(e){return[e,fv(e)]})}
    function fdelta(){var f0=S.f0,a=S.fa||{},own=new Set(),out=[];S.f0=null;if(!f0)return'';
      own.add(S.fel);[a.ref].concat(a.fields?Object.keys(a.fields):[]).forEach(function(r){try{if(r)own.add(get(r))}catch(e){}});
      f0.forEach(function(x){var e=x[0];if(out.length<4&&e.isConnected&&!own.has(e)&&fv(e)!==x[1])out.push(desc(e)+(e.type==='checkbox'||e.type==='radio'?(e.checked?' checked':' unchecked'):' ='+JSON.stringify(secret(e)?'\u2022\u2022\u2022':clip(e.tagName==='SELECT'&&e.selectedOptions[0]?e.selectedOptions[0].text:e.value,40))))});
      return out.join(', ')}
    function pend(){if(S.q0==null)return 0;try{return mcall('pend',[S.q0])}catch(e){return 0}}
    function delta(){var c=fdelta(),t0=S.t0,out=[],f='',p=S.pop||'',o=[],dl=S.dl?1:0;S.t0=null;S.pop='';S.dl=0;try{o=mcall('popTake')}catch(e){}if(!t0)return{t:'',f:'',c:c,p:p,o:o,dl:dl};
      // A line that only shrank (an inline element removed) is not new text.
      var now=lines(),ns=new Set(now),gone=[];t0.forEach(function(l){if(l.length>1&&!ns.has(l))gone.push(l)});
      // After a slider key, lines without letters are its own labels run together (min, max, value).
      var sl=S.slider;S.slider=false;
      now.forEach(function(l){if(out.length<3&&l.length>1&&!(sl&&!/\p{L}/u.test(l))&&!t0.has(l)&&out.indexOf(l)<0&&!gone.some(function(g){return g.length>l.length&&g.indexOf(l)>=0}))out.push(l)});
      if(S.n0!=null)try{f=mcall('fails',[S.n0])}catch(e){}S.n0=null;
      return{t:out.map(function(l){return JSON.stringify(clip(l,100))}).join(' / '),f:f,c:c,p:p,o:o,dl:dl}}
    // CSS :hover cannot be triggered by dispatched events. Copy the page's :hover rules with a
    // class in place of :hover (a constructed sheet, which page CSP does not block) and put the
    // class on the element under the pointer and its ancestors, as a real pointer would.
    var HC={k:-1,n:0,bad:0,sheet:null};
    function hcss(){var ss=document.styleSheets;if(HC.k===ss.length)return HC;var out=[],n=0,bad=0;
      function walk(rs,acc){for(var i=0;i<rs.length;i++){var r=rs[i];
        if(r.selectorText!=null){if(/:hover\b/.test(r.selectorText)){acc.push(r.selectorText.replace(/:hover\b/g,'.__smcp_hover')+'{'+r.style.cssText+'}');n++}}
        else if(r.cssRules){var inner=[];walk(r.cssRules,inner);if(inner.length){var c=r.media?'@media '+r.media.mediaText:r.conditionText!=null&&r.constructor.name.indexOf('Supports')>=0?'@supports '+r.conditionText:'';acc.push(c?c+'{'+inner.join('')+'}':inner.join(''))}}}}
      for(var i=0;i<ss.length;i++){var rs;try{rs=ss[i].cssRules}catch(e){bad++;continue}if(rs)walk(rs,out)}
      var text=out.join('\n');
      try{if(!HC.sheet){HC.sheet=new CSSStyleSheet();document.adoptedStyleSheets=document.adoptedStyleSheets.concat([HC.sheet])}HC.sheet.replaceSync(text)}
      catch(e){var st=document.getElementById('__smcp_hover')||document.documentElement.appendChild(document.createElement('style'));st.id='__smcp_hover';st.textContent=text}
      HC.k=document.styleSheets.length;HC.n=n;HC.bad=bad;return HC}
    function hov(el){if(S.hv)S.hv.forEach(function(e){e.classList.remove('__smcp_hover')});var h=hcss(),l=[];
      for(var e=el;e&&e.nodeType===1;e=e.parentElement||(e.getRootNode&&e.getRootNode().host))l.push(e);
      if(h.n)l.forEach(function(e){e.classList.add('__smcp_hover')});S.hv=l;return h}
    // A link that opens in another tab or window (target other than _self/_top/_parent): its address,
    // for the daemon, since Safari blocks such a load from a dispatched click.
    // A link the browser saves rather than shows (download attribute).
    function dlOf(el){var a=el&&el.closest&&el.closest('a[href][download],area[href][download]');return!!a&&!/^(javascript|mailto|tel):/i.test(a.href)}
    function popOf(el){var a=el&&el.closest&&el.closest('a[href],area[href]');if(!a)return'';var t=(a.getAttribute('target')||'').toLowerCase();
      if(!t||t==='_self'||t==='_top'||t==='_parent'||!/^https?:/i.test(a.href))return'';return a.href}
    // The page's window and the extension's isolated window are distinct. Install
    // these guards in the page world. A watchdog releases them if the daemon exits.
    function guardWindow(token){
      var originals=[],timer;
      function emit(s){document.dispatchEvent(new Event(token+s))}
      function deny(){emit('blocked');return null}
      function restore(){
        clearTimeout(timer);document.removeEventListener(token+'end',restore);
        for(var pair of originals)if(window[pair[0]]===deny)window[pair[0]]=pair[1]}
      try{
        for(var k of ['open','focus','print']){
          originals.push([k,window[k]]);window[k]=deny;
          if(window[k]!==deny){restore();return}}
        document.addEventListener(token+'end',restore);timer=setTimeout(restore,5000);emit('ready')
      }catch(e){restore()}}
    function backgroundGuard(){
      var token='__smcp_bg_'+crypto.getRandomValues(new Uint32Array(4)).join('_'),armed=false,blocked=false,timer;
      function ready(){armed=true}
      function denied(){blocked=true}
      function guard(e){
        var el=e.composedPath()[0],f=e.type==='submit'?el:null;
        var link=!f&&el.closest&&el.closest('a[href],area[href]');
        if(!f&&!link){
          if(el.closest&&el.closest('input[type=file],input[type=color]')){denied();e.preventDefault()}
          return}
        var button=e.submitter,base=document.querySelector('base[target]');
        var t=(button&&button.getAttribute('formtarget'))||(f||link).getAttribute('target')||(base&&base.target)||'_self';
        var url=link?link.href:(button&&button.hasAttribute('formaction')?button.formAction:f.action);
        if(!/^_(self|parent|top)$/i.test(t)||!/^https?:/i.test(url)||link&&link.hasAttribute('download')){
          denied();e.preventDefault()}}
      function release(){
        clearTimeout(timer);document.dispatchEvent(new Event(token+'end'));
        document.removeEventListener(token+'blocked',denied);
        window.removeEventListener('click',guard,true);window.removeEventListener('submit',guard,true);
        return blocked}
      document.addEventListener(token+'ready',ready);
      // M.run starts synchronously. Pass only the random token, never command data.
      try{S.mrun(token,'delete window.__smcpM.slots["'+token+'"];('+guardWindow.toString()+')("'+token+'")')}
      finally{document.removeEventListener(token+'ready',ready)}
      if(!armed)throw new Error('--background could not install page guards (page policy or missing extension); no action sent');
      document.addEventListener(token+'blocked',denied);
      window.addEventListener('click',guard,true);window.addEventListener('submit',guard,true);
      timer=setTimeout(release,5000);return release}
    function checkGuard(blocked){
      if(blocked)throw new Error('--background blocked a popup, focus request or native action; page handlers may have run')}
    S.background=function(a){
      var release=backgroundGuard(),result;
      try{result=act1(a)}finally{checkGuard(release())}
      return result};
    // AXDOMIdentifier is meaningful only within one top-level document. Match a
    // unique native control and confirm the trusted event on that same node.
    S.axTokens=true;
    function axUntag(token){
      var p=S.axTmp;if(!p||p.token!==token)return;
      S.axTmp=null;clearTimeout(p.timer);
      if(p.el.id===p.id)p.el.removeAttribute('id')}
    function ax(a){
      if(!a.token)throw new Error('AX action needs a token');
      try{return axAction(a)}catch(e){axUntag(a.token);throw e}}
    function axAction(a){
      if(a.op==='axEnd'){
        if(!S.axEnd||S.axToken!==a.token){if(a.cancel){axUntag(a.token);return true}throw new Error('AX action could not be verified; do not repeat automatically')}
        return S.axEnd(a)}
      if(document.hasFocus())throw new Error('--ax needs a selected tab in an inactive Safari window');
      var t=need(a),el=t.el,fill=a.action==='fill',role='';
      if(el.getRootNode()!==document||el.matches(':disabled')||!inside(el,deep(t.x,t.y)))
        throw new Error('--ax needs a visible, enabled control');
      if(fill&&el.tagName==='INPUT'&&el.type==='text'&&!el.readOnly&&!secret(el))role='AXTextField';
      if(!fill&&el.tagName==='BUTTON'&&(!el.form||el.type==='button')&&!el.closest('a[href]'))role='AXButton';
      if(!fill&&el.tagName==='INPUT'&&el.type==='checkbox')role='AXCheckBox';
      if(!role)throw new Error('--ax supports plain buttons, checkboxes and plain text fields');
      if(a.op==='axInfo'){
        if(S.axEnd||S.axTmp)throw new Error('AX action busy');
        if(!el.hasAttribute('id')){
          var id='__smcp_ax'+a.token;if(document.getElementById(id))throw new Error('AX id collision');
          S.axTmp={el:el,id:id,token:a.token,timer:setTimeout(function(){if(S.axToken!==a.token)axUntag(a.token)},5000)};
          el.id=id}}
      if(!el.id||document.querySelectorAll('#'+CSS.escape(el.id)).length!==1||!inside(el,deep(t.x,t.y)))
        throw new Error('--ax needs a visible control with a unique, nonempty id');
      if(a.op==='axStart'){
        if(S.axTmp&&S.axTmp.token!==a.token)throw new Error('AX target changed');
        if(S.axEnd||el.id!==a.dom||role!==a.role||ref(el)!==a.node)throw new Error('AX target changed or busy');
        var release=backgroundGuard(),hit=false,kind=fill?'input':'click';
        function observe(e){if(e.isTrusted&&e.composedPath().includes(el))hit=true}
        window.addEventListener(kind,observe,true);
        S.axToken=a.token;var timer=setTimeout(function(){if(S.axEnd&&S.axToken===a.token)S.axEnd({cancel:true})},4500);
        S.axEnd=function(q){
          clearTimeout(timer);S.axEnd=null;S.axToken=null;window.removeEventListener(kind,observe,true);axUntag(a.token);
          var blocked=release();if(q.cancel)return;
          checkGuard(blocked);
          if(fill?el.value!==q.text:!hit)throw new Error('AX action could not be verified; do not repeat automatically');
          return (fill?'filled ':'clicked ')+desc(el)+' (Accessibility)'};return true}
      return {dom:el.id,role:role,node:ref(el)}}
    function act(a){S.note='';if(a.text!=null&&(a.action==='dialog'||a.action==='click'||a.action==='dblclick'))a.text=String(a.text).replace(/^answer\s*[:=]?\s*/i,'');var r=a.background?S.background(a):act1(a);return r+S.note}
    function act1(a){var t;S.fx=1;S.f0=null;S.slider=false;
      if(a.action==='click'||a.action==='dblclick'||a.action==='key'||a.action==='hover'||a.submit){watch(a.action==='key'||a.submit?null:document.activeElement);S.t0=new Set(lines());S.n0=null;try{S.n0=mcall('ncount')}catch(e){}S.pop='';try{mcall('popTake')}catch(e){}}
      if(/^(click|dblclick|rclick|drag|key|hover|fill|check|select|type)$/.test(a.action)){fsnap(a);S.q0=null;try{S.q0=mcall('nn0')}catch(e){}}
      switch(a.action){
        case'click':t=need(a);if(a.text!=null)try{mcall('policy',[String(a.text)])}catch(e){}if(/^(INPUT|TEXTAREA|SELECT)$/.test(t.to.tagName)||t.to.isContentEditable)S.fx=1;if(S.hv)hov(t.to);var go=press(t);S.pop=go?popOf(t.to):'';S.dl=go&&dlOf(t.to);return'clicked '+desc(t.el);
        case'dblclick':t=need(a);if(S.hv)hov(t.to);
          if(a.text!=null)mcall('policy',[String(a.text)]);
          try{press(t);press(t,{detail:2});mev(t.to,'dblclick',t.x,t.y,{detail:2});return'double-clicked '+desc(t.el)}
          finally{if(a.text!=null)mcall('policy',[null])}
        case'drag':t=need(a);var dst=a.to_sel?document.querySelector(a.to_sel):get(a.to);if(!dst)throw new Error('no element matches '+a.to_sel);var dr=dst.getBoundingClientRect(),dx=dr.left+dr.width/2,dy=dr.top+dr.height/2,dh=deep(dx,dy),dto=dh&&inside(dst,dh)?dh:dst;
          // Pointer libraries (sortable lists, sliders) follow the mouse; HTML5 drag and drop needs drag events.
          mev(t.to,'pointerdown',t.x,t.y);mev(t.to,'mousedown',t.x,t.y);
          for(var st=1;st<=5;st++){var mx=t.x+(dx-t.x)*st/5,my=t.y+(dy-t.y)*st/5,mo=deep(mx,my)||dto;mev(mo,'pointermove',mx,my,{buttons:1});mev(mo,'mousemove',mx,my,{buttons:1})}
          var src=t.el.closest('[draggable=true]')||(t.to.closest&&t.to.closest('[draggable=true]'));
          if(src){var dt=new DataTransfer(),de=function(el,ty,x,y){var ev=new DragEvent(ty,{bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,dataTransfer:dt});return el.dispatchEvent(ev)};
            de(src,'dragstart',t.x,t.y);de(dto,'dragenter',dx,dy);de(dto,'dragover',dx,dy);de(dto,'drop',dx,dy);de(src,'dragend',dx,dy)}
          mev(dto,'pointerup',dx,dy);mev(dto,'mouseup',dx,dy);
          return'dragged '+desc(t.el)+' to '+desc(dst)+(src?'':' (pointer events only: no draggable element)');
        case'rclick':t=need(a);['pointerdown','mousedown','pointerup','mouseup','contextmenu'].forEach(function(e){mev(t.to,e,t.x,t.y,{button:2,buttons:/down/.test(e)?2:0})});return'right-clicked '+desc(t.el);
        case'hover':t=need(a);['pointerover','mouseover','pointerenter','mouseenter','pointermove','mousemove'].forEach(function(e){mev(t.to,e,t.x,t.y)});
          var h=hov(t.to);return'hovered '+desc(t.el)+(h.n?' ('+h.n+' :hover rules':' (no :hover styles found')+(h.bad?'; '+h.bad+' stylesheets from other sites unreadable, --os if nothing shows)':')');
        case'type':return sub(a,edit(a));
        case'fill':return sub(a,a.fields?form(a.fields):edit(a));
        case'check':return tick(need(a),a.text!=='false');
        case'key':return key(a);
        case'select':return pick(a);
        case'scroll':return scroll(a);
        case'upload':return upload(a);
        case'drop':return dropOn(a);
        case'dialog':var dp=a.text==null?'accept':String(a.text);try{mcall('policy',[dp])}catch(e){throw new Error('dialogs cannot be answered on this page until it is reloaded')}return'next dialog: '+(dp==='accept'||dp==='dismiss'?dp:'answer '+JSON.stringify(dp));
        default:throw new Error('unknown action '+a.action)}}
    // --submit: Enter in the field just edited (the last of a form; the focused one without a target).
    function sub(a,r){if(!a.submit)return r;var s=typeof a.submit==='string';
      return r+'; '+key({key:'Enter',ref:s?a.submit:a.ref,x:s?null:a.x,y:s?null:a.y})}
    function pickEl(a){var e=a.ref?get(a.ref):a.selector?document.querySelector(a.selector):deep(a.x,a.y);
      if(!e)throw new Error(a.selector?'no element matches '+a.selector:'no element at '+a.x+','+a.y);return e}
    // The selector is built in the page's world (main.js), which the recorder shares.
    function loc(a){var e=pickEl(a);if(e.getRootNode()!==document)throw new Error(desc(e)+' is inside a shadow root, which --sel cannot reach; use its ref');
      var k='l'+Date.now();e.setAttribute('data-smcp-el',k);var s;
      try{s=mcall('loc',[k])}catch(x){e.removeAttribute('data-smcp-el');if(x.message==='NOMAIN')throw new Error('this page was loaded before the Safari CLI Bridge extension; reload it');throw x}
      if(!s)throw new Error('no unique selector found for '+desc(e));return"--sel '"+s.replace(/'/g,"'\\''")+"'  "+desc(e)}
    function storage(a){if(a.load){var c=0,put=function(st,o){for(var k in o){st.setItem(k,o[k]);c++}};put(localStorage,a.load.local||{});put(sessionStorage,a.load.session||{});return'loaded '+c+' storage keys'}
      var st,area=a.area==='session'?'session':'local';try{st=area==='session'?sessionStorage:localStorage}catch(e){throw new Error(area+'Storage is not available on this page')}
      var keys=[];for(var i=0;i<st.length;i++){var k=st.key(i);if(k.indexOf('__smcp_')!==0)keys.push(k)}keys.sort();
      if(a.clear){keys.forEach(function(k){st.removeItem(k)});return'cleared '+keys.length+' '+area+'Storage key'+(keys.length===1?'':'s')}
      if(a.del!=null){if(st.getItem(a.del)==null)throw new Error('no '+area+'Storage key '+JSON.stringify(a.del));st.removeItem(a.del);return'deleted '+JSON.stringify(a.del)}
      if(a.key!=null&&a.value!=null){st.setItem(a.key,a.value);return'set '+JSON.stringify(a.key)+' ('+a.value.length+' chars)'}
      if(a.key!=null){var v=st.getItem(a.key);if(v==null)throw new Error('no '+area+'Storage key '+JSON.stringify(a.key)+(keys.length?'; keys: '+keys.slice(0,20).join(', '):''));
        v=nox(v);var m=a.max_chars==null?6000:a.max_chars;return m>0&&v.length>m?v.slice(0,m)+'\n\u001e… '+(v.length-m)+' more chars (--max 0 for all)':v}
      if(!keys.length)return'(no '+area+'Storage keys on '+location.host+')';
      return keys.map(function(k){return nox(k+' = '+clip(st.getItem(k),120))}).join('\n')+'\n\u001e'+keys.length+' '+area+'Storage key'+(keys.length===1?'':'s')+' on '+location.host}
    // Without the extension: the page's own cookies (no HttpOnly, no domain or expiry). Same reply as the extension's op.
    function cookies(a){var all=document.cookie?document.cookie.split(/;\s*/).map(function(p){var i=p.indexOf('=');return{name:i<0?'':p.slice(0,i),value:i<0?p:p.slice(i+1)}}):[];
      var gone='=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/',hs=location.hostname.split('.');
      var kill=function(n){document.cookie=n+gone;for(var i=0;i<hs.length-1;i++)document.cookie=n+gone+'; domain=.'+hs.slice(i).join('.')};
      if(a.act==='load'){var n=0;(a.list||[]).forEach(function(c){if(c.httpOnly)return;document.cookie=c.name+'='+c.value+'; path='+(c.path||'/')+(c.exp?'; expires='+new Date(c.exp*1000).toUTCString():'')+(c.domain&&c.domain[0]==='.'?'; domain='+c.domain:'')+(c.secure?'; secure':'');n++});return JSON.stringify({ok:n})}
      if(a.act==='set'){document.cookie=a.name+'='+a.value+'; path=/';all=[{name:a.name,value:a.value}];return JSON.stringify({ok:document.cookie.split(/;\s*/).indexOf(a.name+'='+a.value)>=0?all:[]})}
      if(a.name)all=all.filter(function(c){return c.name===a.name});
      if(a.act==='del'||a.act==='clear')all.forEach(function(c){kill(c.name)});
      return JSON.stringify({ok:all})}
    function record(a){try{return mcall(a.stop?'recStop':'recStart',[])}catch(x){if(x.message==='NOMAIN')throw new Error('recording needs the page to be loaded with the Safari CLI Bridge extension on; reload it');throw x}}
    // A box drawn around the element in the user's view, gone after a few seconds.
    function light(a){var H=S.hls||(S.hls=[]);
      if(a.hide){var k=H.length;H.slice().forEach(function(x){x()});return k?'removed '+k+' highlight'+(k>1?'s':''):'no highlights'}
      var e=pickEl(a),host=document.createElement('div');host.setAttribute('data-smcp-hl','');
      host.style.cssText='all:initial;position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none';
      var sh=host.attachShadow({mode:'closed'}),b=document.createElement('div');sh.appendChild(b);
      b.style.cssText='position:fixed;box-sizing:border-box;border:3px solid #ff2d55;border-radius:5px;box-shadow:0 0 0 4px rgba(255,45,85,.25);background:rgba(255,45,85,.07);pointer-events:none';
      (document.body||document.documentElement).appendChild(host);
      var r0=e.getBoundingClientRect();if(r0.top<0||r0.bottom>innerHeight)e.scrollIntoView({block:'center'});
      var pos=function(){var r=e.getBoundingClientRect();b.style.left=(r.left-4)+'px';b.style.top=(r.top-4)+'px';b.style.width=(r.width+8)+'px';b.style.height=(r.height+8)+'px'};
      var secs=a.secs==null?5:+a.secs,iv,to,x=function(){clearInterval(iv);clearTimeout(to);host.remove();var i=H.indexOf(x);if(i>=0)H.splice(i,1)};
      pos();iv=setInterval(function(){if(!e.isConnected)x();else pos()},100);if(secs>0)to=setTimeout(x,secs*1000);H.push(x);
      return'highlighted '+desc(e)+(secs>0?' for '+secs+' s':' until highlight --hide')}
    // For js with an element: tag it so code in either world can find it.
    function mark(a){var e=a.ref?get(a.ref):a.selector?document.querySelector(a.selector):deep(a.x,a.y);
      if(!e)throw new Error(a.selector?'no element matches '+a.selector:'no element at '+a.x+','+a.y);e.setAttribute('data-smcp-el',a.slot);return'ok'}
    function geom(a){var t=target(a),g={iw:innerWidth,ih:innerHeight};
      try{mcall('popTake')}catch(e){}
      if(t){g.x=t.x;g.y=t.y;g.d=desc(t.el);g.p=popOf(t.to||t.el);var ae=document.activeElement;if(ae&&ae!==document.body&&inside(t.el,ae))g.fo=1;if(t.r)g.r=[t.r.left,t.r.top,t.r.width,t.r.height];
        // For real input: what a click at the centre would hit, when that is not the target.
        if(a.ref){var h=deep(t.x,t.y);if(h&&!inside(t.el,h)&&!inside(h,t.el))g.cover=desc(h)}}
      // Without a target: is there a field (or a frame, which may hold one) to type into?
      else{var f=document.activeElement;if(f&&(/^(INPUT|TEXTAREA|IFRAME)$/.test(f.tagName)||f.isContentEditable))g.ed=1}return g}

    function routes(a){try{return mcall('setRoutes',[a.list==null?null:a.list])}
      catch(e){if(e.message==='NOMAIN')throw new Error('this page was loaded before the Safari CLI Bridge extension; reload it, then route again');throw e}}
    // The main-world part (main.js): reached through synchronous DOM events from the extension's
    // isolated world, or directly when the agent runs in the page itself (frames reached by jsFrame).
    function mcall(op,args){var M=window.__smcpM;if(M){M.arm();return M[op].apply(null,args||[])}
      var r=null,h=function(e){r=e.detail};document.addEventListener('__smcp_r',h);
      document.dispatchEvent(new CustomEvent('__smcp_q',{detail:JSON.stringify({op:op,a:args||[]})}));document.removeEventListener('__smcp_r',h);
      if(r==null)throw new Error('NOMAIN');r=JSON.parse(r);if(r.e)throw new Error(r.e);return r.v}
    function logs(a){try{return mcall('logs',[a])}catch(e){if(e.message==='NOMAIN')return'(this page was loaded before the Safari CLI Bridge extension; reload it to capture logs)';throw e}}
    S.mrun=function(id,code){try{return mcall('run',[id,code])}catch(e){return'nomain'}};
    function ser(v){if(v===undefined)return'undefined';if(v instanceof Element)return desc(v);if(typeof v==='function')return String(v).slice(0,200);
      try{var j=JSON.stringify(v,function(k,x){return x instanceof Element?desc(x):typeof x==='bigint'?String(x):x});return j===undefined?String(v):j}catch(e){return String(v)}}
    addEventListener('beforeunload',function(){S.bye=Date.now()});addEventListener('pageshow',function(){S.bye=0});
    S.slot=function(id){var s=S.slots[id]={d:0};return{done:function(v){s.d=1;s.v=ser(v)},fail:function(e){s.d=1;s.e=String(e)}}};
    S.take=function(id){var s=S.slots[id];if(!s){try{return mcall('take',[id])}catch(e){return'{"x":1}'}}if(!s.d)return'{"p":1}';delete S.slots[id];return JSON.stringify(s.e?{e:s.e}:{v:s.v})};
    S.call=function(a){if(a.h!==S.h)return JSON.stringify({m:S.h||''});
      // o: the origin this op is only valid on (safari state), checked in the step that acts.
      if(a.o&&location.origin!==a.o)return JSON.stringify({e:'the tab is on '+location.origin+', not '+a.o});
      // u0: the address before the call, so a history.pushState route change counts as a change.
      // rt: the route copy the daemon stands behind for this tab; main.js drops any other before the op runs.
      var u0=location.href,rt;if(typeof a.rt==='string')try{rt=mcall('rchk',[a.rt])}catch(e){}
      try{var v=a.op==='read'?read(a):a.op==='table'?table(a):a.op==='act'?act(a):/^ax(Info|Start|End)$/.test(a.op)?ax(a):a.op==='geom'?geom(a):a.op==='mark'?mark(a):a.op==='route'?routes(a):a.op==='locator'?loc(a):a.op==='storage'?storage(a):a.op==='cookies'?cookies(a):a.op==='record'?record(a):a.op==='highlight'?light(a):a.op==='logs'?logs(a):a.op==='has'?has(a):a.op==='delta'?delta():a.op==='pend'?pend():a.op==='pops'?mcall('popTake'):null,o={v:v,u:location.href,u0:u0,r:document.readyState},d;if(a.o)o.oo=1;try{d=mcall('dlgTake')}catch(e){}if(d&&d.length)o.d=d;if(typeof rt==='string')o.rt=rt;return JSON.stringify(o)}
      catch(e){return JSON.stringify({e:String(e&&e.message||e)})}};
    })()
    """#
}
