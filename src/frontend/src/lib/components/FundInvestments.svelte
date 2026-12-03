<script>
  import FormDialog from './common/FormDialog.svelte';
  function bookable(l){return l.enabled && !('multiChainWallet' in l.kind) && (!('walletAccount' in l.kind)||locations.some(p=>p.id===l.kind.walletAccount.parentId&&p.enabled));}
  import { onDestroy, tick } from 'svelte';
  import { costReferences, unitPrice, previewTrade, tradeHistoryReferences, precisePrice, preciseReferences, PRICE_EXTRA_DECIMALS } from '$lib/portfolio/investment-cost';
  import InvestmentStrategy from './InvestmentStrategy.svelte';
  import { parseUnits, formatUnits } from '$lib/portfolio/amount';
  import { definitionKey } from '$lib/portfolio/locations';
  export let backend, fundId, principalText = '', refreshToken = 0;
  let strategy={policy:[],policies:[],decisions:[]};
  export let items=[];
  let locations=[], currencies=[], definitions=[], canWrite=false;
  let loading=false,busy=false,error='',success='',context,epoch=0,active=true,pending=null;
  let form='',selected=null,history=[],historyFor=null,formElement,historyHeading,returnFocus;
  let historyVisible=false;
  const actions = {create:'New investment', opening:'Set opening cost', buy:'Buy / add', sell:'Sell', valuation:'Value holding', income:'Income', expense:'Expense', transfer:'Transfer'};
  let name='',definitionId='',currencyId='',locationId='',targetId='',quantity='',amount='',fee='0',source='',note='';
  onDestroy(()=>{active=false;epoch++;});
  $: if(backend&&principalText&&(context?.backend!==backend||context?.fundId!==fundId||context?.principalText!==principalText||context?.refresh!==refreshToken)){
    context={backend,fundId,principalText,refresh:refreshToken};void load();
  }
  $: if((!backend||!principalText)&&context){epoch++;context=null;items=[];locations=[];currencies=[];definitions=[];canWrite=false;form='';selected=null;history=[];historyFor=null;historyVisible=false;pending=null;error='';success='';loading=false;}
  $: definition=definitions.find(d=>d.key===definitionId);
  $: currency=currencies.find(c=>c.id===currencyId);
  $: matching=definition&&currency?items.filter(i=>definitionKey(i.metadata.definition)===definition.key&&i.metadata.currencyId===currency.id):[];
  let separateConfirmed=false;
  function unwrap(r){if('err'in r)throw new Error(r.err);return r.ok;}
  function money(value,item){return value===null?'Awaiting valuation':`${formatSigned(value,item.metadata.moneyDecimals)} ${item.metadata.currency}`;}
  function formatSigned(value,decimals){return value<0n?`−${formatUnits(-value,decimals)}`:formatUnits(value,decimals);}
  function value(item){return item.quantity===0n?0n:item.valuation[0]?.amount??null;}
  function unrealized(item){const v=value(item);return v===null?null:v-item.cost;}
  function total(item){const u=unrealized(item);return u===null?null:item.realized+u;}
  function preciseText(price,item){return price===null?'—':formatUnits(price,item.metadata.moneyDecimals+PRICE_EXTRA_DECIMALS)+' '+item.metadata.currency+' / '+item.metadata.unit;}
  function priceText(price,item){return price===null?'—':money(price,item)+' / '+item.metadata.unit;}
  function tradePreview(item,side,q,a,f,loc){
    try{
      const m=item.metadata, qty=parseUnits(q,m.decimals);
      if(side==='sell' && qty>(item.accounts.find(x=>x.locationId.toString()===loc)?.quantity??0n))throw new Error('Insufficient location holding');
      return {result:previewTrade(item,side,qty,parseUnits(a,m.moneyDecimals),parseUnits(f||'0',m.moneyDecimals))};
    }catch(e){return {error:e.message};}
  }
  $: preview=selected&&['buy','sell'].includes(form)&&quantity&&amount?tradePreview(selected,form,quantity,amount,fee,locationId):null;
  function locationName(id){return locations.find(l=>l.id===id)?.name??`Location #${id}`;}
  function date(at){return new Date(Number(at/1000000n)).toLocaleString();}
  async function load(){
    const version=++epoch;loading=true;error='';items=[];locations=[];currencies=[];definitions=[];canWrite=false;form='';selected=null;history=[];historyFor=null;historyVisible=false;pending=null;
    const actor=backend,id=fundId;
    try{
      const [list,p,s]=await Promise.all([actor.listFundInvestments(id,0n,100n),actor.getFundLocationPortfolio(id),actor.getFundInvestmentStrategy(id)]);
      const all=unwrap(list),portfolio=unwrap(p);
      if(!active||version!==epoch)return;
      strategy=unwrap(s);items=all;locations=portfolio.locations;currencies=portfolio.currencies;canWrite=portfolio.canWrite;
      const defs=currencies.map(c=>({key:`currency:${c.id}`,definition:{currency:c.id},name:c.name,unit:c.symbol,decimals:c.decimals}));
      const seen=new Set(defs.map(d=>d.key));
      for(const p of portfolio.positions){const key=definitionKey(p.definition);if(!seen.has(key)&&!p.asset.archived){seen.add(key);defs.push({key,definition:p.definition,name:p.name,unit:p.unit,decimals:p.decimals});}}
      definitions=defs;
    }catch(e){if(active&&version===epoch)error=e.message||'Unable to load investments; check backend deployment';}
    finally{if(active&&version===epoch)loading=false;}
  }
  function closeEntry(){
    form='';pending=null;error='';
    returnFocus?.focus();
  }
  function closeHistory(){
    historyVisible=false;
    returnFocus?.focus();
  }
  async function open(kind,item=null,trigger=null){
    if(trigger) returnFocus=trigger;
    historyVisible=false;
    form=kind;selected=item;separateConfirmed=false;error='';success='';pending=null;name='';note='';source='';quantity='';amount='';fee='0';
    definitionId=definitions[0]?.key??'';currencyId=currencies.find(c=>c.enabled)?.id??'';
    locationId=(kind==='sell'||kind==='transfer'?item?.accounts.find(a=>a.quantity>0n)?.locationId:locations.find(l=>bookable(l)&&(kind!=='opening'||!item.accounts.some(a=>a.locationId===l.id&&a.quantity>0n)))?.id)?.toString()??'';
    targetId='';await tick();formElement?.querySelector('input,select,textarea')?.focus();
  }
  async function submit(addAnother=false){
    if(typeof addAnother!=='boolean')addAnother=false;
    try{
      let operation;
      if(form==='create'){
        if(matching.length&&!separateConfirmed)throw new Error('Reuse an existing investment or confirm a separate strategy');
        if(!definition||!currency)throw new Error('Choose an asset and settlement currency');
        operation={create:{name:name.trim(),definition:definition.definition,assetName:definition.name,unit:definition.unit,decimals:definition.decimals,currencyId:currency.id,currency:currency.symbol,moneyDecimals:currency.decimals}};
      }else{
        const m=selected.metadata;let action;
        if(form==='opening')action={opening:{locationId:BigInt(locationId),quantity:parseUnits(quantity,m.decimals),amount:parseUnits(amount,m.moneyDecimals)}};
        else if(form==='buy'||form==='sell')action={[form]:{locationId:BigInt(locationId),quantity:parseUnits(quantity,m.decimals),amount:parseUnits(amount,m.moneyDecimals),fee:parseUnits(fee||'0',m.moneyDecimals)}};
        else if(form==='income')action={income:{amount:parseUnits(amount,m.moneyDecimals),fee:parseUnits(fee||'0',m.moneyDecimals)}};
        else if(form==='expense')action={expense:parseUnits(amount,m.moneyDecimals)};
        else if(form==='transfer')action={transfer:{from:BigInt(locationId),to:BigInt(targetId),quantity:parseUnits(quantity,m.decimals),fee:parseUnits(fee||'0',m.moneyDecimals)}};
        else if(form==='valuation')action={valuation:{amount:parseUnits(amount,m.moneyDecimals),source:source.trim()}};
        else throw new Error('Unknown action');
        operation={record:{id:selected.id,expectedRevision:selected.revision,action,note:note.trim()}};
      }
      const key=JSON.stringify(operation,(_,v)=>typeof v==='bigint'?v.toString():v);
      if(pending?.key!==key)pending={key,id:crypto.randomUUID()};
      const version=epoch;busy=true;error='';
      try{const saved=unwrap(await backend.writeFundInvestment(fundId,pending.id,operation));if(!active||version!==epoch)return;await load();if(!active||epoch!==version+1)return;success=error?'':'Investment saved';if(addAnother&&!error&&canWrite){const fresh=items.find(i=>i.id===saved.id);if(fresh&&locations.some(l=>bookable(l)&&!fresh.accounts.some(a=>a.locationId===l.id))){await open('opening',fresh);success='Opening cost saved; add another location';}}}
      catch(e){if(active&&version===epoch)error=e.message||'Unable to save; retry with the same values';}
      finally{if(active)busy=false;}
    }catch(e){error=e.message;}
  }
  let references=null;
  $: if(!historyFor) references=null;
  async function showHistory(item,trigger){
    const version=epoch;busy=true;error='';
    try{const actor=backend,id=fundId;
      const all=[];let cursor=0n;
      for(let page=0;page<21;page++){
        const batch=unwrap(await actor.listFundInvestmentHistory(id,item.id,cursor,100n));
        if(!active||version!==epoch)return;
        for(const e of batch){if(e.id<=cursor)throw new Error('Invalid history order');cursor=e.id;all.push(e);}
        if(batch.length<100)break;
        if(page===20)throw new Error('History exceeds supported limit');
      }
      const refs=tradeHistoryReferences(all,item.metadata.decimals);
      if(BigInt(all.length)!==item.revision||refs.quantity!==item.quantity||refs.cost!==item.cost)throw new Error('Investment changed; refresh before viewing cost history');
      returnFocus=trigger;
      form='';pending=null;
      historyFor=item;history=all;references=refs;historyVisible=true;
      await tick();
      historyHeading?.focus();
    }
    catch(e){if(active&&version===epoch)error=e.message;}
    finally{if(active)busy=false;}
  }
  function tradePlot(events,item){
    const points=events.flatMap(e=>{
      const a=e.operation?.record?.action;
      const side=a&&('buy' in a?'buy':'sell' in a?'sell':null);
      if(!side)return [];
      const t=a[side],price=precisePrice(t.amount,t.quantity,item.metadata.decimals);
      return price===null?[]:[{id:e.id,side,price,at:e.at}];
    });
    if(!points.length)return [];
    const low=points.reduce((v,p)=>p.price<v?p.price:v,points[0].price);
    const high=points.reduce((v,p)=>p.price>v?p.price:v,points[0].price);
    const first=points[0].at,last=points.at(-1).at;
    return points.map((p,i)=>({...p,x:20+(last===first?(points.length===1?180:360*i/(points.length-1)):Number((p.at-first)*36000n/(last-first))/100),y:high===low?80:140-Number((p.price-low)*12000n/(high-low))/100}));
  }
  $: plot=historyFor?tradePlot(history,historyFor):[];
  function eventText(e){
    if('create'in e.operation)return 'Investment created';
    const a=e.operation.record.action,m=historyFor.metadata,kind=Object.keys(a)[0],v=a[kind];
    if(kind==='opening')return `Opening cost · ${formatUnits(v.quantity,m.decimals)} ${m.unit} · ${money(v.amount,historyFor)} · ${locationName(v.locationId)}`;
    if(kind==='buy'||kind==='sell')return `${kind==='buy'?'Buy':'Sell'} · ${formatUnits(v.quantity,m.decimals)} ${m.unit} · ${money(v.amount,historyFor)} · unit price ${preciseText(precisePrice(v.amount,v.quantity,m.decimals),historyFor)} · fee ${money(v.fee,historyFor)} · ${locationName(v.locationId)}`;
    if(kind==='transfer')return `Transfer · ${formatUnits(v.quantity,m.decimals)} ${m.unit} · ${locationName(v.from)} → ${locationName(v.to)} · fee ${money(v.fee,historyFor)}`;
    if(kind==='expense')return `Expense · ${money(v,historyFor)}`;
    if(kind==='income')return `Income · ${money(v.amount,historyFor)} · fee ${money(v.fee,historyFor)}`;
    return `Valuation · ${money(v.amount,historyFor)} · ${v.source}`;
  }
</script>
<section class="mt-6 rounded-2xl border border-slate-200 bg-white p-4 text-slate-950 shadow-sm sm:p-6" aria-labelledby="investment-heading">
  <header class="flex flex-wrap items-start justify-between gap-4">
    <div>
      <h2 id="investment-heading" class="text-xl font-semibold">Investments</h2>
      <p class="mt-1 text-sm text-slate-500">Manual journal for tracking investment costs and returns.</p>
    </div>
    <div class="flex flex-wrap gap-2">
      <button class="button" disabled={busy||loading} on:click={load}>Refresh investments</button>
      {#if canWrite}<button class="button primary" disabled={busy||loading} on:click={(event)=>open('create',null,event.currentTarget)}>+ Add investment</button>{/if}
    </div>
  </header>
  {#if error&&!form}<p role="alert" class="mt-3 rounded-xl bg-rose-50 p-3 text-sm text-rose-800">{error}</p>{/if}
  {#if success}<p role="status" class="mt-3 text-sm text-emerald-700">{success}</p>{/if}
  <details class="mt-6 rounded-xl border border-slate-200 p-4">
    <summary>Strategy, analysis &amp; decisions</summary>
    {#if !loading}
      {#key `${fundId}:${principalText}:${epoch}`}
        <InvestmentStrategy {backend} {fundId} {items} {strategy} {canWrite} on:saved={load}/>
      {/key}
    {/if}
  </details>
  {#if form&&canWrite}
    <FormDialog label={actions[form]} {busy} dismiss={closeEntry}>
    <form bind:this={formElement} aria-label="Investment entry" on:submit|preventDefault={()=>submit()}>
      <h3 class="font-semibold">{actions[form]}{#if selected} · {selected.metadata.name}{/if}</h3>
      {#if error}<p role="alert" class="mt-3 rounded-xl bg-rose-50 p-3 text-sm text-rose-800">{error}</p>{/if}
      <fieldset disabled={busy} class="mt-3 grid gap-3 sm:grid-cols-2">
        {#if form==='create'}
          <label>Investment name<input required maxlength="120" bind:value={name}/></label>
          <label>Investment asset<select aria-label="Investment asset" required bind:value={definitionId}>{#each definitions as d}<option value={d.key}>{d.name} · {d.unit}</option>{/each}</select></label>
          <label>Settlement currency<select aria-label="Settlement currency" required bind:value={currencyId}>{#each currencies.filter(c=>c.enabled) as c}<option value={c.id}>{c.symbol} · {c.id}</option>{/each}</select></label>
        {:else}
          {#if ['opening','buy','sell','transfer'].includes(form)}<label>Investment location<select aria-label="Investment location" required bind:value={locationId}><option value="" disabled>Choose location</option>{#each locations.filter(l=>['buy','opening'].includes(form)?bookable(l)&&(form!=='opening'||!selected.accounts.some(a=>a.locationId===l.id&&a.quantity>0n)):selected.accounts.some(a=>a.locationId===l.id&&a.quantity>0n)) as l}<option value={l.id.toString()}>{l.name}</option>{/each}</select></label><label>Investment quantity ({selected.metadata.unit})<input required inputmode="decimal" bind:value={quantity}/></label>{/if}
          {#if form==='transfer'}<label>Destination location<select aria-label="Destination location" required bind:value={targetId}><option value="" disabled>Choose destination</option>{#each locations.filter(l=>bookable(l)&&l.id.toString()!==locationId) as l}<option value={l.id.toString()}>{l.name}</option>{/each}</select></label>{:else}<label>{form==='valuation'?'Total holding value':form==='opening'?'Known total historical cost':'Investment amount'} ({selected.metadata.currency})<input required inputmode="decimal" bind:value={amount}/></label>{/if}
          {#if ['buy','sell','income','transfer'].includes(form)}<label>Investment fee ({selected.metadata.currency})<input required inputmode="decimal" bind:value={fee}/></label>{/if}
          {#if form==='valuation'}<label>Valuation source<input required maxlength="500" bind:value={source}/></label>{/if}
          <label class="sm:col-span-2">Investment note<textarea required={form==='opening'} maxlength="2000" bind:value={note}></textarea></label>
        {/if}
      </fieldset>
      {#if form==='create'&&matching.length}<div class="mt-3 rounded-xl bg-amber-50 p-3 text-sm"><p>Existing cost journals for this asset and currency. Reuse one to retain lifetime gains.</p>{#each matching as existing}<button type="button" class="button mt-2" on:click={()=>open('buy',existing)}>Reuse {existing.metadata.name}</button>{/each}<label class="mt-2"><span><input type="checkbox" style="width:auto" bind:checked={separateConfirmed}/> Create a separate strategy with independent cost history</span></label></div>{/if}
      {#if form==='opening'}<p class="mt-3 text-sm text-amber-800">Enter existing holdings and their known historical cost including acquisition fees. This is not a new purchase. Unknown cost must not be entered as zero. Explain the source in the note. Available before any non-opening journal entry. Use Save & add another location to initialize additional wallets, or reopen Investment history. Each location can be initialized once; no Portfolio balances change.</p>{/if}
      {#if preview}
        <div class="mt-3 rounded-xl bg-slate-50 p-3 text-sm" aria-live="polite">
          <h4 class="font-semibold">Trade preview</h4>
          {#if preview.error}<p class="text-rose-700">{preview.error}</p>{:else}
            <p>New average cost: {preciseText(preview.result.precise.average,selected)}</p>
            <p>New lifetime break-even: {preciseText(preview.result.precise.breakEven,selected)}</p>
            <p>Realized P/L change: {money(preview.result.realizedChange,selected)}</p>
            <p>Lifetime realized P/L: {money(preview.result.realized,selected)}</p>
          {/if}
        </div>
      {/if}
      <p class="mt-3 text-xs text-slate-500">Saved entries update the journal only. Purchase fees increase cost, and other fees reduce realized P/L. Enter fees in the settlement currency.</p>
      <div class="mt-3 flex flex-wrap gap-2"><button type="submit" class="button primary" disabled={busy}>{busy?'Saving…':'Save investment'}</button>{#if form==='opening'}<button type="button" class="button" disabled={busy} on:click={()=>{if(formElement.reportValidity())void submit(true);}}>Save &amp; add another location</button>{/if}<button type="button" class="button" disabled={busy} on:click={closeEntry}>Cancel investment</button></div>
    </form>
    </FormDialog>
  {/if}
  {#if historyVisible&&historyFor}<div class="mt-5 rounded-xl border border-slate-200 p-4">
    <div class="flex flex-wrap items-center justify-between gap-2">
      <h3 bind:this={historyHeading} tabindex="-1" class="break-words font-semibold">Investment history · {historyFor.metadata.name}</h3>
      <button class="button" on:click={closeHistory}>Close history</button>
    </div>{#if references}
    <div class="mt-3 rounded-xl bg-slate-50 p-3 text-sm">
      <p>Last buy: {preciseText(references.lastBuy?.precise??null,historyFor)} {references.lastBuy?date(references.lastBuy.at):''}</p>
      <p>Last sell: {preciseText(references.lastSell?.precise??null,historyFor)} {references.lastSell?date(references.lastSell.at):''}</p>
      {#if plot.length}
      <h4 class="mt-3 font-semibold">Recorded execution prices (recording dates)</h4>
      <svg viewBox="0 0 400 180" class="w-full max-w-xl" role="img" aria-label="Historical recorded buy and sell prices">
        <path d="M20 20 V140 H380" fill="none" stroke="#94a3b8"/>
        <polyline points={plot.map(p=>p.x+','+p.y).join(' ')} fill="none" stroke="#94a3b8" stroke-width="1.5"/>
        {#each plot as p (p.id)}<circle cx={p.x} cy={p.y} r="4" fill={p.side==='buy'?'#2563eb':'#059669'}><title>{p.side} · {date(p.at)} · {preciseText(p.price,historyFor)}</title></circle>{/each}
      <text x="20" y="158" font-size="9" fill="#475569">{new Date(Number(plot[0].at/1000000n)).toLocaleDateString()}</text><text x="380" y="158" text-anchor="end" font-size="9" fill="#475569">{new Date(Number(plot.at(-1).at/1000000n)).toLocaleDateString()}</text>
      </svg>
      <p class="text-xs text-slate-500">Price range: {preciseText(plot.reduce((v,p)=>p.price<v?p.price:v,plot[0].price),historyFor)} – {preciseText(plot.reduce((v,p)=>p.price>v?p.price:v,plot[0].price),historyFor)}</p>
      <p class="text-xs text-slate-500">Blue: buy · Green: sell. Recorded transaction prices only, not market history. Dates and exact prices are listed below.</p>
      {/if}
      <h4 class="mt-3 font-semibold">Investment cycles</h4>
      {#each references.cycles as cycle,i}
        <p class="mt-2">Cycle {i+1} · {date(cycle.start)} – {cycle.end===null?'Open':date(cycle.end)} · Acquisition cost {money(cycle.invested,historyFor)} · Realized trade P/L {money(cycle.realized,historyFor)}</p>
      {/each}
      <p class="text-xs text-slate-500">Cycle trade P/L excludes standalone income, expenses and transfer fees; lifetime P/L includes them.</p>
    </div>
    {/if}<ol class="mt-3 space-y-3 text-sm">{#each [...history].reverse() as e (e.id)}<li class="break-words"><strong>{eventText(e)}</strong><p class="text-xs text-slate-500">{date(e.at)} · {e.performedBy.toText()}</p>{#if 'record'in e.operation}<p>{e.operation.record.note}</p>{/if}</li>{/each}</ol></div>{/if}
  {#if loading}
    <p class="py-6">Loading investments…</p>
  {:else}
    <div class="mt-6 flex flex-wrap items-baseline justify-between gap-2 border-b border-slate-200 pb-3">
      <h3 class="font-semibold">Investment overview</h3>
      <p class="text-xs text-slate-600">Valuation coverage {items.filter(i=>value(i)!==null).length} / {items.length}</p>
    </div>
    <div class="mt-4 grid items-start gap-4 lg:grid-cols-2">
      {#each items as item (item.id)}
        {@const refs = costReferences(item)}
        {@const precise = preciseReferences(item)}
        {@const gain = total(item)}
        <article class="min-w-0 rounded-xl border border-slate-200 p-4">
          <div class="flex flex-wrap items-start justify-between gap-2">
            <div class="min-w-0">
              <h4 class="break-words font-semibold">{item.metadata.name}</h4>
              <p class="text-sm text-slate-600">{item.metadata.assetName} · {formatUnits(item.quantity,item.metadata.decimals)} {item.metadata.unit}</p>
            </div>
            <span class="rounded-md bg-slate-100 px-2 py-1 text-xs font-medium text-slate-700">{item.quantity===0n?(item.invested===0n&&item.revision===1n?'Planned':item.invested===0n?'No holding':'Exited'):'Holding'}</span>
          </div>
          <dl class="mt-4 grid grid-cols-2 gap-4 rounded-xl bg-slate-50 p-3 text-sm 2xl:grid-cols-4">
            <div><dt>Average cost</dt><dd class="metric">{preciseText(precise.average,item)}</dd></div>
            <div><dt>Lifetime break-even</dt><dd class="metric">{preciseText(precise.breakEven,item)}</dd></div>
            <div><dt>Current value</dt><dd class="metric">{money(value(item),item)}</dd></div>
            <div><dt>Total P/L</dt><dd class="metric" class:text-rose-700={gain!==null&&gain<0n} class:text-emerald-700={gain!==null&&gain>0n}>{money(gain,item)}</dd></div>
          </dl>
          {#if item.valuation[0]}<p class="mt-2 text-xs text-slate-600">Valued {date(item.valuation[0].at)} · {item.valuation[0].source}</p>{:else if item.quantity>0n}<p class="mt-2 text-xs text-amber-800">Update valuation after the latest trade.</p>{/if}
          <div class="mt-4 flex flex-wrap gap-2">
            {#if canWrite}
              <button class="button primary" disabled={busy} on:click={(event)=>open('buy',item,event.currentTarget)}>{actions.buy}</button>
              <button class="button" disabled={busy} on:click={(event)=>open('sell',item,event.currentTarget)}>{actions.sell}</button>
            {/if}
            <button class="button" disabled={busy} on:click={(event)=>showHistory(item,event.currentTarget)}>Investment history</button>
          </div>
          {#if canWrite}
            <details class="mt-3">
              <summary>More actions</summary>
              <div class="mt-2 flex flex-wrap gap-2">
                {#if item.revision===1n || (historyFor?.id===item.id && history.length===Number(item.revision) && history.every(e=>'create' in e.operation || 'opening' in e.operation.record.action))}
                  <button class="button" disabled={busy} on:click={(event)=>open('opening',item,event.currentTarget)}>{actions.opening}</button>
                {/if}
                {#each ['valuation','income','expense','transfer'] as action}
                  <button class="button" disabled={busy} on:click={(event)=>open(action,item,event.currentTarget)}>{actions[action]}</button>
                {/each}
              </div>
            </details>
          {/if}
          <details class="mt-3 border-t border-slate-200 pt-3">
            <summary>Cost &amp; holdings details</summary>
            <dl class="mt-3 grid grid-cols-2 gap-3 text-sm 2xl:grid-cols-4">
              {#each [['Total invested',item.invested],['Remaining cost',item.cost],['Sale proceeds',item.proceeds],['Income',item.income],['Realized P/L',item.realized],['Unrealized P/L',unrealized(item)],['Net capital after realized P/L',refs.netCapital]] as metric}
                <div><dt>{metric[0]}</dt><dd class="metric" class:text-rose-700={metric[1]!==null&&metric[1]<0n} class:text-emerald-700={metric[0].includes('P/L')&&metric[1]!==null&&metric[1]>0n}>{money(metric[1],item)}</dd></div>
              {/each}
            </dl>
            <p class="mt-3 text-xs text-slate-600">Lifetime break-even includes all recorded realized gains and losses and excludes future sale fees. Reuse this investment after exiting to retain its history.</p>
            {#if item.accounts.length}
              <h5 class="mt-3 text-sm font-semibold">By location</h5>
              <ul class="mt-1 space-y-1 text-sm text-slate-600">
                {#each item.accounts as a}<li>{locationName(a.locationId)} · {formatUnits(a.quantity,item.metadata.decimals)} {item.metadata.unit}</li>{/each}
              </ul>
            {/if}
          </details>
        </article>
      {:else}
        <p class="rounded-xl bg-slate-50 p-4 text-sm text-slate-600">No investments yet.</p>
      {/each}
    </div>
  {/if}
</section>

<style>
  p, li, dd, h3, h4 { overflow-wrap: anywhere; }
  label { display: grid; gap: 6px; font-size: 14px; min-width: 0; }
  input, select, textarea { width: 100%; min-width: 0; max-width: 100%; border: 1px solid #cbd5e1; border-radius: 10px; padding: 9px 12px; background: white; color: #0f172a; }
  textarea { min-height: 80px; }
  dt { color: #475569; }
  .metric { margin-top: .25rem; font-weight: 600; font-variant-numeric: tabular-nums; }
  summary { width: fit-content; cursor: pointer; font-size: .875rem; font-weight: 600; color: #334155; }
  .button { border: 1px solid #cbd5e1; border-radius: 10px; padding: 9px 13px; font-size: 13px; font-weight: 600; min-height: 44px; }
  .button:hover:not(:disabled) { background: #f1f5f9; }
  .primary { border-color: #0f172a; background: #0f172a; color: white; }
  .primary:hover:not(:disabled) { background: #334155; }
  button:disabled { opacity: .5; }
  summary:focus-visible, button:focus-visible, input:focus-visible, select:focus-visible, textarea:focus-visible { outline: 2px solid #0284c7; outline-offset: 2px; }
</style>
