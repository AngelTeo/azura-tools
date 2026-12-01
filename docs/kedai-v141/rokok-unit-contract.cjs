'use strict';
// Development-only dual-unit contract. This is not connected to a production database.
// Requests and payroll are whole SETs. Inventory and purchase prices are physical bundles.
const SET_IDS=new Set(['cd479642-6c04-4d12-bcb7-3d929b6cb8a1','a043f4e4-5e0b-4e0a-a1d3-3b324aa3ba24']);
const factor=id=>SET_IDS.has(id)?3:1;
function whole(n){if(!Number.isSafeInteger(n)||n<0)throw Error('Invalid quantity');return n}
function cents(n){if(!Number.isSafeInteger(n)||n<0)throw Error('Invalid money in cents');return n}
function available(batch){const q=whole(batch.onHand)-whole(batch.reserved);if(q<0)throw Error('Over-reserved stock');return q}
function planPurchase({id,requestedSets,boughtBundles,buyCents,saleCents,oldSalary=false}){
 const f=factor(id),want=whole(requestedSets),q=whole(boughtBundles),cost=cents(buyCents),sell=f===3?5600:cents(saleCents);
 if(want===0||q===0||cost===0)throw Error('Positive quantity and actual cost required');
 const deliver=Math.min(want,Math.floor(q/f));
 if(oldSalary&&deliver!==want)throw Error('Original salary-linked request cannot be split');
 return {saleQty:deliver,stockQty:deliver*f,extra:q-deliver*f,remaining:want-deliver,payment:q*cost,cost:deliver*f*cost,charge:deliver*sell,margin:deliver*(sell-f*cost)};
}
function reserve({id,requestedSets,selectedSets,batch,oldSalary=false}){
 const f=factor(id),want=whole(requestedSets),q=whole(selectedSets),n=q*f;
 if(q<1||q>want||n>available(batch)||oldSalary&&q!==want)throw Error('Invalid reservation');
 return {...batch,reserved:batch.reserved+n,requestQty:q,allocQty:n,buyCostPerSale:f*cents(batch.unitCents)};
}
function hand({id,requestQty,allocationQty,batch,saleCents,originalSalaryCents=null,cash=false}){
 const f=factor(id),q=whole(requestQty),a=whole(allocationQty),sell=f===3?5600:cents(saleCents);
 if(q===0||a!==q*f||a>batch.reserved||a>batch.onHand)throw Error('Invalid legacy or insufficient allocation');
 const charge=q*sell;
 if(originalSalaryCents!==null&&originalSalaryCents!==charge)throw Error('Original salary inconsistent: reconcile');
 if(originalSalaryCents!==null&&cash)throw Error('Original salary already exists');
 return {onHand:batch.onHand-a,reserved:batch.reserved-a,cost:a*cents(batch.unitCents),charge,additionalSalary:cash||originalSalaryCents!==null?0:charge,cashCollected:cash?charge:0};
}
module.exports={factor,available,planPurchase,reserve,hand};
