// Exact atomic-unit cost references. Prices use settlement currency atoms per whole asset.
export function unitPrice(amount, quantity, decimals) {
  return quantity > 0n ? amount * 10n ** BigInt(decimals) / quantity : null;
}
export function costReferences(item) {
  const {quantity, cost, realized, metadata} = item;
  const scale = 10n ** BigInt(metadata.decimals);
  const net = cost - realized;
  return {
    average: unitPrice(cost, quantity, metadata.decimals),
    breakEven: quantity === 0n ? null : net <= 0n ? 0n : (net * scale + quantity - 1n) / quantity,
    netCapital: net
  };
}
export function previewTrade(item, side, quantity, amount, fee = 0n) {
  if (![quantity, amount, fee].every(v => typeof v === 'bigint' && v >= 0n) || quantity === 0n)
    throw new Error('Enter valid quantity, total amount and fee');
  const max=10n**36n;
  if(side==='buy'&&(quantity>max||amount+fee>max||item.quantity+quantity>max||item.cost+amount+fee>max)||side==='sell'&&(amount>max||fee>max))throw new Error('Amount exceeds journal limit');
  let next = {...item};
  if (side === 'buy') {
    if (amount === 0n) throw new Error('Purchase amount must be positive');
    next.quantity += quantity;
    next.cost += amount + fee;
  } else if (side === 'sell') {
    if (quantity > item.quantity) throw new Error('Insufficient holding');
    const released = quantity === item.quantity ? item.cost : item.cost * quantity / item.quantity;
    next.quantity -= quantity;
    next.cost -= released;
    next.realized += amount - fee - released;
  } else throw new Error('Unknown trade side');
  return {...costReferences(next), precise:preciseReferences(next), quantity: next.quantity, realized: next.realized, realizedChange: next.realized - item.realized};
}

 // Replay complete, ascending journal history; never infer cycles from a partial page.
export function tradeHistoryReferences(events, decimals) {
  let quantity=0n, cost=0n, cycle=null, lastBuy=null, lastSell=null;
  const cycles=[];
  for (const e of events) {
    const a=e.operation?.record?.action;
    if (!a) continue;
    if ('buy' in a || 'opening' in a) {
      const t=a.buy??a.opening;
      if(quantity===0n){cycle={start:e.at,end:null,invested:0n,realized:0n};cycles.push(cycle);}
      quantity+=t.quantity;cost+=t.amount+(t.fee??0n);cycle.invested+=t.amount+(t.fee??0n);
      if('buy' in a)lastBuy={price:unitPrice(t.amount,t.quantity,decimals),precise:precisePrice(t.amount,t.quantity,decimals),at:e.at};
    } else if ('sell' in a) {
      const t=a.sell;
      if(!cycle || t.quantity>quantity || t.quantity===0n)throw new Error('Incomplete trade history');
      const released=t.quantity===quantity?cost:cost*t.quantity/quantity;
      quantity-=t.quantity;cost-=released;cycle.realized+=t.amount-t.fee-released;
      lastSell={price:unitPrice(t.amount,t.quantity,decimals),precise:precisePrice(t.amount,t.quantity,decimals),at:e.at};
      if(quantity===0n){cycle.end=e.at;cycle=null;}
    }
  }
  return {lastBuy,lastSell,cycles,quantity,cost};
}

 // Display precision is independent of the settlement amount precision.
export const PRICE_EXTRA_DECIMALS=8;
export function precisePrice(amount,quantity,decimals,roundUp=false){
  if(quantity===0n)return null;
  const numerator=amount*10n**BigInt(decimals+PRICE_EXTRA_DECIMALS);
  return roundUp?(numerator+quantity-1n)/quantity:numerator/quantity;
}
export function preciseReferences(item){
  const net=item.cost-item.realized;
  return {average:precisePrice(item.cost,item.quantity,item.metadata.decimals),
    breakEven:precisePrice(net>0n?net:0n,item.quantity,item.metadata.decimals,true)};
}
