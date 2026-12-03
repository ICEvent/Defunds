import test from 'node:test';
import assert from 'node:assert/strict';
import {costReferences,previewTrade,unitPrice,tradeHistoryReferences} from '../src/frontend/src/lib/portfolio/investment-cost.js';
const item={quantity:100000000n,cost:170000n,realized:20000n,metadata:{decimals:8}};
test('reentry retains lifetime profit',()=>{
 assert.deepEqual(costReferences(item),{average:170000n,breakEven:150000n,netCapital:150000n});
});
test('partial sale includes fee and releases pooled cost',()=>{
 const p=previewTrade(item,'sell',25000000n,45000n,100n);
 assert.equal(p.realizedChange,2400n);
 assert.equal(p.average,170000n);
 assert.equal(p.quantity,75000000n);
});
test('full exit and reentry retain realized gains',()=>{
 const p=previewTrade(item,'sell',item.quantity,180000n);
 assert.equal(p.average,null);
 assert.equal(p.breakEven,null);
 assert.equal(p.realized,30000n);
 const next=previewTrade({...item,quantity:0n,cost:0n,realized:p.realized},'buy',100000000n,160000n,100n);
 assert.equal(next.average,160100n);
 assert.equal(next.breakEven,130100n);
});
test('round break-even upward and floor negative threshold at zero',()=>{
 assert.equal(costReferences({quantity:3n,cost:10n,realized:0n,metadata:{decimals:0}}).breakEven,4n);
 assert.equal(costReferences({...item,realized:180000n}).breakEven,0n);
 assert.equal(unitPrice(0n,0n,8),null);
});
test('reject invalid trades',()=>{
 assert.throws(()=>previewTrade(item,'sell',item.quantity+1n,1n));
 assert.throws(()=>previewTrade(item,'buy',1n,0n));
 assert.throws(()=>previewTrade(item,'buy',1n,1n,-1n));
});

test('cycles preserve last sell after reentry',()=>{
 const event=(side,amount,at)=>({at,operation:{record:{action:{[side]:{quantity:100000000n,amount,fee:0n}}}}});
 const r=tradeHistoryReferences([event('buy',160000n,1n),event('sell',180000n,2n),event('buy',170000n,3n)],8);
 assert.equal(r.cycles.length,2);
 assert.equal(r.cycles[0].realized,20000n);
 assert.equal(r.cycles[0].end,2n);
 assert.equal(r.cycles[1].end,null);
 assert.equal(r.lastBuy.price,170000n);
 assert.equal(r.lastSell.price,180000n);
 assert.equal(r.cost,170000n);
});
test('incomplete sale history is rejected',()=>{
 assert.throws(()=>tradeHistoryReferences([{at:1n,operation:{record:{action:{sell:{quantity:1n,amount:1n,fee:0n}}}}}],8));
});

test('opening cost is not a historical buy',()=>{
 const r=tradeHistoryReferences([{at:1n,operation:{record:{action:{opening:{quantity:250000000n,amount:400000n,locationId:1n}}}}}],8);
 assert.equal(r.lastBuy,null);
 assert.equal(r.cost,400000n);
 assert.equal(r.cycles[0].invested,400000n);
 assert.equal(unitPrice(r.cost,r.quantity,8),160000n);
});

import {replayInvestment} from '../src/frontend/src/lib/portfolio/investment.js';
test('multi-wallet opening and sale agree with pooled replay',()=>{
 const events=[{id:'1',at:1n,kind:'opening',account:'a',quantity:100n,amount:1600n},{id:'2',at:2n,kind:'opening',account:'b',quantity:50n,amount:900n},{id:'3',at:3n,kind:'sell',account:'b',quantity:50n,amount:1000n}];
 const r=replayInvestment(events);
 assert.equal(r.cost,1667n);assert.equal(r.realized,167n);
 assert.throws(()=>replayInvestment([...events,{id:'4',at:4n,kind:'opening',account:'c',quantity:1n,amount:1n}]));
 assert.throws(()=>replayInvestment([events[0],{...events[1],account:'a'}]));
});

import {precisePrice,preciseReferences} from '../src/frontend/src/lib/portfolio/investment-cost.js';
test('sub-cent prices remain visible',()=>{
 assert.equal(precisePrice(3456n,1000000n,2),34560000n);
 assert.equal(preciseReferences({quantity:3n,cost:1n,realized:0n,metadata:{decimals:0}}).breakEven,33333334n);
});
test('preview rejects oversized amounts',()=>{
 assert.throws(()=>previewTrade(item,'buy',1n,10n**37n));
});
