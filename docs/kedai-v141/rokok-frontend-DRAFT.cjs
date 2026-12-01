'use strict';
// DRAFT ONLY: apply to a local copy of the combined release HTML for further work.
// Other order, combined purchase, history and stock routes remain unconverted.
const fs=require('node:fs');
const edits=[
  [
    "  const whPolicy=id=>{const p=WH?.policy?.find(x=>x.option_id===id);if(p)return p;",
    "  const dualUnitIds=new Set(['cd479642-6c04-4d12-bcb7-3d929b6cb8a1','a043f4e4-5e0b-4e0a-a1d3-3b324aa3ba24']);\n  const stockFactor=id=>dualUnitIds.has(id)?3:1;\n  const availableSaleQty=(b,id)=>Math.max(0,Math.floor((Number(b.on_hand)-Number(b.reserved))/stockFactor(id)));\n  const whPolicy=id=>{const p=WH?.policy?.find(x=>x.option_id===id);if(stockFactor(id)===3)return {...(p||{}),price_mode:'FIXED',fixed_sell:56};if(p)return p;"
  ],
  [
    "b.option_id===l.item_id&&Number(b.on_hand)-Number(b.reserved)>0&&(!(whSpecNeeded(it)||l.bottle_id)",
    "b.option_id===l.item_id&&availableSaleQty(b,l.item_id)>0&&(!(whSpecNeeded(it)||l.bottle_id)"
  ],
  [
    "bs.filter(b=>Number(b.on_hand)-Number(b.reserved)>=(l.bottle_id?1:Number(l.qty)))",
    "bs.filter(b=>availableSaleQty(b,l.item_id)>=(l.bottle_id?1:Number(l.qty)))"
  ],
  [
    "  function priorityStockPlan(ls){const rows=whPhysicalRows(ls.filter(l=>l.status==='REQUESTED')),remaining=new Map(),unique=new Map();let demand=0,cover=0;for(const l of rows){let q=l.bottle_id?1:Number(l.qty);demand+=q;for(const b of priorityStockBatches(l)){const n=Math.max(0,Number(b.on_hand)-Number(b.reserved));unique.set(b.id,n);if(!remaining.has(b.id))remaining.set(b.id,n);const take=Math.min(q,remaining.get(b.id));q-=take;cover+=take;remaining.set(b.id,remaining.get(b.id)-take);}}return {demand,cover,short:demand-cover,available:[...unique.values()].reduce((a,b)=>a+b,0)};}",
    "  function priorityStockPlan(ls){const rows=whPhysicalRows(ls.filter(l=>l.status==='REQUESTED')),remaining=new Map(),unique=new Map();let demand=0,cover=0;for(const l of rows){let q=l.bottle_id?1:Number(l.qty);demand+=q;for(const b of priorityStockBatches(l)){const n=availableSaleQty(b,l.item_id);unique.set(b.id,n);if(!remaining.has(b.id))remaining.set(b.id,n);if(l.salary_already_recorded&&remaining.get(b.id)<q)continue;const take=Math.min(q,remaining.get(b.id));q-=take;cover+=take;remaining.set(b.id,remaining.get(b.id)-take);}}return {demand,cover,short:demand-cover,available:[...unique.values()].reduce((a,b)=>a+b,0),factor:stockFactor(rows[0]?.item_id)};}"
  ],
  [
    "esc(value)+'</div></div>').join('')+'</div>';}",
    "esc(value)+(p.factor===3?' SET':'')+'</div></div>').join('')+'</div>';}"
  ],
  [
    "const l=ls[0],want=whPhysicalQty(ls);\n    DBuy=",
    "const l=ls[0],want=whPhysicalQty(ls)*stockFactor(l.item_id);\n    DBuy="
  ],
  [
    "const ls=detailSelected(),l=ls[0],want=whPhysicalQty(ls),q=Number(DBuy.actualQty),it=IT(l?.item_id),eligible=detailStockEligible(l),managed=!!l&&whManaged(l),batch=!!l&&(q>want||managed),partial=!!l&&!batch&&q<want;",
    "const ls=detailSelected(),l=ls[0],factor=stockFactor(l?.item_id),wantSets=whPhysicalQty(ls),want=wantSets*factor,q=Number(DBuy.actualQty),it=IT(l?.item_id),eligible=detailStockEligible(l),managed=!!l&&whManaged(l),batch=!!l&&(q>want||managed||factor===3),partial=!!l&&!batch&&q<want;"
  ],
  [
    "delivered=Math.min(q,want),surplus=Math.max(0,q-want),charges=",
    "delivered=Math.min(Math.floor(q/factor),wantSets),reservedPhysical=delivered*factor,surplus=Math.max(0,q-reservedPhysical),charges="
  ],
  [
    "const alloc=l?[{request_id:l.id,qty:delivered,",
    "const alloc=l&&delivered>0?[{request_id:l.id,qty:delivered,"
  ],
  [
    "return {ls,l,want,q,it,eligible,batch,partial,spec,cost,delivered,surplus,charges,alloc,error};",
    "return {ls,l,want,wantSets,factor,q,it,eligible,batch,partial,spec,cost,delivered,reservedPhysical,surplus,charges,alloc,error};"
  ],
  [
    "validQty?String(p.delivered):'—'",
    "validQty?(p.factor===3?p.delivered+' SET / '+p.reservedPhysical+' '+Z('bundles','捆'):String(p.delivered)):'—'"
  ],
  [
    "validQty?String(p.surplus):'—'",
    "validQty?String(p.surplus)+(p.factor===3?' '+Z('bundles','捆'):''):'—'"
  ],
  [
    "RM(p.charges-p.delivered*p.cost)",
    "RM(p.charges-p.reservedPhysical*p.cost)"
  ],
  [
    "label(l.bottle_id?'Buy price / bottle RM':'Buy price / unit RM',l.bottle_id?'每瓶买价 RM':'购入买价／件 RM')",
    "label(p.factor===3?'Buy price / bundle RM':l.bottle_id?'Buy price / bottle RM':'Buy price / unit RM',p.factor===3?'买价／捆 RM':l.bottle_id?'每瓶买价 RM':'购入买价／件 RM')"
  ],
  [
    "label('Actual purchased quantity','实际购买数量'),number(DBuy.actualQty",
    "label(p.factor===3?'Actual purchased bundles':'Actual purchased quantity',p.factor===3?'实际购买捆数':'实际购买数量'),number(DBuy.actualQty"
  ],
  [
    "label('Sell price / unit RM','工人卖价／件 RM'),fixed",
    "label(p.factor===3?'Sell price / SET RM':'Sell price / unit RM',p.factor===3?'工人卖价／SET RM':'工人卖价／件 RM'),fixed"
  ],
  [
    "esc(l.item)+' × '+p.want+'</b>",
    "esc(l.item)+' × '+(p.factor===3?p.wantSets+' SET / '+p.want+' '+Z('bundles','捆'):p.want)+'</b>"
  ],
  [
    "const first=bs[0],want=l.bottle_id?1:Number(l.qty),available=Number(first.on_hand)-Number(first.reserved);",
    "const first=bs[0],want=l.bottle_id?1:Number(l.qty),available=availableSaleQty(first,l.item_id);"
  ],
  [
    "wq(Math.min(want,available),Math.min(want,available));if(needSell(l)",
    "(stockFactor(l.item_id)===3?wf('qty','Number of SETs (1 SET = 3 bundles)','调货套数（1 SET = 3 捆）',Math.min(want,available),'number','min=\"1\" max=\"'+Math.min(want,available)+'\" step=\"1\" required'):wq(Math.min(want,available),Math.min(want,available)));if(needSell(l)"
  ],
  [
    "const max=Math.min(l.bottle_id?1:Number(l.qty),Number(b.on_hand)-Number(b.reserved));",
    "const max=Math.min(l.bottle_id?1:Number(l.qty),availableSaleQty(b,l.item_id));"
  ],
  [
    "p.qty>Math.min(l.qty,Number(b.on_hand)-Number(b.reserved))",
    "p.qty>Math.min(l.qty,availableSaleQty(b,l.item_id))"
  ]
];
function apply(s){for(const [a,b] of edits){if(s.split(a).length!==2)throw Error('Anchor changed: '+a.slice(0,100));s=s.replace(a,()=>b);}for(const m of s.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi))if(m[1].trim())new Function(m[1]);return s;}
if(require.main===module){const [input,output]=process.argv.slice(2);if(!input||!output||input===output)throw Error('Use separate input and output');fs.writeFileSync(output,apply(fs.readFileSync(input,'utf8')));}
module.exports={apply};
