const GiB=2**30, MiB=2**20
const ids = ['cdj-2000nxs2','cdj-3000','cdj-3000x','xdj-1000mk2','xdj-700','xdj-xz','xdj-rx2','xdj-rx3','xdj-az','opus-quad','omnis-duo','sc6000-prime','prime-4']
const fatOnly = new Set(['cdj-2000nxs2','xdj-1000mk2','xdj-700','xdj-rx2'])
const thresholds = {'cdj-3000':'1.20','xdj-xz':'1.23','xdj-rx3':'1.11'}
const version = s => typeof s==='string' && /^\d{1,4}(\.\d{1,4}){1,3}$/.test(s)
function atLeast(s,min) {
  if (!s) return false
  const a=s.split('.').map(Number), b=min.split('.').map(Number)
  for(let i=0;i<4;i++) if ((a[i]||0)!==(b[i]||0)) return (a[i]||0)>(b[i]||0)
  return true
}
function obj(x){return !!x && typeof x==='object' && !Array.isArray(x)}
function requireInput(x){if(!x) throw new Error('INPUT')}
function keys(x,allowed){requireInput(obj(x) && Object.keys(x).every(k=>allowed.includes(k)))}
const prefs=['models','firmware','rekordbox','largestFileBytes']
function options(q){
  const {models,firmware={},rekordbox,largestFileBytes}=q
  requireInput(Array.isArray(models) && models.length && models.every(m=>ids.includes(m)) && new Set(models).size===models.length)
  keys(firmware,models)
  requireInput(Object.values(firmware).every(version) && (rekordbox===undefined || version(rekordbox)))
  requireInput(largestFileBytes===undefined || (Number.isSafeInteger(largestFileBytes)&&largestFileBytes>0))
  const fat=[],ex=[]
  if (largestFileBytes!==undefined && largestFileBytes>=4*GiB) fat.push('FAT32 每个文件要小于 4 GiB。')
  for (const m of models) {
    if(fatOnly.has(m)) ex.push(m.toUpperCase()+' 不支持 exFAT。')
    if(thresholds[m]){
      if(!atLeast(firmware[m],thresholds[m])) ex.push(m.toUpperCase()+' 需确认固件至少为 '+thresholds[m]+'。')
      if(!atLeast(rekordbox,'6.6.2')) ex.push('导出需确认 rekordbox 至少为 6.6.2。')
    }
  }
  return [fat,ex].map((a,i)=>({filesystem:i?'exfat':'fat32',compatible:!a.length,reasons:[...new Set(a)]}))
}

function mediaModels() {return ids.slice()}
function mediaAdvice(payload) {return JSON.stringify(options(JSON.parse(payload)))}
