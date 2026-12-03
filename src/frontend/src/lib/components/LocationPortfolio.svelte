<script>
  import FormDialog from './common/FormDialog.svelte';
  import GlobalAssetCatalog from './GlobalAssetCatalog.svelte';
  let showCatalog=false;
  import LocationChainAssets from '$lib/components/LocationChainAssets.svelte';
  import { NETWORKS, validateChainAddress } from '$lib/portfolio/chain-assets';
  import { Principal } from '@dfinity/principal';
  import { onDestroy, createEventDispatcher, tick } from 'svelte';
  import { parseUnits, formatUnits } from '$lib/portfolio/amount';
  import { definitionKey, assetGroups, walletSubaccount } from '$lib/portfolio/locations';
  export let view = 'all';
  export let investments = [];
  export let manageHoldings = false;
  $: holdingWorkspace = view === 'holdings' || (view === 'portfolio' && manageHoldings);
  export let backend, fundId, principalText = '', refreshToken = 0;
  export let treasury = {entries:[],loading:true,error:''};
  let locations=[], positions=[], currencies=[], canWrite=false, loading=false, busy=false, error='', success='';
  let formElement, selectedLocation;
  const formTitles = {walletAccount:'Add network account', network:'Set network and address', rename:'Rename location', location:'Add location', holding:'Add holding', bind:'Assign existing holding', move:'Record movement'};
  const submitLabels = {holding:'Save holding', bind:'Assign holding', move:'Save movement'};
  let context, epoch=0, active=true, pendingRequest=null, mode='asset', form='', history=[], historyCursor=[];
  let walletAccounts=[];
  let network='eip155:1', chainAddress='', customNetwork='';
  let locationName='', kind='wallet', reference='', walletOwner='', subaccount='', locationId='';
  let definitionId='', existingId='', quantity='', note='', sourceId='', targetId='', fee='0';
  const dispatch=createEventDispatcher();
  onDestroy(()=>{active=false;epoch++;});
  $: if(backend && principalText && (context?.actor!==backend || context?.fund!==fundId || context?.principal!==principalText || context?.refresh!==refreshToken)){
    context={actor:backend,fund:fundId,principal:principalText,refresh:refreshToken};void load();
  }
  $: definitions=(()=>{
    const result=currencies.map(c=>({key:`currency:${c.id}`,definition:{currency:c.id},name:`${c.symbol} · ${c.id}`,unit:c.symbol,decimals:c.decimals}));
    const seen=new Set(result.map(d=>d.key));
    for(const p of positions.filter(p=>!p.asset.archived)){const key=definitionKey(p.definition);if(!seen.has(key)){seen.add(key);result.push({key,definition:p.definition,name:p.name,unit:p.unit,decimals:p.decimals});}}
    return result;
  })();
  $: selectedDefinition=definitions.find(d=>d.key===definitionId);
  $: selectedSource=positions.find(p=>p.asset.id.toString()===sourceId);
  $: selectedTarget=positions.find(p=>p.asset.id.toString()===targetId);
  $: targets=selectedSource?positions.filter(p=>!p.asset.archived && p.asset.id!==selectedSource.asset.id && p.locationId!==selectedSource.locationId && locations.some(l=>l.id===p.locationId&&bookable(l)) && !('disposed'in p.asset.status) && definitionKey(p.definition)===definitionKey(selectedSource.definition)):[];
  $: totals=assetGroups(positions,treasury.entries,currencies);
  $: investmentHoldings=investments.flatMap(item=>item.accounts
    .filter(account=>account.quantity>0n)
    .map(account=>({item,account,key:definitionKey(item.metadata.definition)})));
  $: assetViews=(()=>{
    const views=new Map(totals.map(total=>[total.key,total]));
    for(const {key,item} of investmentHoldings){
      if(!views.has(key)){
        const {assetName,unit}=item.metadata;
        views.set(key,{key,name:assetName,unit,positions:[],journalOnly:true});
      }
    }
    return [...views.values()];
  })();
  function unwrap(r){if('err'in r)throw new Error(r.err);return r.ok;}
  function locationLabel(id){return id===0n?'Unassigned':locations.find(l=>l.id===id)?.name??'Unknown location';}
  function kindLabel(location){const type=Object.keys(location.kind)[0];return type==='blockchain'||type==='chainAccount'?'Blockchain':type;}
  async function load(){
    const version=++epoch;loading=true;error='';positions=[];locations=[];currencies=[];canWrite=false;form='';pendingRequest=null;history=[];historyCursor=[];
    try{const data=unwrap(await backend.getFundLocationPortfolio(fundId));if(!active||version!==epoch)return;({positions,locations,currencies,canWrite}=data);dispatch('links',data.linkedEventIds??[]);dispatch('snapshot',{positions,locations});}
    catch(e){if(active&&version===epoch)error=e.message||'Unable to load locations';}
    finally{if(active&&version===epoch)loading=false;}
  }
  function bookable(l){return l.enabled && !('multiChainWallet' in l.kind) && (!('walletAccount' in l.kind)||locations.some(p=>p.id===l.kind.walletAccount.parentId&&p.enabled));}
  async function open(kind){form=kind;walletAccounts=[];error='';success='';pendingRequest=null;note='';quantity='';fee='0';sourceId='';targetId='';definitionId=definitions[0]?.key??'';existingId='';locationId=locations.find(bookable)?.id.toString()??'';await tick();formElement?.querySelector('input,select,textarea,button')?.focus({preventScroll:true});}
  async function write(operation){
    const key=JSON.stringify(operation,(_,value)=>typeof value==='bigint'?value.toString():value);
    if(!pendingRequest||pendingRequest.key!==key)pendingRequest={key,id:crypto.randomUUID()};
    const version=epoch;busy=true;error='';success='';
    try{unwrap(await backend.writeFundLocationPortfolio(fundId,pendingRequest.id,operation));if(!active||version!==epoch)return;await load();success=error?'':'Location portfolio saved';if(!error)dispatch('changed');}
    catch(e){if(active&&version===epoch)error=e.message||'Unable to save; retry with the same values';}
    finally{if(active)busy=false;}
  }
  async function submit(){
    try{
      if(form==='walletAccount'){
        const chain=network==='custom'?customNetwork.trim().toLowerCase():network;
        validateChainAddress(chain,chainAddress.trim());
        await write({addWalletAccount:{id:selectedLocation.id,expectedRevision:selectedLocation.revision,network:chain,address:chainAddress.trim()}});
      }else if(form==='network'){
        const chain=network==='custom'?customNetwork.trim().toLowerCase():network;
        validateChainAddress(chain,chainAddress.trim());
        await write({setLocationNetwork:{id:selectedLocation.id,expectedRevision:selectedLocation.revision,network:chain,address:chainAddress.trim()}});
      }else if(form==='rename'){await write({updateLocation:{id:selectedLocation.id,expectedRevision:selectedLocation.revision,name:locationName.trim(),enabled:selectedLocation.enabled}});
      }else if(form==='location'){
        const chain=network==='custom'?customNetwork.trim().toLowerCase():network;
        if(kind==='blockchain')validateChainAddress(chain,chainAddress.trim());
        const value=kind==='blockchain'?{chainAccount:{network:chain,address:chainAddress.trim()}}:kind==='wallet'?{wallet:{owner:Principal.fromText(walletOwner.trim()),subaccount:walletSubaccount(subaccount)}}:kind==='multiChainWallet'?{multiChainWallet:{reference:reference.trim(),accounts:walletAccounts.map(a=>({network:a.network,address:a.address}))}}:{[kind]:reference.trim()};
        await write({addLocation:{name:locationName.trim(),kind:value}});
      }else if(form==='holding'){
        if(!selectedDefinition || !locationId)throw new Error('Choose an asset and a location');
        await write({create:{definition:selectedDefinition.definition,locationId:BigInt(locationId),quantity:parseUnits(quantity||'0',selectedDefinition.decimals),note}});
      }else if(form==='bind'){
        const asset=positions.find(p=>p.asset.id.toString()===existingId)?.asset;
        if(!asset || !selectedDefinition || !locationId)throw new Error('Choose an existing holding, its asset definition and location');
        await write({bind:{assetId:asset.id,expectedRevision:asset.revision,definition:selectedDefinition.definition,locationId:BigInt(locationId)}});
      }else if(form==='move'){
        if(!selectedSource||!selectedTarget)throw new Error('Choose source and target holdings of the same asset');
        await write({move:{sourceId:selectedSource.asset.id,targetId:selectedTarget.asset.id,sourceRevision:selectedSource.asset.revision,targetRevision:selectedTarget.asset.revision,quantity:parseUnits(quantity,selectedSource.decimals),fee:parseUnits(fee||'0',selectedSource.decimals),note}});
      }
    }catch(e){error=e.message;}
  }
  async function toggle(location){await write({updateLocation:{id:location.id,expectedRevision:location.revision,name:location.name,enabled:!location.enabled}});}
  async function loadHistory(append=false){
    const version=epoch;busy=true;error='';
    try{const {entries,next}=unwrap(await backend.listRecentFundLocationHistory(fundId,append?historyCursor:[],50n));if(!active||version!==epoch)return;history=append?[...history,...entries]:entries;historyCursor=next;}
    catch(e){if(active&&version===epoch)error=e.message;}
    finally{if(active)busy=false;}
  }
  function movementText(m){const p=positions.find(p=>p.asset.id===m.sourceId);return p?`${formatUnits(m.quantity,p.decimals)} ${p.unit} · fee ${formatUnits(m.fee,p.decimals)} ${p.unit}`:'Movement details unavailable';}
  function date(at){return new Date(Number(at/1000000n)).toLocaleString();}
</script>
<section class="mt-6 rounded-2xl bg-white p-5 text-slate-950 sm:p-6" aria-labelledby="location-heading">
  <div class="flex flex-wrap justify-between gap-3"><div><h2 id="location-heading" class="text-xl font-semibold">{view==='portfolio'?'Portfolio':view==='locations'?'Locations':view==='holdings'?'Holdings':'Asset locations & holdings'}</h2><p class="mt-1 text-sm text-slate-500">{view==='locations'?'Step 2 · Define where assets are held. A location can hold several asset types.':view==='holdings'?'Step 3 · Select an asset definition and a location, then record the Fund-owned quantity.':view==='portfolio'?'View Fund assets by asset or by location.':"Track the Fund's share at each location. External holdings are manually recorded."}</p></div><div class="flex flex-wrap gap-2">{#if view==='portfolio'}<button class="button" aria-pressed={manageHoldings} on:click={()=>dispatch('manageholdings')}>{manageHoldings?'Close holding management':'Manage holdings'}</button>{/if}<button class="button" disabled={busy||loading} on:click={load}>{view==='portfolio'?'Refresh portfolio':'Refresh locations'}</button></div></div>
  {#if error&&!form}<p role="alert" class="mt-3 rounded-xl bg-rose-50 p-3 text-sm text-rose-800">{error}</p>{/if}
  {#if success}<p role="status" class="mt-3 text-sm text-emerald-700">{success}</p>{/if}
  {#if loading}<p class="py-6 text-sm text-slate-500">Loading holdings…</p>{:else}
    <div class="mt-5 flex flex-wrap items-center gap-2">{#if view==='all'||view==='portfolio'}<label class="mr-auto text-sm">View<select aria-label="Holdings view" bind:value={mode}><option value="asset">By asset</option><option value="location">By location</option></select></label>{/if}{#if canWrite}{#if view==='all'||view==='locations'}<button class="button" disabled={busy} on:click={()=>open('location')}>+ Add location</button>{/if}{#if view==='all'||holdingWorkspace}<button class="button" disabled={busy||!definitions.length||!locations.some(l=>l.enabled)} on:click={()=>open('holding')}>+ Add holding</button><button class="button" disabled={busy} on:click={()=>open('bind')}>Assign existing</button><button class="button" disabled={busy} on:click={()=>open('move')}>Record movement</button>{/if}{/if}</div>
    {#if holdingWorkspace}<div class="mt-3 flex flex-wrap gap-3 text-sm"><button class="button" on:click={()=>showCatalog=!showCatalog}>Global asset catalog</button><button class="button" on:click={()=>dispatch('configure','locations')}>Manage locations</button><button class="button" on:click={()=>dispatch('configure','currencies')}>Manage currencies</button></div>{/if}
    {#if showCatalog&&holdingWorkspace}<div class="mt-4"><GlobalAssetCatalog {backend} {fundId} on:imported={()=>{void load();dispatch('changed');}}/></div>{/if}
    {#if holdingWorkspace&&(!definitions.length||!locations.some(l=>l.enabled))}<p class="mt-4 text-sm text-slate-600">Create an Asset definition and an enabled Location before adding a holding.</p>{/if}
    {#if view==='all'||view==='portfolio'}
    {#if investmentHoldings.length}<p class="mt-3 text-xs text-slate-600">Investment journal quantities may overlap with recorded holdings and are shown separately from Portfolio totals.</p>{/if}
    {#if mode==='asset'}
      <div class="mt-4 grid items-start gap-3 lg:grid-cols-2">{#each assetViews as total (total.key)}<details class="min-w-0 rounded-xl border border-slate-200 p-4" open><summary class="cursor-pointer"><strong>{total.name}</strong>{#if total.journalOnly}<span class="ml-3 text-sm text-slate-500">Investment journal</span>{:else}<span class="ml-3">{total.known?formatUnits(total.quantity,total.decimals):'Unknown'} {total.unit}</span>{/if}{#if total.unavailable}<span class="ml-2 text-xs text-amber-800">{treasury.loading?'Fund balance pending':'Partial · Fund balance unavailable'}</span>{/if}</summary><ul class="mt-3 space-y-2 text-sm text-slate-600">{#each total.positions.filter(p=>p.locationId!==0n||p.asset.quantity!==0n) as position (position.asset.id)}<li class="flex flex-wrap justify-between gap-2"><span>{locationLabel(position.locationId)} <span class="text-xs text-slate-400">· manual Fund share · #{position.asset.id.toString()}</span></span><span>{formatUnits(position.asset.quantity,position.decimals)} {position.unit}</span></li>{/each}{#each investmentHoldings.filter(row=>row.key===total.key) as {item,account}}
      <li class="flex flex-wrap justify-between gap-2"><span>{locationLabel(account.locationId)} · {item.metadata.name} <span class="text-xs text-slate-500">· Investment journal</span></span><span>{formatUnits(account.quantity,item.metadata.decimals)} {item.metadata.unit}</span></li>
      {/each}{#each treasury.entries.filter(e=>`currency:${e.currency.id}`===total.key) as entry}<li class="flex flex-wrap justify-between gap-2"><span>Local · Fund treasury · ledger balance</span><span>{'ok'in entry.balance?formatUnits(entry.balance.ok,entry.currency.decimals):'Unavailable'} {entry.currency.symbol}</span></li>{/each}</ul></details>{:else}<p class="py-6 text-sm text-slate-500">No assets yet. Start with Asset definitions, add a Location, then record a Holding.</p>{/each}</div>
    {:else}
      <div class="mt-4 grid items-start gap-3 lg:grid-cols-2">
      {#each [{id:0n,name:'Unassigned'},...locations] as location (location.id)}
        {@const held=positions.filter(p=>p.locationId===location.id&&!p.asset.archived&&p.asset.quantity>0n)}
        {@const journal=investmentHoldings.filter(row=>row.account.locationId===location.id)}
        {#if held.length||journal.length}<div class="min-w-0 rounded-xl border border-slate-200 p-4"><h3 class="font-semibold">{location.name}</h3><ul class="mt-2 space-y-2 text-sm text-slate-600">{#each held as p}<li>{p.name} · {formatUnits(p.asset.quantity,p.decimals)} {p.unit} <span class="text-xs">· manual Fund share · #{p.asset.id.toString()}</span></li>{/each}
        {#each journal as {item,account}}
          <li>{item.metadata.assetName} · {formatUnits(account.quantity,item.metadata.decimals)} {item.metadata.unit} <span class="text-xs">· {item.metadata.name} · Investment journal</span></li>
        {/each}</ul></div>{/if}
      {/each}
      {#if !positions.some(p=>!p.asset.archived&&p.asset.quantity>0n)&&!investmentHoldings.length&&!treasury.entries.length}
        <p class="py-6 text-sm text-slate-500">No holdings by location yet.</p>
      {/if}
      {#if treasury.entries.length}<div class="min-w-0 rounded-xl border border-slate-200 p-4"><h3 class="font-semibold">Local · Fund treasury · ledger balances</h3><ul class="mt-2 space-y-2 text-sm">{#each treasury.entries as e}<li>{e.currency.symbol} · {'ok'in e.balance?formatUnits(e.balance.ok,e.currency.decimals):'Unavailable'}</li>{/each}</ul></div>{/if}
      </div>
    {/if}
    {/if}
    {#if view==='portfolio'&&locations.some(l=>'chainAccount'in l.kind||'blockchain'in l.kind)}<details class="mt-5 border-t border-slate-100 pt-4"><summary class="cursor-pointer text-sm font-semibold">On-chain address balances</summary><p class="mt-2 text-xs text-slate-500">Read address snapshots separately from the Fund-owned quantities above.</p>{#each locations.filter(l=>'chainAccount'in l.kind||'blockchain'in l.kind) as l (l.id)}<article class="mt-3 min-w-0 border-b border-slate-100 pb-3"><h3 class="text-sm font-semibold">{l.name}</h3><p class="mt-1 break-all text-xs text-slate-500">{'chainAccount'in l.kind?l.kind.chainAccount.address:l.kind.blockchain}</p><LocationChainAssets location={l}/></article>{/each}</details>{/if}
    {#if form&&canWrite&&(view==='all'||(view==='locations'&&['location','rename','network','walletAccount'].includes(form))||(holdingWorkspace&&!['location','rename','network','walletAccount'].includes(form)))}<FormDialog label={formTitles[form]} {busy} dismiss={()=>form=''}><form bind:this={formElement} aria-label="Location portfolio operation" on:submit|preventDefault={submit}><h3 class="font-semibold">{formTitles[form]}</h3>{#if error}<p role="alert" class="mt-3 rounded-xl bg-rose-50 p-3 text-sm text-rose-800">{error}</p>{/if}<fieldset disabled={busy} class="mt-4 grid min-w-0 gap-3 sm:grid-cols-2">
      {#if form==='rename'}<label>Location name<input required maxlength="120" bind:value={locationName}/></label>
      {:else if form==='location'}<label>Location name<input required maxlength="120" bind:value={locationName}/></label><label>Location type<select aria-label="Location type" bind:value={kind}><option value="wallet">External IC wallet</option><option value="multiChainWallet">Multi-chain wallet</option><option value="hardwareWallet">Hardware wallet</option><option value="exchange">Exchange</option><option value="brokerage">Brokerage</option><option value="smartContract">Smart contract</option><option value="custodian">Custodian</option><option value="blockchain">Blockchain</option><option value="bank">Bank account</option><option value="cash">Cash custody</option><option value="storage">Storage / warehouse</option><option value="other">Other</option></select></label>{#if kind==='wallet'}<label>Wallet owner Principal<input required bind:value={walletOwner}/></label><label>Subaccount hex (optional)<input bind:value={subaccount} placeholder="64 hexadecimal characters"/></label>{:else if kind!=='blockchain'}<label class="sm:col-span-2">Location reference<input required maxlength="200" bind:value={reference} placeholder="Name or masked reference; do not enter banking credentials"/></label>{/if}
      {#if form==='location'&&kind==='multiChainWallet'}<div class="sm:col-span-2 space-y-2"><p class="text-sm">Network accounts</p>{#each walletAccounts as account,i}<div class="grid gap-2 sm:grid-cols-2"><span>{account.network}</span><span class="break-all">{account.address}</span><button type="button" class="button" on:click={()=>walletAccounts=walletAccounts.filter((_,j)=>j!==i)}>Remove account</button></div>{/each}<label>Network<select bind:value={network}>{#each NETWORKS as n}<option value={n.id}>{n.name}</option>{/each}<option value="custom">Other network</option></select></label>{#if network==='custom'}<label>Network identifier<input bind:value={customNetwork}/></label>{/if}<label>Address<input bind:value={chainAddress}/></label><button type="button" class="button" on:click={()=>{try{const chain=network==='custom'?customNetwork.trim().toLowerCase():network;const address=chainAddress.trim();validateChainAddress(chain,address);walletAccounts=[...walletAccounts,{network:chain,address}];chainAddress='';error='';}catch(e){error=e.message;}}}>+ Add network account</button></div>{/if}
      {:else if form==='network'}<p class="text-xs text-slate-500 sm:col-span-2">Confirm the network and the address separately. For a location with existing holdings, create a new location to change its network/address.</p>
      {:else if form==='holding'||form==='bind'}
        {#if form==='bind'}<label>Existing unassigned holding<select required bind:value={existingId} on:change={(event)=>{const p=positions.find(p=>p.asset.id.toString()===event.currentTarget.value);if(p)definitionId=definitionKey(p.definition);}}><option value="">Choose holding</option>{#each positions.filter(p=>p.locationId===0n) as p}<option value={p.asset.id.toString()}>#{p.asset.id.toString()} · {p.asset.name}</option>{/each}</select></label>{/if}
        <label>Asset definition<select aria-label="Asset definition" required bind:value={definitionId}>{#each definitions as d}<option value={d.key}>{d.name}</option>{/each}</select></label><label>Holding location<select aria-label="Holding location" required bind:value={locationId}><option value="">Choose location</option>{#each locations.filter(bookable) as l}<option value={l.id.toString()}>{l.name}</option>{/each}</select></label>
        {#if form==='holding'}<label>Fund-owned quantity<input inputmode="decimal" bind:value={quantity} placeholder="0"/></label><p class="text-xs text-slate-500 sm:col-span-2">Record only the quantity owned by this Fund, not the entire external wallet balance. Use zero to prepare a destination for a movement.</p>{/if}
      {:else if form==='move'}<label>Source holding<select aria-label="Source holding" required bind:value={sourceId} on:change={()=>targetId=''}><option value="">Choose source</option>{#each positions.filter(p=>p.locationId!==0n&&!p.asset.archived&&p.asset.quantity>0n) as p}<option value={p.asset.id.toString()}>{p.name} · {locationLabel(p.locationId)} · #{p.asset.id.toString()}</option>{/each}</select></label><label>Destination holding<select aria-label="Destination holding" required bind:value={targetId}><option value="">Choose destination</option>{#each targets as p}<option value={p.asset.id.toString()}>{p.name} · {locationLabel(p.locationId)}</option>{/each}</select></label><label>Quantity moved<input required inputmode="decimal" bind:value={quantity}/></label><label>Fee (same asset)<input inputmode="decimal" bind:value={fee}/></label><p class="text-sm text-amber-800 sm:col-span-2">This records a movement already made outside Defunds. It does not send money. Source decreases by quantity plus fee; destination increases by quantity.</p>{/if}
      {#if form==='walletAccount'||form==='network'||(form==='location'&&kind==='blockchain')}<label>Network<select aria-label="Network" bind:value={network}>{#each NETWORKS as n}<option value={n.id}>{n.name}</option>{/each}<option value="custom">Other network</option></select></label>{#if network==='custom'}<label>Network identifier<input required maxlength="80" bind:value={customNetwork} placeholder="e.g. eip155:137 or bitcoin:mainnet"/></label>{/if}<label class="sm:col-span-2">Address<input aria-label="Blockchain address" required maxlength="200" bind:value={chainAddress} placeholder="0x…"/></label><p class="text-xs text-slate-500 sm:col-span-2">The same address on different networks is a different location. Automatic discovery: Ethereum, Base and Optimism; other networks can be recorded manually.</p>{/if}
      {#if form!=='location'&&form!=='bind'&&form!=='rename'&&form!=='network'&&form!=='walletAccount'}<label class="sm:col-span-2">Note<textarea maxlength="2000" rows="2" bind:value={note}></textarea></label>{/if}<div class="flex gap-2 sm:col-span-2"><button type="submit" class="button">{busy?'Saving…':submitLabels[form]??'Save location record'}</button><button type="button" class="button" on:click={()=>form=''}>Cancel</button></div>
    </fieldset></form></FormDialog>{/if}
    {#if view==='all'||view==='locations'}<details open={view==='locations'} class="mt-5 border-t border-slate-100 pt-4"><summary class="cursor-pointer text-sm font-semibold">Manage locations</summary><ul class="mt-3 grid items-start gap-3 lg:grid-cols-2">{#each locations as l}<li class="min-w-0 space-y-3 rounded-xl border border-slate-200 p-4"><div><strong>{l.name}</strong> · {kindLabel(l)} · {l.enabled?'Active':'Disabled for new holdings'}<p class="mt-1 break-all text-xs text-slate-500">{#if 'wallet'in l.kind}{l.kind.wallet.owner.toText()} · {l.kind.wallet.subaccount.length?'Custom subaccount':'Default subaccount'}{:else if 'chainAccount'in l.kind}{l.kind.chainAccount.address}{:else if 'walletAccount'in l.kind}{l.kind.walletAccount.network} · {l.kind.walletAccount.address}{:else if 'multiChainWallet'in l.kind}{l.kind.multiChainWallet.reference}{:else}{Object.values(l.kind)[0]}{/if}</p>{#if 'multiChainWallet'in l.kind}{#each l.kind.multiChainWallet.accounts as account}<p class="break-all text-xs">{account.network} · {account.address}</p>{#if !locations.some(child=>child.kind.walletAccount?.parentId===l.id&&child.kind.walletAccount.network===account.network&&child.kind.walletAccount.address===account.address)}{#if canWrite&&l.enabled}<button class="button" disabled={busy} on:click={()=>write({materializeWalletAccount:{id:l.id,expectedRevision:l.revision,network:account.network,address:account.address}})}>Enable holdings for account</button>{/if}<LocationChainAssets location={{...l,kind:{chainAccount:account}}}/>{/if}{/each}{:else if 'walletAccount'in l.kind}<LocationChainAssets location={{...l,kind:{chainAccount:l.kind.walletAccount}}}/>{:else}<LocationChainAssets location={l}/>{/if}</div>{#if canWrite}<div class="flex flex-wrap gap-2">{#if 'multiChainWallet'in l.kind&&l.enabled}<button class="button" disabled={busy} on:click={async()=>{await open('walletAccount');selectedLocation=l;network='eip155:1';customNetwork='';chainAddress='';}}>+ Add network account</button>{/if}{#if 'blockchain'in l.kind||'chainAccount'in l.kind}<button class="button" disabled={busy} on:click={async()=>{await open('network');selectedLocation=l;const a=l.kind.chainAccount;network=a&&NETWORKS.some(n=>n.id===a.network)?a.network:'custom';customNetwork=a?.network??'';chainAddress=a?.address??'';}}>Set network / address</button>{/if}<button class="button" disabled={busy} on:click={async()=>{await open('rename');selectedLocation=l;locationName=l.name;}}>Rename location</button><button class="button" disabled={busy} on:click={()=>toggle(l)}>{l.enabled?'Disable location':'Restore location'}</button></div>{/if}</li>{:else}<li class="text-sm text-slate-500">No external locations.</li>{/each}</ul></details>{/if}
    <details class="mt-5 border-t border-slate-100 pt-4"><summary class="cursor-pointer text-sm font-semibold" on:click={()=>{if(!history.length)void loadHistory();}}>Location & movement history</summary><ol class="mt-3 divide-y divide-slate-100">{#each history as r}<li class="py-3 text-sm"><strong>{Object.keys(r.operation)[0]}</strong> · {date(r.at)}{#if 'movement'in r.reply}<p>#{r.reply.movement.sourceId.toString()} → #{r.reply.movement.targetId.toString()} · {movementText(r.reply.movement)}</p>{/if}<p class="break-all text-xs text-slate-500">By {r.caller.toText()}</p></li>{/each}</ol>{#if historyCursor.length}<button class="button" disabled={busy} on:click={()=>loadHistory(true)}>Load more location history</button>{/if}</details>
  {/if}
</section>
<style>
  summary, li, p { overflow-wrap: anywhere; }
  label{display:grid;gap:6px;font-size:14px;min-width:0}input,select,textarea{min-width:0;max-width:100%;border:1px solid #cbd5e1;border-radius:10px;padding:9px 12px;background:white;color:#0f172a}.button{border:1px solid #cbd5e1;border-radius:10px;padding:9px 13px;font-size:13px;font-weight:600}button:disabled{opacity:.5}button:focus-visible,input:focus-visible,select:focus-visible,textarea:focus-visible{outline:2px solid #0284c7;outline-offset:2px}
</style>
