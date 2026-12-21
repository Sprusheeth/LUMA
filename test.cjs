const match=require('./Source/register.js'),assert=require('node:assert/strict')
let seed=471
const plane=Array.from({length:500*500},()=>((seed=Math.imul(seed,1664525)+1013904223|0)>>>24))
const cut=(x,y)=>Array.from({length:160*120},(_,i)=>plane[(y+Math.floor(i/160))*500+i%160+x])
const a=cut(30,30)
for(const [dx,dy,axis] of [[112,-3,1],[-2,84,2],[-5,6,0],[0,0,0]]){
 const b=cut(30+dx,30+dy).map(v=>Math.round(v*.8+15))
 for(const g of [null,[dx+3,dy-2]])assert.deepEqual(match(a,b,160,120,axis,g).slice(0,2),[dx,dy])
}
assert.deepEqual(match(a,a.map(()=>55),160,120,1),[])
assert.deepEqual(match(a,cut(270,270),160,120,1),[])
console.log('10 alignment checks passed')
