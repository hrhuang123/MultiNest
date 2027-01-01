// Filled in by ScriptSession for a single account and main document.
(function (config) {
  if (window !== top || location.origin !== config.origin ||
      location.href.split('#')[0] !== config.href.split('#')[0]) return false;
  const pending = new Map(), changes = new Map(), menu = new Map();
  let seq = 0;
  const key = '__mn_' + config.script.id;
  if (window[key]) return true;
  const transport = window.multiNest;
  if (config.host === 'android' && transport) {
    transport.addEventListener('message', event => {
      const result = JSON.parse(event.data);
      pending.get(result.id)?.(result);
    });
  }
  async function send(type, data) {
    const id = config.ticket + (++seq);
    const raw = JSON.stringify({id, type, ticket:config.ticket, data});
    let result;
    if (config.host === 'apple') {
      result = JSON.parse(await window.webkit.messageHandlers.multiNest.postMessage(raw));
    } else if (config.host === 'windows') {
      result = JSON.parse(await window.flutter_inappwebview.callHandler('multiNest', raw));
    } else {
      result = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => { pending.delete(id); reject(Error('Timeout')); }, 55000);
        pending.set(id, value => { clearTimeout(timer); pending.delete(id); resolve(value); });
        transport.postMessage(raw);
      });
    }
    if (!result.ok) throw Error('MultiNest: request not available');
    return result.value;
  }
  const values = Object.assign(Object.create(null), config.values);
  function persist(k, old) {
    for (const [name, fn] of changes.values()) if (k === name) fn(k, old, values[k], false);
    return send('store', values);
  }
  function setValue(k,v) { const old = values[k]; values[k]=v; return persist(k,old); }
  function deleteValue(k) { const old=values[k]; delete values[k]; return persist(k,old); }
  function addElement(parent, tag, props) {
    if (typeof parent === 'string') { props=tag; tag=parent; parent=document.head || document.documentElement; }
    const el = document.createElement(tag);
    for (const [k,v] of Object.entries(props||{})) {
      if (k==='textContent') el.textContent=v;
      else el.setAttribute(k,v);
    }
    parent.appendChild(el);
    return el;
  }
  function addStyle(css) { return addElement('style', {textContent:css}); }
  function updateMenu() {
    send('menu', Array.from(menu, ([id, item]) => [id,item.name])).catch(()=>{});
  }
  function registerMenuCommand(name,fn) {
    const id=++seq;
    menu.set(id,{name,fn}); updateMenu(); return id;
  }
  function unregisterMenuCommand(id) { menu.delete(id); updateMenu(); }
  function xmlHttpRequest(o) {
    let aborted=false;
    const promise=send('http',{url:String(o.url),method:o.method||'GET',headers:o.headers||{},responseType:o.responseType,
      data:o.data == null ? null : String(o.data)}).then(r => {
      if (aborted) return;
      r.readyState=4;
      if (r.base64 !== undefined) {
        const bytes = Uint8Array.from(atob(r.base64), c => c.charCodeAt(0));
        r.response = o.responseType === 'blob' ? new Blob([bytes], {type:r.mime}) : bytes.buffer;
        delete r.base64;
      } else if (o.responseType === 'stream' && typeof ReadableStream === 'function') {
        r.response = new Response(r.responseText).body;
        o.onloadstart?.(r);
      } else {
        r.response=o.responseType === 'json' ? JSON.parse(r.responseText) : r.responseText;
      }
      o.onreadystatechange?.(r); o.onload?.(r); o.onloadend?.(r);
      return r;
    }).catch(err => {
      if (!aborted) { const r={status:0,statusText:err.message,readyState:4}; o.onerror?.(r); o.onloadend?.(r); }
      throw err;
    });
    promise.abort=()=>{aborted=true; o.onabort?.();};
    promise.catch(()=>{});
    return promise;
  }
  const api={
    info:{scriptHandler:'MultiNest',version:'1.3.0',script:config.script,scriptMetaStr:config.header},
    getValue:(k,d)=> Object.hasOwn(values,k) ? values[k] : d,
    setValue, deleteValue, listValues:()=>Object.keys(values),
    addValueChangeListener:(name,fn)=>{const id=++seq; changes.set(id,[name,fn]);return id;},
    removeValueChangeListener:id=>changes.delete(id),
    addElement,addStyle,xmlHttpRequest,registerMenuCommand,unregisterMenuCommand,
    openInTab:url=>{const dest=new URL(url,location.href); if(dest.protocol==='https:')return window.open(dest.href,'_blank','noopener');}
  };
  const GM={info:api.info}, args={GM,GM_info:api.info};
  for (const name of Object.keys(api)) {
    if (name==='info') continue;
    const classic=name==='xmlHttpRequest'?'GM_xmlhttpRequest':'GM_'+name;
    if(config.grants.includes(classic)) args[classic]=api[name];
    if(config.grants.includes('GM.'+name)) {
      GM[name]=['xmlHttpRequest','addValueChangeListener','removeValueChangeListener'].includes(name)
        ? api[name] : async (...args)=>api[name](...args);
    }
  }
  Object.defineProperty(window,key,{value:(id)=>{menu.get(id)?.fn();return true;}});
  try {
    (function ({GM,GM_info,GM_getValue,GM_setValue,GM_listValues,GM_deleteValue,
      GM_addValueChangeListener,GM_removeValueChangeListener,GM_addElement,GM_addStyle,
      GM_xmlhttpRequest,GM_registerMenuCommand,GM_unregisterMenuCommand,GM_openInTab}) {
      /*SOURCE*/
    }).call(window,args);
    return true;
  } catch (_) { return false; }
})(/*CONFIG*/)
