// Structural preflight shared between Windows development and macOS CI.
// No Swift compilation is implied by a successful preflight.
const fs = require('node:fs')
const assert = require('node:assert/strict')
const vm = require('node:vm')
process.chdir(__dirname)
const read = file => fs.readFileSync(file,'utf8')
const project = read('Luma.xcodeproj/project.pbxproj')
const scheme = read('Luma.xcodeproj/xcshareddata/xcschemes/Luma.xcscheme')
const ids = [...project.matchAll(/^([A-F0-9]{24}) = \{ isa = (\w+);(.*)$/gm)]
const objects = new Map(ids.map(([,id,type,body])=>[id,{type,body}]))
assert.equal(objects.size,ids.length,'Duplicate Xcode identifier')
for(const id of project.match(/[A-F0-9]{24}/g))assert(objects.has(id),'Unresolved '+id)
const ofType = type => [...objects.values()].filter(o=>o.type===type)
const targets = [...scheme.matchAll(/BlueprintIdentifier="(\w+)"/g)]
assert(targets.length >= 2)
for(const [,id] of targets)assert.equal(objects.get(id).type,'PBXNativeTarget')
const names = type => ofType(type)[0].body.match(/[A-F0-9]{24}/g).map(id=>{
  const build = objects.get(id)
  assert.equal(build.type,'PBXBuildFile')
  const ref = objects.get(build.body.match(/[A-F0-9]{24}/)[0])
  assert.equal(ref.type,'PBXFileReference')
  return ref.body.match(/path = ([^;]+);/)[1]
}).sort()
const actual = fs.readdirSync('Source').filter(n=>n.endsWith('.swift') || n.endsWith('.m')).sort()
assert.deepEqual(names('PBXSourcesBuildPhase'),actual)
assert.deepEqual(names('PBXResourcesBuildPhase'),['Assets.xcassets','register.js'])
for(const key of ['NSCameraUsageDescription','NSPhotoLibraryAddUsageDescription','NSMicrophoneUsageDescription']){
 assert.equal(project.split('INFOPLIST_KEY_'+key+' = "').length,3,'Missing privacy description')
}
for (const name of actual) assert(!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffd]/.test(read('Source/'+name)),name)
for (const key of ['CFBundleDisplayName = PHOTERYN','ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon','UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight']) assert.equal(project.split(key).length,3,key)
for (const name of ['AppIcon.appiconset','BrandMark.imageset']) {
 const dir='Source/Assets.xcassets/'+name+'/'
 const file=dir+JSON.parse(read(dir+'Contents.json')).images[0].filename
 assert(fs.existsSync(file))
 if (name.startsWith('AppIcon')) {
  const bytes=fs.readFileSync(file)
  assert.equal(bytes.readUInt32BE(16),1024)
  assert.equal(bytes.readUInt32BE(20),1024)
  assert.equal(bytes[25],2,'Expected RGB without alpha')
 } else assert(read(file).includes('M150 8 L162 32 L139 40 Z'))
}
const context = {}
vm.runInNewContext(read('Source/register.js'),context)
for(const name of ['register','registerStack'])assert.equal(typeof context[name],'function')
const workflow=read('.github/workflows/ios.yml')
for (const file of ['Tests/PlanTests.swift','Tests/MergeTests.swift','test.cjs','alignment.test.cjs','verify.cjs']){
 assert(fs.existsSync(file) && workflow.includes(file),'Missing CI input '+file)
}
console.log('Preflight passed: '+actual.length+' compiled sources, app scheme, resource, privacy keys, JavaScript globals and CI inputs.')

