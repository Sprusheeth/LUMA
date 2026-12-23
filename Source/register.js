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
// a = center + scale * R(angle) * (b - center) + [dx,dy]. Positive dy points down.
// The first pass finds the basin on a 160px image. The second pass
// refines a supplied estimate on a larger thumbnail. No full-size JS arrays.
function registerStack(a,b,w,h,prior) {
  const refine = prior && prior.length >= 3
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
  function correlation(dx,dy,scale,angle,region=-1) {
    const c=scale*Math.cos(angle), s=scale*Math.sin(angle)
    let aa=0, bb=0, ab=0, av=0, bv=0, n=0
    for(let i=0;i<samples.length;i+=3){
      const x=samples[i], y=samples[i+1]
      if(region!==-1 && region!==((x>=0?1:0)+(y>=0?2:0)))continue
      const u=x*c-y*s+cx+dx, v=x*s+y*c+cy+dy
      if(u<0||v<0||u>=w-1||v>=h-1)return -2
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
  let best=[0,0,1,-2,0]
  const peaks=[]
  function consider(dx,dy,s,coarse=false,angle=0) {
    if(Math.abs(angle)>Math.PI/60)return
    if(Math.abs(dx)>xLimit+.001 || Math.abs(dy)>yLimit+.001 || Math.abs(s-1)>.06001)return
    const score=correlation(dx,dy,s,angle)
    if(coarse && score>.4)peaks.push([dx,dy,s,score])
    if(score>best[3])best=[dx,dy,s,score,angle]
  }
  if(!refine) {
    for(let j=-3;j<=3;j++)for(let y=-Math.floor(yLimit);y<=yLimit;y++)
      for(let x=-Math.floor(xLimit);x<=xLimit;x++)consider(x,y,1+.02*j,true)
    if(best[3]<.45)return []
    if(peaks.some(([x,y,s,r])=>Math.hypot(x-best[0],y-best[1])>3 && r>=best[3]-.005))return []
  } else {
    consider(prior[0],prior[1],prior[2],false,prior[3]||0)
    if(best[3]===-2)return []
  }
  // Search roll before refining translation and focus breathing jointly.
  // Keep correlation in slot 3 for clients that also inspect match quality.
  const radius=Math.max(w,h)/2
  function rotate(delta,count) {
    const [x,y,s,,angle]=best
    for(let k=-count;k<=count;k++) if(k)consider(x,y,s,false,angle+delta*k)
  }
  if(!refine)rotate(Math.PI/720,12)
  for(let step=refine?1:.5;step>=(refine ? .0078125 : .03125);step/=2) {
    rotate(step/radius,2)
    const [x,y,s]=best
    for(let k=-2;k<=2;k++)for(let j=-2;j<=2;j++)for(let i=-2;i<=2;i++){
      consider(x+i*step,y+j*step,s+k*step/radius,false,best[4])
    }
  }
  rotate(.00390625/radius,3)
  if(best[3]<.58 || Math.abs(best[4])>=.052)return []
  // Different planes in a stationary stack can have very different high
  // frequencies. Fitting those differences can introduce a false subpixel
  // warp. Check exact agreement on textured, spatially distributed patches
  // before moving a frame. Flat backgrounds provide no evidence here.
  if(refine && Math.hypot(best[0],best[1])+radius*Math.hypot(best[2]-1,best[4])<2) {
    const n=[0,0,0,0], same=[0,0,0,0]
    for(let y=3;y<h-3;y+=3) for(let x=3;x<w-3;x+=3){
      const i=y*w+x, q=(x>=cx?1:0)+(y>=cy?2:0)
      if(Math.abs(a[i-1]-a[i+1])+Math.abs(a[i-w]-a[i+w])<5)continue
      n[q]++
      if(a[i]===b[i] && a[i-1]===b[i-1] && a[i+w]===b[i+w])same[q]++
    }
    if(n.every((count,q)=>count>=50 && same[q]>.32*count)){
      const zero=correlation(0,0,1,0)
      // Bilinear interpolation can raise global correlation just by
      // smoothing out focused stripes. Trust distributed pixel agreement
      // over that biased improvement, retaining the normal validity gates.
      if(zero>=.58)best=[0,0,1,zero,0]
    }
  }
  let good=0
  for(let region=0;region<4;region++){
    if(correlation(best[0],best[1],best[2],best[4],region)>.48)good++
  }
  return good>=2?best:[]
}
if(typeof module!=='undefined')module.exports.registerStack=registerStack

// Only a direct anchor match can be used as a bridge. Both incoming poses
// use [dx/width, dy/height, scale, roll] about the centre. Compose in pixel
// space so a rotated portrait image has the right translation as well.
function verifyStackBridge(anchor, candidate, w, h, bridge, local) {
  if (w < 64 || h < 64 || anchor.length !== w*h || candidate.length !== w*h) return []
  function valid(p) {
    return p.length === 4 && p.every(Number.isFinite) && Math.abs(p[0]) <= .065 &&
      Math.abs(p[1]) <= .065 && Math.abs(p[2]-1) <= .06001 && Math.abs(p[3]) < .052
  }
  if (!valid(bridge) || !valid(local)) return []
  const c = bridge[2]*Math.cos(bridge[3]), s = bridge[2]*Math.sin(bridge[3])
  const composed = [bridge[0]+c*local[0]-s*local[1]*h/w,
                    bridge[1]+s*local[0]*w/h+c*local[1],
                    bridge[2]*local[2],bridge[3]+local[3]]
  if (!valid(composed)) return []

  // Independently rediscover the subject at low spatial frequencies, where
  // changing focus has less effect. Use a separable binomial on the small
  // thumbnail and keep all original motion, ambiguity and coverage tests.
  function smooth(input) {
    const tmp = Array.from(input)
    const result = Array.from(input)
    for (let y=0; y<h; y++) for (let x=2; x<w-2; x++) {
      const i=y*w+x
      tmp[i]=(input[i-2]+4*input[i-1]+6*input[i]+4*input[i+1]+input[i+2])/16
    }
    for (let i=2*w; i<w*(h-2); i++)
      result[i]=(tmp[i-2*w]+4*tmp[i-w]+6*tmp[i]+4*tmp[i+w]+tmp[i+2*w])/16
    return result
  }
  const check = registerStack(smooth(anchor),smooth(candidate),w,h,[])
  if (check.length !== 5) return []
  const shift = Math.hypot(check[0]-composed[0]*w,check[1]-composed[1]*h)
  const corner = Math.hypot(w,h)/2 * Math.hypot(
    check[2]*Math.cos(check[4])-composed[2]*Math.cos(composed[3]),
    check[2]*Math.sin(check[4])-composed[2]*Math.sin(composed[3]))
  // Keep the fine-scale composition only when the independent estimate
  // agrees to within a single coarse pixel across the entire field.
  return shift+corner < .8 ? composed : []
}
if(typeof module!=='undefined')module.exports.verifyStackBridge=verifyStackBridge
