/* CropCare engine v4 (shared by StoreGo / SprayGo / DripGo / FertiGo): stock / usage / days-left / purchase plan.
   ONE definition of days: daysLeft = first day (0 = today) on which a product cannot fully cover what the farm needs of it.
   Pure functions over S (loaded docs). */
const FARMS=['AD1','AD2','AD3'];const MIXES=['A','B','C'];
const D=s=>new Date(s+'T00:00:00Z');const ymd=d=>d.toISOString().slice(0,10);
const addDays=(s,n)=>{const d=D(s);d.setUTCDate(d.getUTCDate()+n);return ymd(d)};
const diffDays=(a,b)=>Math.round((D(b)-D(a))/86400000);
const todayStr=()=>{if(globalThis.__TODAY)return globalThis.__TODAY;const d=new Date();return new Date(d.getTime()-d.getTimezoneOffset()*60000).toISOString().slice(0,10)};
const mult=u=>({L:1000,l:1000,kg:1000,KG:1000,ml:1,g:1,set:1})[u]||null;
function packBase(p){if(!p)return null;const s=Number(p.packSize),m=mult(p.packUnit);return s>0&&m?s*m:null}
function unitOf(p){return p&&p.unit==='g'?'g':'ml'}
/* v2: a recipe slot = [pre (old stock, use up first, never bought)] + main + [alts (substitutes)] — order = order of use */
function chainOf(it){const d=Number(it.dose);return [...(it.pre||[]).map(a=>({pid:a.pid,dose:Number(a.dose)||d,old:true})),{pid:it.pid,dose:d},...(it.alts||[]).map(a=>({pid:a.pid,dose:Number(a.dose)||d}))]}
function packLabel(p){if(!p||!(Number(p.packSize)>0))return '包装待补';return `${p.packSize} ${p.packUnit||''}`.trim()}
function packWord(p){return p&&p.packWord||(unitOf(p)==='g'?'包':'瓶')}
/* refill source: product.home='AD2' (big container); other farms keep small containers product.sub={size,unit,word} filled from home */
function homeOf(S,pid){const p=S.products.find(x=>x.id===pid);return p&&p.home&&FARMS.includes(p.home)?p.home:null}
function subBase(p){if(!p||!p.sub)return null;const s=Number(p.sub.size),m=mult(p.sub.unit);return s>0&&m?s*m:null}
function packAt(p,f){return p&&p.home&&f&&f!==p.home&&subBase(p)?subBase(p):packBase(p)}
function imgId(p,f,id){const x=id||p?.id;return p&&p.home&&p.sub&&f&&f!==p.home&&p.sub.img?x+'-sub':x}
function packWordAt(p,f){return p&&p.home&&f&&f!==p.home&&p.sub?(p.sub.word||'小桶'):packWord(p)}

/* plan for farm on a date: farmplan hist sorted by from; returns {ver, mix} or null */
/* spray / skip records per farm-day (latest wins) */
function recIdx(S){const k=S.ledger.length+':'+(S.ledger.at(-1)?.id||'');if(S._ri&&S._ri.k===k)return S._ri.m;const m={};
  for(const x of S.ledger)if((x.t==='spray'||x.t==='skip')&&!x.void){const key=x.farm+'|'+x.date;if(!m[key]||(x.at||'')>(m[key].at||''))m[key]=x}S._ri={k,m};return m}
function recOn(S,f,day){return recIdx(S)[f+'|'+day]||null}
function skipsBetween(S,f,from,day){let n=0;const m=recIdx(S);for(const key in m){const x=m[key];if(x.t==='skip'&&!x.makeup&&x.farm===f&&x.date>=from&&x.date<day)n++}return n}
function planOn(S,f,day){const fp=S.farmplan.find(x=>x.id===f);if(!fp||!Array.isArray(fp.hist))return null;
  const h=fp.hist.filter(x=>x.from<=day).sort((a,b)=>a.from<b.from?-1:1).at(-1);if(!h)return null;
  const ms=mixSetOf(S,f,h.from,day);const base=ms?ms.date:h.from,m0=ms?ms.mix:h.mix0;
  const n=diffDays(base,day)-skipsBetween(S,f,base,day);const i=(MIXES.indexOf(m0)+((n%3)+3)%3)%3;const k=MIXES.indexOf(m0)+n;return {ver:h.ver,mix:MIXES[i],from:h.from,round:Math.floor(k/3),set:!!ms&&ms.date===day,auto:ms&&ms.date===day?ms.auto:null}}
/* v3: item.every=N → only every N-th round of that mix (round counted from the plan/mix-set start; item.phase picks which); item.temp → leftover stock only: when gone the line disappears, never short, never bought */
function activeOn(pl,it){const e=Number(it.every)||1;if(e<=1||!pl)return true;return (((pl.round||0)%e)+e)%e===(Number(it.phase)||0)}
/* manual Mix change (ledger t:'mixset'): latest per farm-day wins; rotation continues from it */
function mixSetOf(S,f,from,day){let best=null;for(const x of S.ledger){if(x.t!=='mixset'||x.void||x.farm!==f||x.date<from||x.date>day||!MIXES.includes(x.mix))continue;if(!best||x.date>best.date||(x.date===best.date&&(x.at||'')>(best.at||'')))best=x}return best}
/* what to actually put in each tank today, given stock before spraying (st) */
/* v4：当天的 plan 纪录（SprayGo「加病害药」存的）：extras＝加的药；omit＝今天这桶拿掉的药 */
function planDocOn(S,f,day){let b=null;for(const x of (S.ledger||[])){if(x.t!=='plan'||x.farm!==f||x.date!==day||x.void)continue;if(!b||(x.at||'')>(b.at||''))b=x}return b}
function omitOn(S,f,day){const p=planDocOn(S,f,day);return new Set(((p&&p.omit)||[]).map(o=>typeof o==='string'?o:o.pid))}
function resolveDay(S,f,day,st,opts={}){const pl=planOn(S,f,day);if(!pl)return null;const r=recipeOf(S,pl.ver);const t=opts.tanks??tanksOf(S,f);const lines=[];const om=omitOn(S,f,day);
  for(const it of ((r&&r.mixes[pl.mix])||[]).filter(x=>activeOn(pl,x)&&!om.has(x.pid))){const P0=S.products.find(x=>x.id===it.pid);const tracked=P0&&P0.track!=='No'&&packBase(P0);
    if(it.cond&&!(opts.extras||[]).includes(it.pid)){lines.push({slot:it.pid,use:it.pid,dose:Number(it.dose),cond:it.cond,off:true});continue}
    const chain=chainOf(it);const main=chain.find(c=>c.pid===it.pid&&!c.old);
    if(!tracked){lines.push({slot:it.pid,use:it.pid,dose:Number(it.dose),cond:it.cond||'',sub:false,none:false,nocount:false,left:st[it.pid],partial:false,untracked:true});continue}
    /* v2: use in chain order (old stock first); split the day by tanks (quarter tanks) when one product can't cover it */
    let rem=t;const segs=[];
    for(const c of chain){if(rem<=1e-9)break;const have=st[c.pid]||0;if(have<=1e-9)continue;let tk=Math.min(have/c.dose,rem);if(tk<rem-1e-9){tk=Math.floor(tk*4+1e-9)/4;if(tk<=0)continue}segs.push({c,tk});rem-=tk}
    if(!segs.length&&it.temp)continue;if(!segs.length){const nocount=st[it.pid]===undefined;lines.push({slot:it.pid,use:it.pid,dose:Number(it.dose),cond:it.cond||'',sub:false,none:!nocount,nocount,left:st[it.pid],partial:false,untracked:false});continue}
    const short=rem>1e-6&&!it.temp;
    if(segs.length===1){const c=segs[0].c;lines.push({slot:it.pid,use:c.pid,dose:c.dose,cond:it.cond||'',sub:c.pid!==it.pid&&!c.old,old:!!c.old,temp:!!it.temp,none:false,nocount:false,left:st[c.pid],partial:short,untracked:false});continue}
    segs.forEach((x,k)=>lines.push({slot:it.pid,use:x.c.pid,dose:x.c.dose,cond:it.cond||'',sub:x.c.pid!==it.pid&&!x.c.old,old:!!x.c.old,temp:!!it.temp,none:false,nocount:false,left:st[x.c.pid],partial:short&&k===segs.length-1,untracked:false,tk:x.tk,seg:k,segN:segs.length}))}
  return {...pl,tanks:t,lines}}
function recipeOf(S,ver){return S.recipe.find(r=>r.id===ver)||null}
function itemsOn(S,f,day){const p=planOn(S,f,day);if(!p)return [];const r=recipeOf(S,p.ver);const om=omitOn(S,f,day);return (r&&r.mixes&&r.mixes[p.mix]||[]).filter(it=>activeOn(p,it)&&!om.has(it.pid))}
function tanksOf(S,f){const c=cfg(S);return Number(c.tanks&&c.tanks[f])||0}
function cfg(S){return S.cfg.find(x=>x.id==='main')||{tanks:{},safety:7,cycle:14,start:'2026-11-21'}}

/* all pids a farm's current+future recipe could touch (primary + alts) */
function pidsUsed(S,f,ver){const r=recipeOf(S,ver);const set=new Set();if(!r)return set;
  for(const m of MIXES)for(const it of (r.mixes[m]||[]))for(const c of chainOf(it))set.add(c.pid);return set}

/* one farm-day of spraying: mutates st (pid->base qty|undefined). returns shortages [{pid,amt(base of primary),slot}] */
function sprayDay(S,f,day,st){const rec=recOn(S,f,day);
  if(rec&&rec.t==='skip'&&!rec.makeup)return {short:[],used:{},skip:true};
  if(rec&&rec.t==='spray'){const used={};for(const it of rec.items||[]){const q=Number(it.qty);if(!(q>0))continue;if(st[it.pid]!=null||q){st[it.pid]=(st[it.pid]||0)-q;used[it.pid]=(used[it.pid]||0)+q}}return {short:[],used,rec:true}}
  const items=itemsOn(S,f,day);const t=tanksOf(S,f);const short=[];const used={};const lack=[];
  for(const it of items){if(it.cond)continue;const P0=S.products.find(x=>x.id===it.pid);if(!P0||P0.track==='No'||!packBase(P0))continue;const dose=Number(it.dose)||0;if(!dose||!t)continue;let need=dose*t;
    const chain=chainOf(it);
    for(const c of chain){if(need<=1e-9)break;const have=st[c.pid];const want=need*c.dose/dose;if(!(have>0)){if(!it.temp)lack.push(c.pid);continue}const take=Math.min(have,want);if(want-take>1e-6&&!it.temp)lack.push(c.pid);st[c.pid]=have-take;used[c.pid]=(used[c.pid]||0)+take;need-=take*dose/c.dose}
    if(need>1e-6&&!it.temp)short.push({pid:it.pid,amt:need,slot:it.pid})}
  /* v4：加的病害药（没按喷好了也照扣） */
  const pd=planDocOn(S,f,day);for(const x of ((pd&&pd.extras)||[])){if(x.cond)continue;const P0=S.products.find(p=>p.id===x.pid);if(!P0||P0.track==='No'||!packBase(P0))continue;const need=(Number(x.dose)||0)*t;if(!(need>0))continue;const have=st[x.pid];if(!(have>0)){lack.push(x.pid);continue}const take=Math.min(have,need);if(need-take>1e-6)lack.push(x.pid);st[x.pid]=have-take;used[x.pid]=(used[x.pid]||0)+take}
  return {short,used,lack}}


/* ---- drip additives (DripGo): cfg doc 'drip' = {start, items:{pid:{AD1,AD2,AD3}}, week:{0..6:[[slot1 pids],[slot2 pids]]}, slots:[..]}; ledger 'dripskip' {farm,date,pid} = not dripped */
function dripCfg(S){return S.cfg.find(x=>x.id==='drip')||null}
function dripOn(S,f,day){const c=dripCfg(S);if(!c||day<(c.start||'9999'))return [];const wd=new Date(day+'T00:00:00Z').getUTCDay();const slots=(c.week&&c.week[wd])||[];const out=[];
  slots.forEach((L,si)=>{for(const pid of L||[]){const q=Number(c.items?.[pid]?.[f]);if(q>0)out.push({slot:si,pid,qty:q})}});return out}
function dripSkipped(S,f,day,pid){return S.ledger.some(x=>x.t==='dripskip'&&!x.void&&x.farm===f&&x.date===day&&x.pid===pid)}
function dripDay(S,f,day,st){const used={},short=[],lack=[];for(const it of dripOn(S,f,day)){if(dripSkipped(S,f,day,it.pid))continue;const p=S.products.find(x=>x.id===it.pid);if(!p||p.track==='No'||!packBase(p))continue;
    const have=st[it.pid];if(!(have>0)){short.push({pid:it.pid,amt:it.qty,slot:it.pid});lack.push(it.pid);continue}const take=Math.min(have,it.qty);st[it.pid]=have-take;used[it.pid]=(used[it.pid]||0)+take;if(it.qty-take>1e-6){short.push({pid:it.pid,amt:it.qty-take,slot:it.pid});lack.push(it.pid)}}
  return {used,short,lack}}
/* ---- AB fertiliser (FertiGo): cfg doc 'ab' = {pid:'ab-set', from:'YYYY-MM-DD', per:{AD1:days per set,...}}. Only set counts; the A/B formula never enters the system. */
function abCfg(S){return S.cfg.find(x=>x.id==='ab')||null}
function abDay(S,f,day,st){const c=abCfg(S);const used={},short=[],lack=[];if(!c||day<(c.from||'9999'))return {used,short,lack};const pid=c.pid||'ab-set';const per=Number(c.per&&c.per[f]);if(!(per>0))return {used,short,lack};
  const q=1/per;const have=st[pid];if(have==null)return {used,short,lack};if(!(have>0)){short.push({pid,amt:q,slot:pid});lack.push(pid);return {used,short,lack}}
  const take=Math.min(have,q);st[pid]=have-take;used[pid]=take;if(q-take>1e-6){short.push({pid,amt:q-take,slot:pid});lack.push(pid)}return {used,short,lack}}
/* spray + drip for one farm-day */
function dayUse(S,f,day,st){const a=sprayDay(S,f,day,st);const b=dripDay(S,f,day,st);const c=abDay(S,f,day,st);const used={...(a.used||{})};for(const x of [b,c])for(const k in x.used)used[k]=(used[k]||0)+x.used[k];return {...a,used,short:[...(a.short||[]),...b.short,...c.short],lack:[...(a.lack||[]),...b.lack,...c.lack]}}
/* ledger entries (from cfg.start) sorted */
function ledger(S){const st=cfg(S).start||'2026-11-21';return S.ledger.filter(x=>!x.void&&x.date>=st).sort((a,b)=>a.date<b.date?-1:a.date>b.date?1:(a.at||'')<(b.at||'')?-1:1)}

/* stock of every farm at END of `upto` day. Order per day: spraying first, then that day's records (counts = end-of-day). */
function stockAt(S,upto,opts={}){const c=cfg(S);const start=c.start||'2026-11-21';const L=ledger(S).filter(x=>x.date<=upto);
  const st={AD1:{},AD2:{},AD3:{}};const counted={AD1:{},AD2:{},AD3:{}};let li=0;
  for(let d=start;d<=upto;d=addDays(d,1)){
    const doSpray=(part)=>{for(const f of FARMS){if(d===start&&!recOn(S,f,d))continue;if(d===upto&&opts.last){if(opts.last==='none')continue;if(opts.last==='recorded'&&!recOn(S,f,d))continue}if(d===start)sprayDay(S,f,d,st[f]);else if(part==='drip'){dripDay(S,f,d,st[f]);abDay(S,f,d,st[f])}else if(part==='spray')sprayDay(S,f,d,st[f]);else dayUse(S,f,d,st[f])}};
    /* start day: counts were taken before spraying, so records first, then that day's recorded spray */
    /* counts flagged pre (counted before that day's spray): records up to the last pre-count go first, then spray, then the rest */
    let preEnd=-1;for(let k=li;k<L.length&&L[k].date===d;k++)if(L[k].pre)preEnd=k;
    const rec=x=>{let qv=x.qty;if(qv==null&&x.packs!=null){const pb=packAt(S.products.find(p=>p.id===x.pid),x.farm);if(pb)qv=Number(x.packs)*pb}if(qv==null)return;const q=Number(qv);if(!Number.isFinite(q))return;
      if(x.t==='count'){st[x.farm][x.pid]=q;counted[x.farm][x.pid]=x.date}
      else if(x.t==='dist'){st[x.farm][x.pid]=(st[x.farm][x.pid]||0)+q}
      else if(x.t==='move'){st[x.from][x.pid]=(st[x.from][x.pid]||0)-q;st[x.to][x.pid]=(st[x.to][x.pid]||0)+q}};
    /* pre-count day: drip (late morning) happens before the count, the evening spray after it */
    if(d>start){if(preEnd>=0){doSpray('drip');while(li<=preEnd)rec(L[li++]);doSpray('spray')}else doSpray()}
    while(li<L.length&&L[li].date===d)rec(L[li++]);
    if(d===start)doSpray()}
  return {st,counted}}

/* pool (received, not yet distributed) per pid */
function pool(S){const p={};for(const x of ledger(S)){if(x.t==='recv')p[x.pid]=(p[x.pid]||0)+Number(x.qty||0);if(x.t==='dist')p[x.pid]=(p[x.pid]||0)-Number(x.qty||0)}
  for(const k in p)if(Math.abs(p[k])<1e-6)delete p[k];return p}

/* forward projection from today: per farm, per pid, days until runs out; per slot, first short day */
function project(S,days=60){const t=todayStr();const {st}=stockAt(S,t,{last:'recorded'});const out={};
  for(const f of FARMS){const s={...st[f]};const dl={};const slotShort={};const used={};
    for(let i=0;i<=days;i++){const d=addDays(t,i);if(i===0&&recOn(S,f,d))continue;const r=dayUse(S,f,d,s);
      for(const k in r.used)used[k]=1;
      for(const k of r.lack||[]){used[k]=1;if(dl[k]==null)dl[k]=i}
      for(const sh of r.short)if(slotShort[sh.pid]==null)slotShort[sh.pid]=i}
    /* days = THE number shown everywhere; runOut kept as an alias for old callers */
    out[f]={stock:st[f],days:dl,runOut:dl,slotShort,uses:used}}
  return out}
/* the slot (primary pid) a product belongs to in a farm's current recipe, and whether that slot has substitutes */
function slotOf(S,f,pid){const pl=planOn(S,f,todayStr());const r=pl&&recipeOf(S,pl.ver);if(!r)return null;for(const m of MIXES)for(const it of (r.mixes[m]||[])){const ch=chainOf(it).map(c=>c.pid);if(ch.includes(pid))return {primary:it.pid,chain:ch}}return null}
/* one answer for "how many days" — used by every page. own = this product alone; eff = when the farm really can't do that job (substitutes included); level by eff */
function daysInfo(S,pr,f,pid){const x=pr[f];if(!x)return null;const own=x.days[pid]??null;const sl=slotOf(S,f,pid);let eff=own;
  if(sl&&sl.chain.length>1){const s=x.slotShort[sl.primary];eff=s==null?null:s}
  const p=S.products.find(q=>q.id===pid);const lead=leadOf(S,p),safe=Number(cfg(S).safety)||7;
  const lv=eff==null?'green':eff<=lead?'red':eff<=safe?'amber':'green';return {own,eff,lead,safe,level:lv,hasSub:!!(sl&&sl.chain.length>1),uses:!!x.uses[pid]}}
function daysTxt(d){return d==null?'60 天以上':`${d} 天`}

function supplierOf(S,p){const id=p&&Array.isArray(p.shops)?p.shops[0]:null;return S.suppliers.find(s=>s.id===id)||null}
function leadOf(S,p){const s=supplierOf(S,p);const n=Number(s&&s.leadDays);return Number.isFinite(n)&&n>0?n:3}

/* purchase plan: H = cycle + safety days. returns {moves, buys:[{pid,packs,alloc,shortBase}], perFarm} */
/* ordered-not-received POs, in base units of the slot they were bought for (it.for = original pid when a substitute was ordered) */
function onOrder(S){const o={};const ratio=(orig,alt)=>{for(const r of S.recipe||[])for(const m of MIXES)for(const it of (r.mixes&&r.mixes[m])||[]){const ch=chainOf(it);const a=ch.find(c=>c.pid===orig),b=ch.find(c=>c.pid===alt);if(a&&b&&a.dose&&b.dose)return b.dose/a.dose}return 1};
  for(const po of S.po||[]){if(po.status==='cancelled')continue;for(const it of po.items||[]){if(it.cancelled)continue;const p=S.products.find(x=>x.id===it.pid);const pb=packBase(p);const owe=Number(it.packs||0)-Number(it.recvPacks||0);if(!pb||!(owe>1e-6))continue;const k=it.for||it.pid;const q=owe*pb/(it.for?ratio(it.for,it.pid):1);o[k]=(o[k]||0)+q}}
  return o}
function buyPlan(S){const c=cfg(S);const H=(Number(c.cycle)||14)+(Number(c.safety)||7);const t=todayStr();const {st}=stockAt(S,t,{last:'recorded'});
  const P=pool(S);const res={};const end={};
  for(const f of FARMS){const s={...st[f]};const sh={};for(let i=0;i<H;i++){const d0=addDays(t,i);if(i===0&&recOn(S,f,d0))continue;const r=dayUse(S,f,d0,s);for(const x of r.short)sh[x.pid]=(sh[x.pid]||0)+x.amt}res[f]=sh;end[f]=s}
  /* moves: cover a farm's short from another farm's leftover (same pid or an alt of the slot) */
  const moves=[];const slotAlts={};for(const r of S.recipe)for(const m of MIXES)for(const it of (r.mixes&&r.mixes[m])||[])slotAlts[it.pid]=chainOf(it).filter(c=>!c.old);/* v2: old stock (pre) is never moved between farms */
  for(const f of FARMS)for(const pid in res[f]){let need=res[f][pid];const chain=slotAlts[pid]||[{pid,dose:1}];const pd=chain[0].dose||1;
    for(const g of FARMS){if(g===f||need<=1e-6)continue;for(const c of chain){const left=end[g][c.pid];const gUses=res[g][c.pid]>0;if(!(left>1e-6)||gUses)continue;
      const p=S.products.find(x=>x.id===c.pid);const pb=packAt(p,f);const want=need*(c.dose||pd)/pd;let give=Math.min(left,want);const loose=p&&p.unit==='g';if(pb&&!loose){give=Math.floor(give/pb+1e-9)*pb;if(give<=0&&left>=pb)give=pb}else if(pb){give=Math.round(give/50)*50}if(give<=0)continue;give=Math.min(give,left);
      end[g][c.pid]-=give;need-=give*pd/(c.dose||pd);moves.push({pid:c.pid,from:g,to:f,qty:give,forPid:pid})}}
    res[f][pid]=Math.max(0,need)}
  /* pool counts against shortage first */
  const buys=[];const covered=[];const oo=onOrder(S);const pids=new Set();for(const f of FARMS)for(const k in res[f])if(res[f][k]>1e-6)pids.add(k);
  for(const pid of pids){const p=S.products.find(x=>x.id===pid);const pb=packBase(p);let tot=FARMS.reduce((a,f)=>a+(res[f][pid]||0),0);const fromPool=Math.min(tot,Math.max(0,P[pid]||0));tot-=fromPool;const fromOrder=Math.min(tot,Math.max(0,oo[pid]||0));tot-=fromOrder;
    const packs=pb?Math.ceil(tot/pb-1e-9):null;const alloc={};
    if(packs){const base=FARMS.reduce((a,f)=>a+(res[f][pid]||0),0)||1;const q={};let sum=0;for(const f of FARMS){q[f]=packs*(res[f][pid]||0)/base;alloc[f]=Math.floor(q[f]);sum+=alloc[f]}
      FARMS.slice().sort((a,b)=>(q[b]-alloc[b])-(q[a]-alloc[a])).slice(0,packs-sum).forEach(f=>alloc[f]++)}
    const hm=homeOf(S,pid);if(hm&&packs){for(const f of FARMS)alloc[f]=0;alloc[hm]=packs}
    if(tot<=1e-6&&fromOrder>0){covered.push({pid,fromPool,fromOrder});continue}
    buys.push({pid,packs,alloc,shortBase:tot,fromPool,fromOrder,noPack:!pb})}
  buys.sort((a,b)=>{const pa=S.products.find(x=>x.id===a.pid),pb2=S.products.find(x=>x.id===b.pid);return (pa?.name||'').localeCompare(pb2?.name||'')});
  return {H,moves,buys,covered,short:res}}
if(typeof module!=='undefined')module.exports={planDocOn,omitOn,activeOn,chainOf,imgId,onOrder,resolveDay,recOn,FARMS,MIXES,addDays,diffDays,todayStr,packBase,planOn,itemsOn,stockAt,pool,project,buyPlan,cfg,pidsUsed,leadOf,supplierOf,sprayDay,dripDay,dripOn,dayUse,ledger,homeOf,packAt,packWordAt,subBase};
