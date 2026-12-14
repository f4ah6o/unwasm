// From repo root: node tools/perf_compare/run.mjs [baseline git revision]
import {execFileSync} from 'node:child_process'
import {mkdtempSync, mkdirSync, readFileSync, writeFileSync, readdirSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
const tmp=mkdtempSync(tmpdir()+'/perf-'), base=tmp+'/base'
function run(cwd,cmd,args,input){return execFileSync(cmd,args,{cwd,input,stdio:['pipe','pipe','inherit']})}
// (i32) -> i32; count down n, accumulating a checksum in local 1.
const workloads={arith:[32,1,65,17,108,32,0,115],branch:[32,0,65,1,113,4,127,32,1,32,0,106,5,32,1,32,0,115,11],memory:[65,0,32,1,32,0,106,54,2,0,65,0,40,2,0],call:[32,1,16,1,32,0,115]}
function binary(name){
  const section=(id,...data)=>[id,data.length,...data]
  // Observe the final store as well as the loop accumulator. If they differ,
  // trap instead of reporting a misleading speedup from a lost write.
  const check=name==='memory' ? [65,0,40,2,0,32,1,71,4,64,0,11] : []
  const helper=name==='call', body=[1,1,127,3,64,...workloads[name],33,1,32,0,65,1,107,34,0,13,0,11,...check,32,1,11]
  return Buffer.from([0,97,115,109,1,0,0,0,...section(1,1,96,1,127,1,127),...section(3,...(helper?[2,0,0]:[1,0])),...section(5,1,0,1),...section(7,1,1,102,0,0),...section(10,helper?2:1,body.length,...body,...(helper?[7,0,32,0,65,17,108,11]:[]))])
}
function build(root,input,out){
  run(root,'moon',['run','cmd/main','--target','native','--',input,out,'test/perf'])
  mkdirSync(out+'/runner')
  writeFileSync(out+'/runner/moon.pkg','import { "test/perf/boot" }\noptions(link: { "wasm": { "exports": ["f:f"] } })\n')
  writeFileSync(out+'/runner/run.mbt','let m : @boot.Module = @boot.Module::new()\npub fn f(n : Int) -> Int { m.f(n) }\n')
  run(out,'moon',['build','--target','wasm','--release','runner'])
  const path=readdirSync(out,{recursive:true}).find(p=>p.endsWith('/runner.wasm'))
  return readFileSync(out+'/'+path)
}
function measure(bytes){
  const mod=new WebAssembly.Module(bytes), start=[],times=[]
  let f
  for(let i=0;i<35;i++){
    const t=performance.now(); f=new WebAssembly.Instance(mod,{}).exports.f
    if(i>=5) start.push(performance.now()-t)
  }
  return {bytes:bytes.length,start,times,f}
}
function median(a){a.sort((x,y)=>x-y);return (a[14]+a[15])/2}
try{
  mkdirSync(base)
  const rev=run('.','git',['rev-parse',process.argv[2]??'HEAD']).toString().trim()
  console.log(process.version,rev)
  run(base,'tar',['-x'],run('.','git',['archive',rev]))
  for(const name in workloads){
    const input=tmp+'/'+name+'.wasm', bytes=binary(name)
    writeFileSync(input,bytes)
    const cases=[bytes,build(base,input,tmp+'/'+name+'old'),build('.',input,tmp+'/'+name+'new')].map(measure)
    for(let i=0;i<45;i++){
      const results=cases.map((_,j)=>{
        const c=cases[(i+j)%3], t=performance.now(), v=c.f(1000000+i)
        if(i>=15)c.times.push(performance.now()-t)
        return v
      })
      if(new Set(results).size!==1)throw Error(name+': '+results)
    }
    const ref=median(cases[0].times)
    cases.forEach((c,i)=>console.log(name,['original','baseline','current'][i],{bytes:c.bytes,instantiate_ms:median(c.start),run_ms:median(c.times),ratio:median(c.times)/ref}))
  }
}finally{if(tmp.startsWith(tmpdir()+'/perf-'))rmSync(tmp,{recursive:true})}
