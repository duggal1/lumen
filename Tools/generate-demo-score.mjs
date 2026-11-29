// Reproduce the two original, offline instrumental audio assets.
// Run: node Tools/generate-demo-score.mjs
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";
function compose(style){
  const sr=24000,bpm=style===0?112:120,beat=60/bpm,bar=beat*4,seconds=12*bar,N=Math.round(seconds*sr),L=new Float32Array(N),R=new Float32Array(N);
  const chords=style===0?[[50,57,61,64,69],[47,54,57,62,66],[43,50,54,59,62],[45,52,57,61,64]]:[[48,55,59,62,64],[45,52,55,59,60],[41,48,52,55,57],[43,50,55,57,62]];
  let seed=style+91023,random=()=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/4294967296*2-1},tau=2*Math.PI,hz=m=>440*Math.pow(2,(m-69)/12);
  function note(start,duration,midi,amp,pan,kind){
    const f=hz(midi),len=Math.min(N-Math.floor(start*sr),Math.floor(duration*sr)),offset=Math.floor(start*sr),a=Math.sqrt((1-pan)/2),b=Math.sqrt((1+pan)/2);
    if(len<=0)return;
    const phase=random()*Math.PI,detune=random()*0.002;
    for(let j=0;j<len;j++){const t=j/sr,u=t/duration;let s=0,e=0;const p=tau*f*t+phase;
      if(kind==="pad"){e=Math.min(1,t/0.35)*Math.min(1,(duration-t)/0.42);s=.52*Math.sin(p)+.23*Math.sin(p*2+.28*Math.sin(tau*.25*t))+.10*Math.sin(p*3)+.13*Math.sin(p*(1.003+detune));}
      else if(kind==="pluck"){e=Math.min(1,t/.009)*Math.exp(-t*6)*Math.min(1,(duration-t)/.07);s=.68*Math.sin(p+.32*Math.exp(-t*12)*Math.sin(2*p))+.22*Math.sin(p*2)+.10*Math.sin(p*3);}
      else if(kind==="bass"){e=Math.min(1,t/.016)*Math.min(1,(duration-t)/.08);s=.8*Math.sin(p)+.2*Math.sin(2*p);}
      else{e=Math.min(1,t/.13)*Math.min(1,(duration-t)/.24);s=.53*Math.sin(p)+.24*Math.sin(2*p)+.12*Math.sin(3*p)+.06*Math.sin(4*p);}
      const v=s*e*amp; L[offset+j]+=v*a;R[offset+j]+=v*b;
    }
  }
  function drum(start,kind,amp,pan=0){const dur=kind==="kick"?.27:kind==="snare"?.16:.075,off=Math.floor(start*sr),len=Math.min(N-off,Math.floor(dur*sr)),a=Math.sqrt((1-pan)/2),b=Math.sqrt((1+pan)/2);let prev=0;
    for(let j=0;j<len;j++){let t=j/sr,n=random(),high=n-prev;prev=n;let s;
      if(kind==="kick"){s=Math.sin(tau*(43*t+45*(1-Math.exp(-t*25))/25))*Math.exp(-t*15)+.08*high*Math.exp(-t*95);}
      else if(kind==="snare"){s=(.65*high+.26*Math.sin(tau*173*t))*Math.exp(-t*28);}
      else{s=high*Math.exp(-t*64)*.48;}
      const v=s*Math.min(1,t/.002)*amp;L[off+j]+=v*a;R[off+j]+=v*b;
    }}
  for(let k=0;k<12;k++){
    let st=k*bar,ch=chords[k%4],power=k<2?.60:k<10?1:.75;
    ch.slice(1).forEach((m,i)=>note(st+.02*i,bar+.22,m,.036*power,(i-1.5)*.42,"pad"));
    note(st,bar*.96,ch[0]-12,.105*power,0,"bass");
    if(k>=2&&k<11){for(let n=0;n<8;n++){let t=st+n*beat/2;let idx=[0,2,3,1,4,2,3,2][(n+(style?1:0))%8];note(t+.01,.54,ch[idx]+12,.05*power*(n%2?.65:1),n%2?.43:-.43,"pluck");}
      for(let n=0;n<4;n++){if(n===0||n===2||style===1&&n===3)drum(st+n*beat,"kick",.16);if(n===1||n===3)drum(st+n*beat,"snare",.055,.05);drum(st+(n+.5)*beat,"hat",.035,n%2?.35:-.35);}
    }
    if(k>=4&&k<10){note(st,bar*.92,ch[3]+12,.033,-.25,"string");note(st+beat*2,beat*1.85,ch[4]+12,.026,.25,"string");}
  }
  // Cross-channel short reflections, original arrangement, no source sampling.
  const d1=Math.round(sr*.17),d2=Math.round(sr*.29);
  for(let i=N-1;i>=d2;i--){let l=L[i],r=R[i];L[i]=l+.12*R[i-d1]+.06*L[i-d2];R[i]=r+.12*L[i-d1]+.06*R[i-d2];}
  let peak=0;for(let i=0;i<N;i++){const t=i/sr,fade=Math.min(1,t/.24,(seconds-t)/.9);L[i]=Math.tanh(L[i]*1.55)*Math.max(0,fade);R[i]=Math.tanh(R[i]*1.55)*Math.max(0,fade);peak=Math.max(peak,Math.abs(L[i]),Math.abs(R[i]));}
  const out=new Uint8Array(44+N*4),dv=new DataView(out.buffer);const ascii=(p,s)=>{for(let i=0;i<s.length;i++)out[p+i]=s.charCodeAt(i)};
  ascii(0,"RIFF");dv.setUint32(4,out.length-8,true);ascii(8,"WAVE");ascii(12,"fmt ");dv.setUint32(16,16,true);dv.setUint16(20,1,true);dv.setUint16(22,2,true);dv.setUint32(24,sr,true);dv.setUint32(28,sr*4,true);dv.setUint16(32,4,true);dv.setUint16(34,16,true);ascii(36,"data");dv.setUint32(40,N*4,true);
  const gain=.84/Math.max(peak,.001);let rms=0;for(let i=0;i<N;i++){const l=L[i]*gain,r=R[i]*gain;rms+=l*l+r*r;dv.setInt16(44+i*4,Math.round(l*32767),true);dv.setInt16(46+i*4,Math.round(r*32767),true);}
  return {out,seconds:N/sr,sr,frames:N,peak:.84,rms:Math.sqrt(rms/(2*N))};
}
for (const [category, title, style] of [["futuristic","Signal Bloom",0],["upbeat","Clear Horizon",1]]) {
  const {out, ...stats} = compose(style);
  writeFileSync(resolve("App/public/assets/music", category, title + ".wav"), out);
  console.log(title, stats);
}
