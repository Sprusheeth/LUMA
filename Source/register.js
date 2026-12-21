// Grayscale planes use top-left coordinates. Mosaics use translation only.
function register(a,b,w,h,axis,guess) {
  const horizontal=axis===1, vertical=axis===2
  const radius=guess ? 7 : Math.ceil(Math.max(w,h)*.065)
  const cx=guess ? Math.round(guess[0]) : 0
  const cy=guess ? Math.round(guess[1]) : 0
  const xmin=!guess && horizontal ? Math.ceil(.48*w) : cx-radius
  const xmax=!guess && horizontal ? Math.floor(.82*w) : cx+radius
  const ymin=!guess && vertical ? Math.ceil(.48*h) : cy-radius
  const ymax=!guess && vertical ? Math.floor(.82*h) : cy+radius
  let best=[0,0,-2], scores=[]
  function score(x,y) {
    const left=Math.max(0,x),right=Math.min(w,w+x)
    const top=Math.max(0,y),bottom=Math.min(h,h+y)
    const stride=Math.max(1,Math.floor(Math.sqrt((right-left)*(bottom-top)/2400)))
    let aa=0,bb=0,ab=0,av=0,bv=0,n=0
    for(let j=top;j<bottom;j+=stride)
      for(let i=left;i<right;i+=stride) {
        const u=a[j*w+i],v=b[(j-y)*w+i-x]
        aa+=u*u;bb+=v*v;ab+=u*v;av+=u;bv+=v;n++
      }
    const va=aa-av*av/n,vb=bb-bv*bv/n
    if(Math.min(va,vb)<n*6)return
    const r=(ab-av*bv/n)/Math.sqrt(va*vb)
    scores.push([x,y,r])
    if(r>best[2])best=[x,y,r]
  }
  // Sample all integer shifts on small planes to keep fine texture.
  for(let y=ymin;y<=ymax;y++)for(let x=xmin;x<=xmax;x++)score(x,y)
  if(!guess && axis && scores.some(([x,y,r])=>Math.hypot(x-best[0],y-best[1])>6 && r>best[2]-.012))return []
  return best[2]>(axis ? .59 : .42) ? best : []
}
if(typeof module!=='undefined')module.exports=register

// The returned transform maps a pixel in b onto a pixel in a:
// a = center + scale * (b - center) + [dx,dy]. Positive dy points down.
// The first pass finds the basin on a 160px image. The second pass
// refines a supplied estimate on a larger thumbnail. No full-size JS arrays.
function registerStack(a,b,w,h,prior) {
  const refine = prior && prior.length === 3
  if (w < 64 || h < 64 || a.length !== w*h || b.length !== w*h) return []
  const cx=(w-1)*0.5, cy=(h-1)*0.5
  const xLimit=w*.065, yLimit=h*.065
  const samples=[], count=refine ? 5200 : 1100
  // Irregular but repeatable sampling avoids correlating only the same
  // phase of a textured subject, e.g. textile threads or a fine mesh.
  let seed=77
  function random(){
    seed=(Math.imul(seed,1664525)+1013904223)>>>0
    return seed/4294967296
  }
  for (let i=0;i<count;i++){
    const x=Math.floor((.13+.74*random())*w)
    const y=Math.floor((.13+.74*random())*h)
    samples.push(x-cx,y-cy,b[y*w+x])
  }
  // In the bounded search window every sample stays inside the reference.
  // Include normalized local correlations in the final acceptance check
  // to reject false matches from similar smooth gradients.
  function correlation(dx,dy,scale,region=-1) {
    let aa=0, bb=0, ab=0, av=0, bv=0, n=0
    for(let i=0;i<samples.length;i+=3){
      const x=samples[i], y=samples[i+1]
      if(region!==-1 && region!==((x>=0?1:0)+(y>=0?2:0)))continue
      const u=x*scale+cx+dx, v=y*scale+cy+dy
      const col=Math.floor(u),row=Math.floor(v)
      const fx=u-col, fy=v-row, k=row*w+col
      const top=a[k]+fx*(a[k+1]-a[k])
      const bot=a[k+w]+fx*(a[k+w+1]-a[k+w])
      const p=top+fy*(bot-top), q=samples[i+2]
      aa+=p*p;bb+=q*q;ab+=p*q;av+=p;bv+=q;n++
    }
    const va=aa-av*av/n, vb=bb-bv*bv/n
    if(Math.min(va,vb)<n*9)return -2
    return (ab-av*bv/n)/Math.sqrt(va*vb)
  }
  let best=[0,0,1,-2]
  const peaks=[]
  function consider(dx,dy,s,coarse=false) {
    if(Math.abs(dx)>xLimit+.001 || Math.abs(dy)>yLimit+.001 || Math.abs(s-1)>.06001)return
    const score=correlation(dx,dy,s)
    if(coarse && score>.4)peaks.push([dx,dy,s,score])
    if(score>best[3])best=[dx,dy,s,score]
  }
  if(!refine) {
    for(let j=-3;j<=3;j++)for(let y=-Math.floor(yLimit);y<=yLimit;y++)
      for(let x=-Math.floor(xLimit);x<=xLimit;x++)consider(x,y,1+.02*j,true)
    if(best[3]<.45)return []
    if(peaks.some(([x,y,s,r])=>Math.hypot(x-best[0],y-best[1])>3 && r>=best[3]-.005))return []
  } else {
    consider(prior[0],prior[1],prior[2])
    if(best[3]===-2)return []
  }
  for(let step=refine?1:.5;step>=.03125;step/=2) {
    const [x,y,s]=best
    for(let k=-2;k<=2;k++)for(let j=-2;j<=2;j++)for(let i=-2;i<=2;i++){
      consider(x+i*step,y+j*step,s+k*step*2/Math.max(w,h))
    }
  }
  if(best[3]<.58)return []
  let good=0
  for(let region=0;region<4;region++){
    if(correlation(best[0],best[1],best[2],region)>.48)good++
  }
  return good>=2?best:[]
}
if(typeof module!=='undefined')module.exports.registerStack=registerStack
