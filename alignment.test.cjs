// Exercise the same registration code loaded by JavaScriptCore without a device.
const assert = require('node:assert/strict')
const {registerStack: match} = require('./Source/register.js')

function texture(seed) {
  function random(){return (seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296}
  const field = Float64Array.from({length:512*512},random)
  function lattice(x,y){
    const col=Math.floor(x), row=Math.floor(y), u=x-col, v=y-row
    const k=(row+60)*512+col+60
    return (field[k]*(1-u)+field[k+1]*u)*(1-v)+(field[k+512]*(1-u)+field[k+513]*u)*v
  }
  return (x,y) => 15+90*lattice(x/7,y/7)+75*lattice(x/2.5,y/2.5)+60*lattice(x/.84,y/.84)
}
const specimen = texture(501)
function render(w,h,dx,dy,s,defocus=false,scene=specimen) {
  const k=160/Math.max(w,h)
  return Array.from({length:w*h},(_,i)=>{
    const x=(i%w+.5-w/2)*s*k+w*k/2+dx
    const y=(Math.floor(i/w)+.5-h/2)*s*k+h*k/2+dy
    let pixel=scene(x,y)
    if(defocus) {
      if(i%w<w/2)pixel=.2*(pixel+scene(x+.6,y)+scene(x-.6,y)+scene(x,y+.6)+scene(x,y-.6))
      pixel=.84*pixel+15
    }
    return Math.round(pixel)
  })
}
function check(w,h,dx,dy,s,blur) {
  const a=render(w,h,0,0,1), b=render(w,h,dx,dy,s,blur)
  const coarse=match(a,b,w,h,[])
  assert.equal(coarse.length,5,'coarse match failed')
  const prior=[4*coarse[0],4*coarse[1],coarse[2],coarse[4]]
  const fine=match(render(4*w,4*h,0,0,1),render(4*w,4*h,dx,dy,s,blur),4*w,4*h,prior)
  assert.equal(fine.length,5,'refined match failed')
  assert.ok(Math.hypot(fine[0]-4*dx,fine[1]-4*dy)<.2, 'translation error: '+fine)
  assert.ok(Math.abs(fine[2]-s)<.001,'scale error: '+fine)
}
check(120,160,0,0,1,false)
check(120,160,2.35,-1.75,1.028,true)
check(160,120,-3.5,2.85,.958,true)
check(160,120,.8,-.17,.987,false)
check(160,120,0,0,1.053,false)
const a=render(160,120,0,0,1)
const stripes=a.map((_,i)=>(i%8)*22)
for (const [left,right] of [
  [a,a.map(()=>54)],
  [a,render(160,120,0,0,1,false,texture(58))],
  [a,render(160,120,24,10,1)],
  [stripes,stripes],
  [a,a.slice(2)]
]) assert.deepEqual(match(left,right,160,120,[]),[])
console.log('10 stack alignment checks passed')

function rotationCase(deg,seed,dx=0,dy=0,z=1){
  const f=texture(seed), t=deg*Math.PI/180,c=z*Math.cos(t),s=z*Math.sin(t)
  function rotated(x,y){
    return f(80+dx+c*(x-80)-s*(y-60),60+dy+s*(x-80)+c*(y-60))
  }
  const run=(k,prior)=>match(...[f,rotated].map(field=>render(160*k,120*k,0,0,1,false,field)),160*k,120*k,prior)
  const q=run(1,[])
  assert.equal(q.length,5,'coarse '+[deg,seed])
  const r=run(4,[4*q[0],4*q[1],q[2],q[4]])
  assert.equal(r.length,5,'fine '+[deg,seed])
  let mean=0
  const A=c-r[2]*Math.cos(r[4]),B=s-r[2]*Math.sin(r[4])
  for(const x of [-.4,.4])for(const y of [-.3,.3]){
    mean+=Math.hypot(A*x-B*y+(dx*4-r[0])/640,B*x+A*y+(dy*4-r[1])/640)*4032/4
  }
  return mean
}
for(const angle of [0,.05,.1,.25,.5,1,2]){
  const errors=Array.from({length:10},(_,i)=>rotationCase(angle,501+i))
  console.log('Roll',angle,'mean px',errors.reduce((a,b)=>a+b)/10,'worst',Math.max(...errors))
  assert.ok(Math.max(...errors)<.5)
}
for(const angle of [-1.5,-.25,.3,1.6]){
  const e=rotationCase(angle,523,.84,-1.15,1.03)
  console.log('Mixed transform',angle,'error',e)
  assert.ok(e<.5)
}
