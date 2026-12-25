// Only trusted runtime code enters the worker. Model output is data in a virtual WASI filesystem.
function sandbox() {
  async function unpack(encoded) {
    const bytes = Uint8Array.from(atob(encoded), c => c.charCodeAt(0));
    const stream = new ReadableStream({start(c) { c.enqueue(bytes); c.close(); }}).pipeThrough(new DecompressionStream('gzip'));
    return new Uint8Array(await new Response(stream).arrayBuffer());
  }
  self.onmessage = async ({data}) => {
    const {runtime, python, language, plan, code, deep, seed} = data;
    const fail = message => { throw new Error(message); };
    let checks = false;
    const invalid = message => { checks = true; fail(message); };
    try {
      const module = await WebAssembly.compile(await unpack(runtime.binary));
      const library = python && await unpack(runtime.library);
      const now = new Date();
      const timestamps = {access:now, change:now, modification:now};
      // Compile once per solution/reference. Only the linked program enters the test VM.
      let linker, sysroot;
      async function compileProgram(source, reference) {
        if (!reference) postMessage({stage:'compile'});
        linker ??= await WebAssembly.compile(await unpack(runtime.linker));
        sysroot ??= await unpack(runtime.sysroot);
        const cpp = language === 'cpp';
        const path = cpp ? '/solution.cpp' : '/solution.c';
        const fs = {};
        for (const [name,[offset,size]] of Object.entries(runtime.index)) {
          fs[name]={path:name,timestamps,mode:'binary',content:sysroot.subarray(offset,offset+size)};
        }
        // libc++ has no GNU umbrella header. Supply a portable subset for interview tasks.
        if (cpp) {
          const header='/sys/include/c++/v1/bits/stdc++.h';
          const names='algorithm array bitset cctype climits cmath cstdint cstdio cstdlib cstring deque functional iomanip iostream iterator limits list map memory numeric queue set sstream stack string tuple unordered_map unordered_set utility vector';
          fs[header]={path:header,timestamps,mode:'string',content:names.split(' ').map(n=>'#include <'+n+'>\n').join('')};
        }
        fs[path]={path,timestamps,mode:'string',content:(reference?'#define _seed '+seed+'u\n':'')+source+'\n'};
        function tool(binary,args,output) {
          let diagnostic='';
          const log=s=>{if(diagnostic.length<2048) diagnostic+=s;};
          const wasi=new WASI({args,fs,stdin:()=>null,stdout:log,stderr:log});
          const instance=new WebAssembly.Instance(binary,wasi.getImportObject());
          const result=wasi.start({module:binary,instance});
          const file=result.fs[output];
          if(result.exitCode || !file?.content.length)
            fail(args[0]+': '+(diagnostic.trim().slice(0,340)||'exit '+result.exitCode));
          fs[output]=file;
          return file.content;
        }
        tool(module,['clang','-cc1','-triple','wasm32-unknown-wasi','-x',cpp?'c++':'c',
          cpp?'-std=c++17':'-std=c11','-emit-obj','-disable-free','-isysroot','/sys',
          ...(cpp?['-internal-isystem','/sys/include/c++/v1']:[]),
          '-internal-isystem','/sys/include','-internal-isystem','/sys/lib/clang/8.0.1/include',
          '-ferror-limit','3','-O0','-o','/program.o',path],'/program.o');
        const wasm=tool(linker,['wasm-ld','--no-threads','--max-memory=134217728','-z','stack-size=4194304',
          '-L/sys/lib/wasm32-wasi','/sys/lib/wasm32-wasi/crt1.o','/program.o',
          ...(cpp?['-lc++','-lc++abi']:[]),'-lc','/sys/lib/clang/8.0.1/lib/wasi/libclang_rt.builtins-wasm32.a',
          '-o','/program.wasm'],'/program.wasm');
        return WebAssembly.compile(wasm);
      }
      if (typeof plan.adapter!=='string') invalid('Missing adapter');
      const compiled = language ? await compileProgram(code+'\n'+plan.adapter,false) : null;
      function run(source, input, executable=compiled) {
        let output = '', error = '';
        let stdin = input.endsWith('\n') ? input : input + '\n';
        const encoder = new TextEncoder();
        const literal = JSON.stringify(input);
        const prelude = python ? '_case_input='+literal+'\n_seed='+seed : 'var _case_input='+literal+', _seed='+seed+';';
        // Preserve Python future imports and JS strict mode by adding globals in a separate loader.
        const program = executable ? null : python
          ? prelude+'\nexec(compile('+JSON.stringify(source)+', "solution.py", "exec"))'
          : (source.startsWith('"use strict"') ? '"use strict";\n' : '') + prelude+'\n'+source;
        const fs = executable ? {} : {'/main':{path:'/main',timestamps,mode:'string',content:program}};
        if (library) {
          const path = '/usr/local/lib/python311.zip';
          fs[path] = {path,timestamps,mode:'binary',content:library.slice()};
        }
        const wasi = new WASI({
          args:executable?['program']:[python?'python':'quickjs','/main'], fs, env:{PYTHONDONTWRITEBYTECODE:'1'},
          stdin: size => {
            if (!stdin || !size) return null;
            const {read} = encoder.encodeInto(stdin, new Uint8Array(Math.min(size, stdin.length * 3)));
            if (!read) fail('Invalid input encoding');
            const chunk = stdin.slice(0,read);
            stdin = stdin.slice(read);
            return chunk;
          },
          stdout: s => { if ((output+=s).length>65536) fail('Output limit'); },
          stderr: s => { if ((error+=s).length>4096) fail('Error limit'); }
        });
        const binary = executable || module;
        const instance = new WebAssembly.Instance(binary,wasi.getImportObject());
        const {exitCode} = wasi.start({module:binary,instance});
        if (exitCode || error.trim()) fail(error.slice(-350) || 'Runtime error '+exitCode);
        if (!output.length) fail('Program produced no stdout');
        return output.trim();
      }
      // For a single boolean Solution method, test the return value directly.
      // Never accept repeated stdout by dropping lines from a program's output.
      const methods = python && /^class Solution\s*:/m.test(code)
        ? [...code.matchAll(/^    def ([a-zA-Z]\w*)\s*\(self,\s*([^()\n]+)\)\s*->\s*bool\s*:/gm)] : [];
      const method = methods.length === 1 && methods[0][2].split(',').every(
        param => /^\s*\w+\s*:\s*(str|int|bool)\s*$/.test(param)) ? methods[0] : null;
      const seen = new Map();
      let passed = 0;
      function canonical(s) {
        // Avoid rounding large integer outputs through JS Number.
        if (/\d{16}/.test(s)) return s.trim();
        try {
          return JSON.stringify(JSON.parse(s), (_,v) => v && typeof v==='object' && !Array.isArray(v)
            ? Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])) : v);
        } catch { return s.trim(); }
      }
      function check(stage, cases, minimum) {
        if (!Array.isArray(cases) || cases.length<minimum || cases.length>64)
          invalid(stage + ': provide ' + minimum + ' to 64 cases');
        const distinct = new Set();
        for (const [index,item] of cases.entries()) {
          const pair = Array.isArray(item) && item.length===2 ? {input:item[0],expected:item[1]} : item;
          const label = stage + ' #' + (index+1);
          if (!pair || typeof pair !== 'object') invalid(label + ': need an input/expected pair');
          const args = Object.hasOwn(pair,'input') ? pair.input : pair.args;
          const value = Object.hasOwn(pair,'expected') ? pair.expected : pair.output;
          if (args === undefined || value === undefined) invalid(label + ': missing input or expected');
          // Keep native JSON values including false, zero, null and empty arrays.
          const input = typeof args === 'string' ? args : JSON.stringify(args);
          const expected = typeof value === 'string' ? value : JSON.stringify(value);
          if (input.length>16384) invalid(label + ': use a smaller input');
          const key = input.replace(/\r?\n$/, '');
          distinct.add(key);
          if (seen.has(key)) {
            if (seen.get(key) !== canonical(expected)) invalid('Conflicting expectations for the same input');
            continue;
          }
          seen.set(key,canonical(expected));
          postMessage({stage,passed});
          let adapter = plan.adapter;
          let values = args;
          if (method && typeof args === 'string') {
            try { values = JSON.parse(args); } catch {}
          }
          const direct = method && Array.isArray(values) && values.length===method[2].split(',').length
            && /^(true|false)$/i.test(expected);
          if (direct) {
            adapter = 'import json\nprint(json.dumps(Solution().'+method[1]+'(*json.loads(_case_input))))';
          }
          const actual = run(code+'\n'+adapter,input);
          if (/^(true|false)$/i.test(expected) && /^(true|false)(\s*\n\s*(true|false))+$/i.test(actual)) {
            const detail = 'Multiple boolean outputs: '+JSON.stringify(actual.slice(0,100))+' for '+input.slice(0,120);
            if (!direct && plan.adapter) invalid(detail+'. Call the function once and print one result.');
            fail(detail+'. Remove extra prints or example calls from the solution.');
          }
          const boolean = /^(true|false)$/i.test(expected) && actual.toLowerCase() === expected.toLowerCase();
          const jsonString = typeof value==='string' && actual===JSON.stringify(expected);
          if (!boolean && !jsonString && canonical(actual)!==canonical(expected))
            fail((stage+' #'+(index+1)+' · Input '+input+' expected '+JSON.stringify(value)+' got '+JSON.stringify(actual)).slice(0,350));
          passed++;
        }
        if (distinct.size<minimum) invalid('Duplicate '+stage+' cases');
      }
      check('samples',plan.samples,1);
      check('edges',plan.edges,2);
      if (passed<3) invalid('Need 3 different inputs');
      if (deep) {
        checks = true;
        postMessage({stage:'oracle',passed});
        if (!plan.oracle) fail('Missing reference implementation');
        const before = passed;
        const oracle = language ? await compileProgram(plan.oracle,true) : null;
        const generated = JSON.parse(run(plan.oracle,'',oracle));
        checks = false;
        check('random',generated,12);
        if (passed===before) invalid('No new random inputs');
      }
      postMessage({done:true,passed});
    } catch (e) { postMessage({done:true,checks,error:String(e.message || e).slice(0,400)}); }
  };
}

window.state = {stage:'ready'};
window.start = function({answer, deep, required, previous, solution}) {
  const fail = error => window.state={done:true,error};
  answer = answer.replace(/\r\n/g, '\n');
  const text = solution || answer.split('<checks>')[0].trim();
  const invalid = error => window.state={done:true,error,solution:text};
  const blocks = [...text.matchAll(/^```([^\n]*)\n([\s\S]*?)^```[ \t]*$/gm)];
  if (!required && !blocks.length && !answer.includes('<checks>') && !/(```|~~~|^\s*(?:def |class \w+[:(]|function \w+\s*\(|#include|public class|console\.log\(|print\())/m.test(text)) {
    window.state={done:true,answer:text,passed:0};
    return;
  }
  if (blocks.length!==1 || text.split('```').length!==3 || !blocks[0][2].trim()) return fail('Return one complete fenced solution');
  const lang=blocks[0][1].trim().toLowerCase(), python=/^(py|python3?)$/.test(lang);
  const language = /^(c|c11)$/.test(lang) ? 'c' : /^(cpp|c\+\+|cxx)(17)?$/.test(lang) ? 'cpp' : null;
  if (!python && !language && !/^(javascript|js)$/.test(lang)) return fail('unsupported');
  let plan;
  try {
    const checks = answer.match(/<checks>([\s\S]*?)<\/checks>/i)?.[1] || (solution ? answer : '');
    plan=JSON.parse(previous || checks.trim().replace(/^\x60{3}json\s*|\s*\x60{3}$/gi,''));
  } catch { return invalid('Missing or malformed checks JSON'); }
  if (!plan || typeof plan !== 'object') return invalid('Invalid test plan');
  window.state={stage:'loading'};
  const script=document.createElement('script');
  script.src=language?'clang.js':python?'python.js':'javascript.js';
  script.onerror=()=>fail('runtime');
  script.onload=()=>{
    const url=URL.createObjectURL(new Blob([window.wasiSource,'\n('+sandbox.toString()+')();'],{type:'text/javascript'}));
    const worker=new Worker(url);
    const stop=()=>{clearTimeout(timer);worker.terminate();URL.revokeObjectURL(url);};
    const timer=setTimeout(()=>{stop();fail('timeout');},language?(deep?35000:20000):(deep?18000:10000));
    worker.onerror=()=>{stop();fail('runtime');};
    worker.onmessage=({data})=>{
      if(data.done) {
        stop();
        if(!data.error) data.answer=text;
        else if(data.checks) data.solution=text;
        else if(data.error.includes(' · Input ')) data.previous=JSON.stringify(plan);
      }
      window.state=data;
    };
    worker.postMessage({runtime:window.runtime,python,language,code:blocks[0][2],plan,deep,seed:crypto.getRandomValues(new Uint32Array(1))[0]});
  };
  document.head.append(script);
};
