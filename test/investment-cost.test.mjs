import test from 'node:test';
import assert from 'node:assert/strict';
import {costReferences,previewTrade,unitPrice} from '../src/frontend/src/lib/portfolio/investment-cost.js';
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
