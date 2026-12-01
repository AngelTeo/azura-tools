// Reference model only. No production database or payroll access.
// One instance per item; integer cents; delivery records cost at issue time.
function apply(s,e) {
 const state={...s,orders:{...s.orders},events:{...s.events}};
 if(state.events[e.id]){if(JSON.stringify(state.events[e.id])!==JSON.stringify(e))throw Error("Event conflict");return s;}
 if(!e.id)throw Error("Event ID required");
 const valid=n=>Number.isSafeInteger(n)&&n>0;
 const free=()=>state.packs-Object.values(state.orders).filter(x=>x.status==="READY").reduce((n,x)=>n+x.sets*3,0);
 if(e.type==="BUY"){
   if(!valid(e.packs)||!valid(e.costCents))throw Error("Invalid purchase");
   state.packs+=e.packs;state.valueCents+=e.packs*e.costCents;
 }else if(e.type==="RESERVE"){
   if(!valid(e.sets)||e.sets*3>free()||state.orders[e.order])throw Error("Invalid reservation");
   state.orders[e.order]={sets:e.sets,status:"READY"};
 }else if(e.type==="CANCEL"){
   const o=state.orders[e.order];if(!o||o.status!=="READY")throw Error("Invalid cancellation");
   state.orders[e.order]={...o,status:"CANCELLED"};
 }else if(e.type==="DELIVER"){
   const o=state.orders[e.order];if(!o||o.status!=="READY"||o.sets*3>state.packs||!valid(e.sellCents))throw Error("Invalid delivery");
   const packs=o.sets*3,cost=Math.round(state.valueCents*packs/state.packs),sales=e.sellCents*o.sets;
   state.packs-=packs;state.valueCents-=cost;state.salesCents+=sales;state.cogsCents+=cost;
   state.orders[e.order]={...o,status:"DELIVERED",costCents:cost,salesCents:sales};
 }else throw Error("Unknown event");
 state.events[e.id]=e;
 return state;
}

function tests(){
 const fresh=()=>({packs:0,valueCents:0,salesCents:0,cogsCents:0,orders:{},events:{}});
 const assert=(v,m)=>{if(!v)throw Error(m);};
 let s=fresh();let done=[];
 function test(name,fn){fn();done.push(name);}
 test("Two different purchase prices and remaining value",()=>{s=apply(s,{id:"b1",type:"BUY",packs:100,costCents:1750});s=apply(s,{id:"b2",type:"BUY",packs:50,costCents:1600});assert(s.packs===150&&s.valueCents===255000,"purchase totals");s=apply(s,{id:"r1",type:"RESERVE",order:"o1",sets:40});assert(s.packs===150&&s.salesCents===0,"reservation must not deduct stock or charge");s=apply(s,{id:"d1",type:"DELIVER",order:"o1",sellCents:5600});assert(s.packs===30&&s.valueCents===51000&&s.salesCents-s.cogsCents===20000,"sale");});
 test("One old pack plus two new packs",()=>{let x=fresh();x=apply(x,{id:"a",type:"BUY",packs:1,costCents:1750});x=apply(x,{id:"b",type:"BUY",packs:2,costCents:1600});x=apply(x,{id:"r",type:"RESERVE",order:"o",sets:1});x=apply(x,{id:"d",type:"DELIVER",order:"o",sellCents:5600});assert(x.packs===0&&x.valueCents===0&&x.cogsCents===4950,"pooled issue");});
 test("Reservation cancellation and insufficient stock",()=>{let x=fresh();x=apply(x,{id:"a",type:"BUY",packs:4,costCents:1750});x=apply(x,{id:"r",type:"RESERVE",order:"o",sets:1});let rejected=false;try{apply(x,{id:"r2",type:"RESERVE",order:"o2",sets:1});}catch{rejected=true;}assert(rejected,"oversell");x=apply(x,{id:"c",type:"CANCEL",order:"o"});assert(x.packs===4&&x.valueCents===7000&&x.salesCents===0,"cancel");});
 test("Retry is idempotent",()=>{let e={id:"d1",type:"DELIVER",order:"o1",sellCents:5600};assert(apply(s,e)===s,"duplicate delivery");});
 test("Replenishment uses remaining value, preserves historical cost",()=>{let x=apply(s,{id:"b3",type:"BUY",packs:30,costCents:1800});assert(x.packs===60&&x.valueCents===105000&&x.cogsCents===204000,"new weighted average");});
 test("Independent products",()=>{let x=apply(fresh(),{id:"blue",type:"BUY",packs:3,costCents:1500});assert(x.valueCents===4500&&s.valueCents===51000,"independent balances");});
 test("Rounding clears remaining value when stock exhausted",()=>{let x=fresh();x=apply(x,{id:"a",type:"BUY",packs:5,costCents:1700});x=apply(x,{id:"b",type:"BUY",packs:1,costCents:1701});x=apply(x,{id:"r",type:"RESERVE",order:"a",sets:1});x=apply(x,{id:"d",type:"DELIVER",order:"a",sellCents:5600});x=apply(x,{id:"r2",type:"RESERVE",order:"b",sets:1});x=apply(x,{id:"d2",type:"DELIVER",order:"b",sellCents:5600});assert(x.valueCents===0&&x.cogsCents===10201,"rounding");});
 return done;
}

console.log(tests());
