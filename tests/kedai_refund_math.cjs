// Read-only regression test. Run from repository root: node tests/kedai_refund_math.cjs
// Exercises actual frontend source. No database connection; not transaction acceptance.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const h = fs.readFileSync('OPR/KedaiRuncit.html','utf8');
const lines = h.split('\n');
const defs = ['refundOffset','refundSplit','refundTotals','refundAvailable','refundCandidates']
  .map(name => {const s=lines.find(l=>l.includes('const '+name+'='));assert.ok(s,'Missing '+name);return s;}).join('\n');
const results = new Function('assert', defs + `
const results=[];
for(const [name,amount,due,offset,company] of [
 ['before reimbursement',20,100,20,0],['partially reimbursed',20,40,20,0],
 ['excess after partial reimbursement',50,40,40,10],['fully reimbursed',20,0,0,20],
 ['one-cent boundary',.03,.02,.02,.01]
]){const r=refundSplit(amount,due);assert.deepEqual(r,{offset,company},name);results.push(name);}
const p={id:'fixture',amount:100,gross_amount:120,warehouse_linked:false,source:'MGMT',purpose:'PURCHASE',reimbursement_due:100,reimbursed_amount:0};
const m={payments:[p,{...p,id:'warehouse',warehouse_linked:true}],refund_promises:[{payment_id:p.id,order_id:null,remaining:15},{payment_id:'unrelated',order_id:null,remaining:5}]};
assert.equal(refundAvailable(m,p),85);results.push('promise counted once');
assert.deepEqual(refundCandidates(m).map(p=>p.id),['fixture']);results.push('warehouse route separation');
assert.equal(refundOffset({recipient:'COMPANY',amount:20}),0);results.push('company receipt has no payer offset');
assert.equal(refundOffset({recipient:'PAYER',amount:50,advance_offset:40}),40);results.push('explicit offset retained');
return results;
`)(assert);
console.log('PASS: '+results.length+' frontend calculation checks');
for(const s of results) console.log('PASS: '+s);
