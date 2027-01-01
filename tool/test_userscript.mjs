// Run with node --test tool/test_userscript.mjs. No network or third-party code.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {test} from 'node:test';

const runtime = readFileSync(new URL('../assets/userscript.js', import.meta.url), 'utf8');
const fixture = 'https://example.org/read';
for (const host of ['apple', 'android', 'windows']) {
  test(host + ' storage, menu, style, network and origin checks', async () => {
    const calls = [];
    function reply(raw) {
      const request = JSON.parse(raw);
      calls.push(request);
      return JSON.stringify({ok:true, id:request.id,
        value: request.type==='http' ? {status:200, responseText:'{"message":"translated"}'} : null});
    }
    const replies = [];
    const context = {
      window:null, location:new URL(fixture), top:null,
      document:{createElement:()=>({}),head:{appendChild:el=>context.style=el}},
      webkit:{messageHandlers:{multiNest:{postMessage:reply}}},
      flutter_inappwebview:{callHandler:(_,raw)=>reply(raw)},
      multiNest:{
        addEventListener:(_,fn)=>replies.push(fn),
        postMessage:raw=>replies.forEach(fn=>fn({data:reply(raw)}))
      },
      setTimeout,clearTimeout,
    };
    context.window=context.top=context;
    const options = {
      ticket:'unique', script:{id:'demo'}, values:{before:11},host,
      href:fixture, origin:'https://example.org',
      grants:['GM.setValue','GM_getValue','GM_registerMenuCommand','GM_addStyle','GM.xmlHttpRequest']
    };
    const script = [
      'window.before=GM_getValue("before");',
      'window.missing=typeof GM_deleteValue;',
      'GM_addStyle("body{color:red}");',
      'GM_registerMenuCommand("Translate",()=>window.called=true);',
      'window.done=GM.setValue("hello",42).then(()=>GM.xmlHttpRequest({url:"https://example.org",responseType:"json"}));',
    ].join('\n');
    const source = runtime.replace('/*CONFIG*/',JSON.stringify(options)).replace('/*SOURCE*/',script);
    assert.equal(runInNewContext(source, context),true);
    assert.equal((await context.done).response.message,'translated');
    assert.equal(context.before,11);
    assert.equal(context.missing,'undefined');
    assert.equal(context.style.textContent,'body{color:red}');
    assert.equal(calls.find(c=>c.type==='store').data.hello,42);
    const [menuId] = calls.find(c=>c.type==='menu').data[0];
    context.__mn_demo(menuId);
    assert.equal(context.called,true);
    context.location=new URL('https://elsewhere.example.org/read');
    assert.equal(runInNewContext(source,context),false);
    assert.equal(calls.length,3);
  });
}
