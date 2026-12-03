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
  return {...costReferences(next), quantity: next.quantity, realized: next.realized, realizedChange: next.realized - item.realized};
}
