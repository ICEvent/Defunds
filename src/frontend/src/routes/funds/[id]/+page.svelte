<script>
  import { Actor } from "@dfinity/agent";
  import { icpDepositAddress } from "$lib/utils/deposit-address.js";
  import FundInvestments from "$lib/components/FundInvestments.svelte";
  import { onMount } from "svelte";
  import LocationPortfolio from "$lib/components/LocationPortfolio.svelte";
  import FundCurrencies from "$lib/components/FundCurrencies.svelte";
  import { parseUnits } from "$lib/portfolio/amount";
  import GroupPortfolio from "$lib/components/GroupPortfolio.svelte";
  import { page } from "$app/stores";
  import { goto } from "$app/navigation";
  import { Principal } from "@dfinity/principal";
  import { AuthClient } from "@dfinity/auth-client";
  import FormDialog from "$lib/components/common/FormDialog.svelte";
  import { showNotification as notify } from "$lib/stores/notification";
  import { hideProgress, showProgress } from "$lib/stores/progress";
  import { getCurrencyName, getDecimalsByCurrency } from "$lib/utils/currency.utils";

  let activeSection = "portfolio";
  let configuration = "", showTreasury = false;
  let investments = [], locationPositions = [], fundLocations = [], manageHoldings = false;
  $: fundSections = [
    { id: "portfolio", label: "Portfolio" },
    ...(isAuthed && (isCreator || isMember) ? [
      { id: "investments", label: "Investments" },
    ] : []),
    { id: "proposals", label: `Proposals (${proposals.length})` },
    { id: "members", label: `Members (${canonicalMembers.length})` },
  ];
  $: if (!fundSections.some(section => section.id === activeSection)) activeSection = "portfolio";

  let groupId;
  let group = null;
  let proposals = [];
  let fundCurrencies = [], proposalCurrencyId = "";
  let linkedMovementEvents=[], locationRefresh=0, assetRefresh=0, treasury={entries:[],loading:true,error:""};
  $: selectedProposalCurrency = fundCurrencies.find(c => c.id === proposalCurrencyId);
  let backend;
  let principal;
  let isAuthed = false;
  let showAddMember = false;
  let showCreateProposal = false;
  let newMemberName = "";
  let newMemberPrincipal = "";
  let newMemberVotingPower = "1";
  let proposalTitle = "";
  let proposalDescription = "";
  let proposalRecipient = "";
  let proposalAmount = "";
  let busyAction = "";
  let editingPowerFor = "";
  let editingPowerValue = "";
  let editingNameFor = "";
  let editingNameValue = "";
  let showEditFund = false;
  let editFundName = "";
  let editFundDescription = "";
  let editFundIsPublic = false;
  let persistedSession = false;
  let loadVersion = 0;

  $: principalText = principal?.toText?.() ?? "";
  $: canonicalMembers = group ? (() => {
    const seen = new Set();
    return group.members.filter((member) => {
      const id = member.principal.toText();
      if (seen.has(id)) return false;
      seen.add(id);
      return true;
    });
  })() : [];
  $: myMember = principalText ? canonicalMembers.find((member) => member.principal.toText() === principalText) ?? null : null;
  $: isMember = Boolean(myMember);
  $: isCreator = Boolean(group && principalText && group.creator.toText() === principalText);
  $: myVotingPower = BigInt(myMember?.votingPower ?? 0);
  $: canGovern = myVotingPower > 0n;
  $: customIcrc = Boolean(
    group?.currency &&
    typeof group.currency === "object" &&
    Object.prototype.hasOwnProperty.call(group.currency, "ICRC")
  );
  $: currency = group ? getCurrencyName(group.currency) : "";
  $: decimals = group ? (customIcrc ? 0 : getDecimalsByCurrency(group.currency)) : 8;
  $: amountUnit = customIcrc ? "base units" : currency;
  $: totalVotingPower = canonicalMembers.reduce(
    (sum, member) => sum + BigInt(member.votingPower ?? 0),
    0n,
  );

  onMount(() => {
    groupId = BigInt($page.params.id);
    let unsubscribe;
    let disposed = false;

    void (async () => {
      try {
        const authClient = await AuthClient.create({
          idleOptions: {
            disableIdle: true,
            disableDefaultIdleCallback: true,
          },
        });
        persistedSession = await authClient.isAuthenticated();
      } catch {
        persistedSession = false;
      }

      if (disposed) return;
      const { globalStore } = await import("$lib/store");
      if (disposed) return;

      unsubscribe = globalStore.subscribe((store) => {
        const actorChanged = backend !== store.backend;
        const authChanged = isAuthed !== store.isAuthed
          || principal?.toText?.() !== store.principal?.toText?.();
        backend = store.backend;
        principal = store.principal;
        isAuthed = store.isAuthed;

        if (!backend || (!actorChanged && !authChanged)) return;
        if (persistedSession && !isAuthed) return;
        void loadGroupData();
      });
    })();

    return () => {
      disposed = true;
      loadVersion += 1;
      unsubscribe?.();
    };
  });

  async function loadGroupData() {
    const version = ++loadVersion;
    const actor = backend;
    showProgress();
    try {
      const [groupResult, proposalResult] = await Promise.all([
        actor.getGroup(groupId),
        actor.getGroupProposalsWithCurrency(groupId),
      ]);
      if (version !== loadVersion) return;
      const loadedGroup = Array.isArray(groupResult) && groupResult.length > 0 ? groupResult[0] : null;
      if (!loadedGroup) {
        showNotification("Fund not found or you do not have access.", "error");
        goto("/funds");
        return;
      }
      group = loadedGroup;
      if ('err' in proposalResult) throw new Error(proposalResult.err);
      proposals = proposalResult.ok.map(view => ({...view.proposal, currencyDefinition: view.currency})).sort((a, b) => a.createdAt === b.createdAt ? 0 : a.createdAt > b.createdAt ? -1 : 1);
      if (!showEditFund) {
        editFundName = loadedGroup.name;
        editFundDescription = loadedGroup.description;
        editFundIsPublic = loadedGroup.isPublic;
      }
    } catch (error) {
      if (version === loadVersion) {
        showNotification(`Unable to load fund: ${error?.message ?? error}`, "error");
      }
    } finally {
      if (version === loadVersion) hideProgress();
    }
  }

  function formatDate(timestamp) {
    return new Date(Number(timestamp) / 1_000_000).toLocaleString();
  }

  $: depositAddress = (() => {
    if (!backend || !group) return '';
    try { return icpDepositAddress(Actor.canisterIdOf(backend), group.account); }
    catch { return ''; }
  })();

  function formatTokenAmount(raw, precision = decimals) {
    try {
      const value = BigInt(raw ?? 0);
      const safeDecimals = Math.max(0, Math.min(precision, 30));
      const scale = 10n ** BigInt(safeDecimals);
      const whole = value / scale;
      const fraction = (value % scale).toString().padStart(safeDecimals, "0").replace(/0+$/, "");
      return fraction ? `${whole}.${fraction}` : whole.toString();
    } catch {
      return "Unavailable";
    }
  }

  function parseTokenAmount(value, precision = decimals) {
    const text = String(value ?? "").trim();
    if (!/^\d+(\.\d+)?$/.test(text)) throw new Error("Enter a valid positive amount.");
    const [whole, fraction = ""] = text.split(".");
    if (fraction.length > precision) {
      if (customIcrc) throw new Error("Custom ICRC amounts must be entered in raw ledger base units.");
      throw new Error(`${currency} supports at most ${precision} decimal places.`);
    }
    const scale = 10n ** BigInt(precision);
    const fractionUnits = BigInt((fraction + "0".repeat(precision)).slice(0, precision) || "0");
    const amount = BigInt(whole) * scale + fractionUnits;
    if (amount <= 0n) throw new Error("Amount must be greater than zero.");
    return amount;
  }

  function statusKey(status) {
    return Object.keys(status ?? {})[0] ?? "unknown";
  }

  function statusLabel(status) {
    const key = statusKey(status);
    if (key === "accepted") return "Approved";
    if (key === "executed") return "Executed";
    if (key === "rejected") return "Rejected";
    if (key === "active") return "Voting";
    return key;
  }

  function statusClass(status) {
    const key = statusKey(status);
    if (key === "accepted") return "border-emerald-200 bg-emerald-50 text-emerald-700";
    if (key === "executed") return "border-violet-200 bg-violet-50 text-violet-700";
    if (key === "rejected") return "border-rose-200 bg-rose-50 text-rose-700";
    return "border-sky-200 bg-sky-50 text-sky-700";
  }

  function hasVoted(proposal) {
    if (!principalText) return false;
    return proposal.yesVotes.some((vote) => vote.toText() === principalText)
      || proposal.noVotes.some((vote) => vote.toText() === principalText);
  }

  function votePowerFor(voters) {
    if (!group) return 0n;
    const voterSet = new Set(voters.map((principalValue) => principalValue.toText()));
    const counted = new Set();
    return group.members.reduce((total, member) => {
      const id = member.principal.toText();
      if (!voterSet.has(id) || counted.has(id)) return total;
      counted.add(id);
      return total + BigInt(member.votingPower ?? 0);
    }, 0n);
  }

  function percent(power) {
    if (totalVotingPower === 0n) return 0;
    return Number((power * 10_000n) / totalVotingPower) / 100;
  }

  let dialogError = "";
  $: if (!showEditFund && !showAddMember && !showCreateProposal && !editingNameFor && !editingPowerFor) dialogError = "";

  function showNotification(message, type) {
    if (type === "error" && (showEditFund || showAddMember || showCreateProposal || editingNameFor || editingPowerFor)) {
      dialogError = message;
    } else {
      notify(message, type);
    }
  }

  async function runAction(name, action, successMessage) {
    if (busyAction) return false;
    busyAction = name;
    dialogError = "";
    try {
      const result = await action();
      if (result && Object.prototype.hasOwnProperty.call(result, "ok")) {
        showNotification(successMessage, "success");
        await loadGroupData();
        return true;
      }
      showNotification(result?.err ?? "Action failed.", "error");
      return false;
    } catch (error) {
      showNotification(error?.message ?? "Action failed.", "error");
      return false;
    } finally {
      busyAction = "";
    }
  }

  async function joinGroup() {
    await runAction("join", () => backend.joinGroup(groupId), "Joined as an observer. The fund owner can grant voting power.");
  }

  async function addMember() {
    if (!isCreator) return;
    const name = newMemberName.trim();
    const principalValue = newMemberPrincipal.trim();
    if (!name || !principalValue) {
      showNotification("Member name and Principal are required.", "error");
      return;
    }
    try {
      const votingPower = BigInt(newMemberVotingPower);
      if (votingPower < 0n) throw new Error("Voting power cannot be negative.");
      const memberPrincipal = Principal.fromText(principalValue);
      const success = await runAction(
        "add-member",
        () => backend.addGroupMember(groupId, name, memberPrincipal, votingPower),
        "Member added.",
      );
      if (success) {
        newMemberName = "";
        newMemberPrincipal = "";
        newMemberVotingPower = "1";
        showAddMember = false;
      }
    } catch (error) {
      showNotification(error?.message ?? "Invalid member details.", "error");
    }
  }

  async function removeMember(member) {
    if (!isCreator || member.principal.toText() === group.creator.toText()) return;
    if (!confirm(`Remove ${member.name || "this member"} from the fund?`)) return;
    await runAction(
      `remove-${member.principal.toText()}`,
      () => backend.removeGroupMember(groupId, member.principal),
      "Member removed.",
    );
  }

  function startPowerEdit(member) {
    editingPowerFor = member.principal.toText();
    editingPowerValue = member.votingPower.toString();
  }

  function cancelPowerEdit() {
    editingPowerFor = "";
    editingPowerValue = "";
  }

  async function saveMemberVotingPower(member) {
    if (!isCreator) return;
    try {
      const votingPower = BigInt(editingPowerValue);
      if (votingPower < 0n) throw new Error("Voting power cannot be negative.");
      if (member.principal.toText() === group.creator.toText() && votingPower === 0n) {
        throw new Error("The fund owner must retain positive voting power.");
      }
      const success = await runAction(
        `power-${member.principal.toText()}`,
        () => backend.updateGroupMemberVotingPower(groupId, member.principal, votingPower),
        "Voting power updated.",
      );
      if (success) cancelPowerEdit();
    } catch (error) {
      showNotification(error?.message ?? "Invalid voting power.", "error");
    }
  }

  function startNameEdit(member) {
    editingNameFor = member.principal.toText();
    editingNameValue = member.name ?? "";
  }

  function cancelNameEdit() {
    editingNameFor = "";
    editingNameValue = "";
  }

  async function saveMemberName(member) {
    if (!isCreator) return;
    const memberName = editingNameValue.trim();
    if (!memberName) {
      showNotification("Member name is required.", "error");
      return;
    }
    const success = await runAction(
      `name-${member.principal.toText()}`,
      () => backend.updateGroupMemberName(groupId, member.principal, memberName),
      "Member name updated.",
    );
    if (success) cancelNameEdit();
  }

  async function createProposal() {
    if (!canGovern) return;
    const title = proposalTitle.trim();
    const description = proposalDescription.trim();
    const recipient = proposalRecipient.trim();
    if (!title || !description || !recipient) {
      showNotification("Title, description, recipient, and amount are required.", "error");
      return;
    }
    try {
      const recipientPrincipal = Principal.fromText(recipient);
      if (!selectedProposalCurrency?.enabled) throw new Error("Select an enabled proposal currency.");
      const amount = parseUnits(proposalAmount, selectedProposalCurrency.decimals);
      if (amount === 0n) throw new Error("Amount must be greater than zero.");
      const success = await runAction(
        "create-proposal",
        () => backend.createGroupProposalWithCurrency(groupId, title, description, recipientPrincipal, amount, selectedProposalCurrency.id),
        "Proposal created.",
      );
      if (success) {
        proposalTitle = "";
        proposalDescription = "";
        proposalRecipient = "";
        proposalAmount = "";
        showCreateProposal = false;
      }
    } catch (error) {
      showNotification(error?.message ?? "Invalid proposal.", "error");
    }
  }

  async function voteOnProposal(proposal, voteYes) {
    if (!canGovern || statusKey(proposal.status) !== "active" || hasVoted(proposal)) return;
    await runAction(
      `vote-${proposal.id}`,
      () => backend.voteOnProposal(groupId, proposal.id, voteYes),
      voteYes ? "Yes vote recorded." : "No vote recorded.",
    );
  }

  function openEditFund() {
    if (!group || !isCreator) return;
    editFundName = group.name;
    editFundDescription = group.description;
    editFundIsPublic = group.isPublic;
    showEditFund = true;
  }

  async function saveFundMetadata() {
    if (!isCreator) return;
    const cleanName = editFundName.trim();
    if (!cleanName) {
      showNotification("Fund name is required.", "error");
      return;
    }
    const success = await runAction(
      "update-fund",
      () => backend.updateGroup(groupId, cleanName, editFundDescription.trim(), editFundIsPublic),
      "Fund details updated.",
    );
    if (success) showEditFund = false;
  }

  async function closeProposalAsRejected(proposal) {
    if (!isCreator || statusKey(proposal.status) !== "active") return;
    if (!confirm("Close this active proposal as rejected? This ends voting and unlocks member management.")) return;
    await runAction(
      `close-proposal-${proposal.id}`,
      () => backend.cancelGroupProposal(groupId, proposal.id),
      "Proposal closed as rejected.",
    );
  }

  let fundingAddressElement;

  async function copyAccount() {
    const address = depositAddress;
    if (!address) return;
    try {
      await navigator.clipboard.writeText(address);
      showNotification("ICP funding address copied.", "success");
      return;
    } catch (error) {
      console.warn("Clipboard API failed for funding address", error);
    }

    const field = document.createElement("textarea");
    field.value = address;
    field.readOnly = true;
    field.style.position = "fixed";
    field.style.opacity = "0";
    const previousFocus = document.activeElement;
    let copied = false;
    try {
      document.body.appendChild(field);
      field.select();
      field.setSelectionRange(0, address.length);
      copied = document.execCommand("copy");
    } catch (error) {
      console.warn("Fallback funding address copy failed", error);
    } finally {
      field.remove();
      if (previousFocus instanceof HTMLElement) previousFocus.focus();
    }
    if (copied) {
      showNotification("ICP funding address copied.", "success");
      return;
    }
    const selection = window.getSelection();
    if (selection && fundingAddressElement && depositAddress === address) {
      const range = document.createRange();
      range.selectNodeContents(fundingAddressElement);
      selection.removeAllRanges();
      selection.addRange(range);
    }
    showNotification("Unable to copy automatically. Select the funding address and copy it manually.", "error");
  }
</script>

<svelte:head>
  <title>{group ? `${group.name} · Defunds` : "Fund · Defunds"}</title>
</svelte:head>

<div class="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
  <button type="button" on:click={() => goto('/funds')} class="mb-4 text-sm font-semibold text-sky-300 hover:text-sky-200">← All funds</button>

  {#if group}
    <section class="rounded-3xl border border-slate-700/70 bg-slate-950/75 p-6 text-white shadow-finance sm:p-8">
      <div class="flex flex-col gap-6 lg:flex-row lg:items-start lg:justify-between">
        <div class="max-w-3xl">
          <div class="flex flex-wrap items-center gap-2">
            <span class="rounded-lg bg-white/10 px-2.5 py-1 text-xs font-semibold">{currency}</span>
            <span class="rounded-full border border-white/15 px-2.5 py-1 text-xs font-semibold text-slate-200">{group.isPublic ? "Public" : "Private"}</span>
            {#if isAuthed}
              <span class="rounded-full border border-sky-400/30 bg-sky-400/10 px-2.5 py-1 text-xs font-semibold text-sky-200">{isCreator ? "Owner" : canGovern ? "Voting member" : isMember ? "Observer" : "Visitor"}</span>
            {/if}
          </div>
          <h1 class="mt-3 text-3xl font-semibold tracking-tight sm:text-4xl">{group.name}</h1>
          <p class="mt-3 max-w-2xl text-sm leading-6 text-slate-300 sm:text-base">{group.description || "No description provided."}</p>
        </div>
        <div class="flex flex-wrap gap-2">
          {#if isCreator}
            <button type="button" on:click={openEditFund} class="rounded-xl border border-white/20 px-4 py-2.5 text-sm font-semibold text-white hover:bg-white/10">
              Edit fund
            </button>
          {/if}
          {#if isAuthed && group.isPublic && !isMember}
            <button type="button" disabled={Boolean(busyAction)} on:click={joinGroup} class="rounded-xl bg-sky-500 px-5 py-2.5 text-sm font-semibold text-white hover:bg-sky-400 disabled:opacity-50">
              {busyAction === "join" ? "Joining…" : "Join as observer"}
            </button>
          {/if}
        </div>
      </div>

      <div class="mt-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <div class="rounded-2xl border border-white/10 bg-white/5 p-4">
          <div class="text-xs uppercase tracking-wide text-slate-400">Original default currency</div>
          <div class="mt-1 text-2xl font-semibold">{currency}</div>
          <div class="mt-1 text-xs text-slate-400">View balances in Portfolio</div>
        </div>
        <div class="rounded-2xl border border-white/10 bg-white/5 p-4">
          <div class="text-xs uppercase tracking-wide text-slate-400">Members</div>
          <div class="mt-1 text-2xl font-semibold">{canonicalMembers.length}</div>
        </div>
        <div class="rounded-2xl border border-white/10 bg-white/5 p-4">
          <div class="text-xs uppercase tracking-wide text-slate-400">Voting power</div>
          <div class="mt-1 text-2xl font-semibold">{totalVotingPower.toString()}</div>
        </div>
        <div class="rounded-2xl border border-white/10 bg-white/5 p-4">
          <div class="text-xs uppercase tracking-wide text-slate-400">Proposals</div>
          <div class="mt-1 text-2xl font-semibold">{proposals.length}</div>
        </div>
      </div>
    </section>

    {#if showEditFund && isCreator}
      <FormDialog label="Edit fund" busy={Boolean(busyAction)} dismiss={()=>showEditFund = false}>

          {#if dialogError}<p role="alert" class="mb-3 rounded-lg bg-rose-50 p-3 text-sm text-rose-800">{dialogError}</p>{/if}

        <div class="flex flex-col gap-1">
          <h2 class="text-xl font-semibold text-slate-950">Edit fund</h2>
          <p class="text-sm text-slate-600">Update the fund identity and visibility. Private funds are readable only by members.</p>
        </div>
        <div class="mt-4 grid gap-4">
          <label class="grid gap-1.5 text-sm font-medium text-slate-700">
            Fund name
            <input bind:value={editFundName} class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-normal text-slate-900 outline-none focus:border-sky-500" />
          </label>
          <label class="grid gap-1.5 text-sm font-medium text-slate-700">
            Description
            <textarea bind:value={editFundDescription} rows="3" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-normal text-slate-900 outline-none focus:border-sky-500"></textarea>
          </label>
          <label class="flex items-center gap-3 rounded-xl border border-slate-200 bg-white px-4 py-3 text-sm font-medium text-slate-700">
            <input type="checkbox" bind:checked={editFundIsPublic} class="h-4 w-4 rounded border-slate-300" />
            Publicly discoverable
          </label>
          <div class="flex justify-end gap-2">
            <button type="button" disabled={Boolean(busyAction)} on:click={() => showEditFund = false} class="rounded-xl border border-slate-300 px-4 py-2.5 text-sm font-semibold text-slate-700 hover:bg-white disabled:opacity-50">Cancel</button>
            <button type="button" disabled={Boolean(busyAction)} on:click={saveFundMetadata} class="rounded-xl bg-sky-600 px-5 py-2.5 text-sm font-semibold text-white hover:bg-sky-500 disabled:opacity-50">
              {busyAction === "update-fund" ? "Saving…" : "Save changes"}
            </button>
          </div>
        </div>

      </FormDialog>
    {/if}

    <nav aria-label="Fund sections" class="mt-5 flex flex-wrap gap-2 rounded-2xl border border-slate-200 bg-white p-2 shadow-sm">
      {#each fundSections as section (section.id)}
        <button type="button" aria-pressed={activeSection === section.id} aria-controls={section.id === "portfolio" ? "fund-portfolio" : `fund-${section.id}`} on:click={() => activeSection = section.id}
          class="rounded-xl px-4 py-2.5 text-sm font-semibold transition focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-sky-500 {activeSection === section.id ? 'bg-slate-950 text-white' : 'text-slate-600 hover:bg-slate-100 hover:text-slate-950'}">{section.label}</button>
      {/each}
    </nav>

    <div id="fund-portfolio" hidden={activeSection !== "portfolio"}>
    {#if isAuthed && (isCreator || isMember)}
      <div class="mt-5 flex flex-wrap gap-2">
        <button type="button" aria-pressed={configuration === "definitions"} aria-controls="fund-asset-workspace" class="rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-700" on:click={()=>configuration=configuration==="definitions"?"":"definitions"}>Manage asset definitions</button>
        <details><summary class="cursor-pointer rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-700">Portfolio settings</summary><div class="mt-2 flex flex-wrap gap-2">
        {#each [{id:"locations",label:"Manage locations"},{id:"currencies",label:"Manage currencies"}] as item}
          <button type="button" aria-pressed={configuration === item.id} aria-controls="fund-configuration" class="rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-700" on:click={()=>configuration=configuration===item.id?"":item.id}>{configuration===item.id?"Close":item.label}</button>
        {/each}
        </div></details>
        <button type="button" aria-expanded={showTreasury} aria-controls="fund-treasury-balances fund-treasury" class="rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-700" on:click={()=>showTreasury=!showTreasury}>{showTreasury?"Close treasury details":"Local treasury · account & details"}</button>
      </div>
    {/if}
    <!-- Keep dependent portfolios mounted so balance and reversal events stay in sync. -->
    {#if isAuthed && (isCreator || isMember)}

      <div id="fund-configuration" hidden={!configuration} class="min-w-0">
        {#if configuration}<button type="button" class="mt-4 text-sm font-semibold text-sky-700" on:click={()=>configuration=""}>← Back to portfolio</button>{/if}
      </div>
      <div id="fund-treasury-balances" hidden={configuration !== "currencies" && !showTreasury} class="min-w-0">
        <FundCurrencies catalogOnly={configuration === "currencies"} {backend} fundId={groupId} {principalText} {isCreator} on:balances={(event)=>treasury=event.detail} on:changed={()=>locationRefresh++} on:currencies={(event) => { fundCurrencies = event.detail.currencies; if (!fundCurrencies.some(c => c.id === proposalCurrencyId && c.enabled)) proposalCurrencyId = fundCurrencies.find(c => c.enabled)?.id ?? ""; }} />
      </div>
      <div id="fund-location-workspace" hidden={Boolean(configuration) && configuration !== "locations"} class="min-w-0">
        <LocationPortfolio {investments} on:configure={(event)=>configuration=event.detail} {manageHoldings} on:manageholdings={()=>manageHoldings=!manageHoldings} view={configuration === "locations" ? "locations" : "portfolio"} on:snapshot={(event)=>{locationPositions=event.detail.positions;fundLocations=event.detail.locations;}} {backend} fundId={groupId} {principalText} {treasury} refreshToken={locationRefresh} on:links={(event)=>linkedMovementEvents=event.detail} on:changed={()=>assetRefresh++} />
      </div>
      <div id="fund-asset-workspace" hidden={!(configuration === "definitions" || (!configuration && manageHoldings))} class="min-w-0">
        <GroupPortfolio view={configuration === "definitions" ? "definitions" : "holdings"} positions={locationPositions} locations={fundLocations} {backend} fundId={groupId} {principalText} {isCreator} members={canonicalMembers} refreshToken={assetRefresh} blockedReversals={linkedMovementEvents} on:changed={()=>locationRefresh++} />
      </div>

    {/if}

    <div id="fund-treasury" hidden={!showTreasury && isAuthed && (isCreator || isMember)}>
    <section class="mt-6 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm">
      <div class="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <div class="text-xs font-semibold uppercase tracking-wide text-slate-400">Local · Fund treasury</div>
          <h2 class="mt-1 text-lg font-semibold text-slate-950">ICP funding address</h2>
          <p class="mt-1 text-sm text-slate-500">Send ICP on the Internet Computer network to this address to fund this Fund.</p>
        </div>
        <button type="button" disabled={!depositAddress} on:click={copyAccount} class="w-fit rounded-xl border border-slate-300 px-3 py-2 text-sm font-semibold text-slate-700 hover:bg-slate-50">Copy</button>
      </div>
      <div bind:this={fundingAddressElement} class="mt-4 select-text break-all rounded-xl bg-slate-950 px-4 py-3 font-mono text-xs text-slate-200">{depositAddress || "Funding address unavailable"}</div>
    </section>
    </div>

    </div>
    {#if isAuthed && (isCreator || isMember)}
      <div id="fund-investments" hidden={activeSection !== "investments"} class="min-w-0">
        <FundInvestments bind:items={investments} {backend} fundId={groupId} {principalText} refreshToken={locationRefresh + assetRefresh} />
      </div>

    {/if}

    <div id="fund-members" hidden={activeSection !== "members"}>
    <section class="mt-6 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm sm:p-6">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h2 class="text-xl font-semibold text-slate-950">Members</h2>
          <p class="mt-1 text-sm text-slate-500">Public visitors may join as observers with zero power. The owner explicitly grants governance power.</p>
        </div>
        {#if isCreator}
          <button type="button" on:click={() => showAddMember = !showAddMember} class="rounded-xl bg-slate-950 px-4 py-2 text-sm font-semibold text-white hover:bg-slate-800">
            {showAddMember ? "Cancel" : "+ Add member"}
          </button>
        {/if}
      </div>

      {#if showAddMember && isCreator}
        <FormDialog label="Add member" busy={Boolean(busyAction)} dismiss={()=>showAddMember = false}>
          <h3 class="mb-3 text-lg font-semibold">Add member</h3>
          {#if dialogError}<p role="alert" class="mb-3 rounded-lg bg-rose-50 p-3 text-sm text-rose-800">{dialogError}</p>{/if}
          <div class="mt-4 grid gap-3 sm:grid-cols-2">
          <input bind:value={newMemberName} aria-label="Member name" placeholder="Member name" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm text-slate-900 outline-none focus:border-sky-500" />
          <input bind:value={newMemberPrincipal} aria-label="Principal" placeholder="Principal" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-mono text-sm text-slate-900 outline-none focus:border-sky-500" />
          <input bind:value={newMemberVotingPower} inputmode="numeric" aria-label="Voting power" placeholder="Voting power" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm text-slate-900 outline-none focus:border-sky-500" />
          <button type="button" disabled={Boolean(busyAction)} on:click={()=>showAddMember = false} class="rounded-xl border border-slate-300 px-4 py-2 text-sm">Cancel</button>
            <button type="button" disabled={Boolean(busyAction)} on:click={addMember} class="rounded-xl bg-sky-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-sky-500 disabled:opacity-50">Add</button>
          </div>
        </FormDialog>
      {/if}

      <div class="mt-4 grid items-start gap-3 xl:grid-cols-2">
        {#each canonicalMembers as member (member.principal.toText())}
          <div class="flex min-w-0 flex-col gap-3 rounded-xl border border-slate-200 p-4 sm:flex-row sm:items-center sm:justify-between">
            <div class="min-w-0 flex-1">
              <div class="flex flex-wrap items-center gap-2">
                {#if editingNameFor === member.principal.toText()}
                  <FormDialog label="Rename member" busy={Boolean(busyAction)} dismiss={()=>cancelNameEdit()}>
                    <h3 class="mb-3 text-lg font-semibold">Rename member</h3>
                    {#if dialogError}<p role="alert" class="mb-3 rounded-lg bg-rose-50 p-3 text-sm text-rose-800">{dialogError}</p>{/if}
                    <input bind:value={editingNameValue} aria-label="Member name" class="min-w-48 rounded-lg border border-slate-300 px-2 py-1.5 text-sm text-slate-900" />
                    <button type="button" disabled={Boolean(busyAction)} on:click={() => saveMemberName(member)} class="text-sm font-semibold text-sky-700 hover:text-sky-900 disabled:opacity-50">Save name</button>
                    <button type="button" disabled={Boolean(busyAction)} on:click={cancelNameEdit} class="text-sm font-semibold text-slate-500 hover:text-slate-700 disabled:opacity-50">Cancel</button>
                  </FormDialog>
                {:else}
                  <span class="font-semibold text-slate-950">{member.name || "Unnamed member"}</span>
                  {#if isCreator}
                    <button type="button" disabled={Boolean(busyAction)} on:click={() => startNameEdit(member)} class="text-xs font-semibold text-slate-500 hover:text-slate-800 disabled:opacity-50">Rename</button>
                  {/if}
                {/if}
                {#if member.principal.toText() === group.creator.toText()}
                  <span class="rounded-full bg-slate-950 px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-white">Owner</span>
                {/if}
              </div>
              <div class="mt-1 break-all font-mono text-xs text-slate-500">{member.principal.toText()}</div>
            </div>
            <div class="flex flex-wrap items-center gap-2">
              {#if BigInt(member.votingPower ?? 0) === 0n}
                <span class="rounded-lg bg-slate-100 px-3 py-1.5 text-sm font-semibold text-slate-600">Observer · no voting power</span>
              {:else}
                <span class="rounded-lg bg-sky-50 px-3 py-1.5 text-sm font-semibold text-sky-700">Power {member.votingPower.toString()}</span>
              {/if}
              {#if isCreator}
                {#if editingPowerFor === member.principal.toText()}
                  <FormDialog label="Set voting power" busy={Boolean(busyAction)} dismiss={()=>cancelPowerEdit()}>
                    <h3 class="mb-3 text-lg font-semibold">Set voting power</h3>
                    {#if dialogError}<p role="alert" class="mb-3 rounded-lg bg-rose-50 p-3 text-sm text-rose-800">{dialogError}</p>{/if}
                    <input bind:value={editingPowerValue} inputmode="numeric" aria-label="Voting power" class="w-24 rounded-lg border border-slate-300 px-2 py-1.5 text-sm text-slate-900" />
                    <button type="button" disabled={Boolean(busyAction)} on:click={() => saveMemberVotingPower(member)} class="text-sm font-semibold text-sky-700 hover:text-sky-900 disabled:opacity-50">Save power</button>
                    <button type="button" disabled={Boolean(busyAction)} on:click={cancelPowerEdit} class="text-sm font-semibold text-slate-500 hover:text-slate-700 disabled:opacity-50">Cancel</button>
                  </FormDialog>
                {:else}
                  <button type="button" disabled={Boolean(busyAction)} on:click={() => startPowerEdit(member)} class="text-sm font-semibold text-sky-700 hover:text-sky-900 disabled:opacity-50">Set power</button>
                {/if}
                {#if member.principal.toText() !== group.creator.toText()}
                  <button type="button" disabled={Boolean(busyAction)} on:click={() => removeMember(member)} class="text-sm font-semibold text-rose-600 hover:text-rose-700 disabled:opacity-50">Remove</button>
                {/if}
              {/if}
            </div>
          </div>
        {/each}
      </div>
    </section>
    </div>

    <div id="fund-proposals" hidden={activeSection !== "proposals"}>
    <section class="mt-6 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm sm:p-6">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h2 class="text-xl font-semibold text-slate-950">Proposals</h2>
          <p class="mt-1 text-sm text-slate-500">A proposal is approved only when Yes voting power exceeds 50% of total fund voting power.</p>
        </div>
        {#if canGovern}
          <button type="button" on:click={() => showCreateProposal = !showCreateProposal} class="rounded-xl bg-sky-600 px-4 py-2 text-sm font-semibold text-white hover:bg-sky-500">
            {showCreateProposal ? "Cancel" : "+ New proposal"}
          </button>
        {/if}
      </div>

      {#if isMember && !canGovern}
        <div class="mt-4 rounded-xl border border-sky-200 bg-sky-50 px-4 py-3 text-sm text-sky-800">
          You joined this public fund as an observer. Observation does not grant governance power; the fund owner must explicitly assign voting power before you can create proposals or vote.
        </div>
      {/if}

      <div class="mt-4 rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
        Approval currently represents a governance decision. The Group Fund code does not yet execute the treasury transfer automatically, so approved proposals should be treated as <strong>execution pending</strong> until an execution receipt exists.
      </div>

      {#if showCreateProposal && canGovern}
        <FormDialog label="New proposal" busy={Boolean(busyAction)} dismiss={()=>showCreateProposal = false}>
          <h3 class="mb-3 text-lg font-semibold">New proposal</h3>
          {#if dialogError}<p role="alert" class="mb-3 rounded-lg bg-rose-50 p-3 text-sm text-rose-800">{dialogError}</p>{/if}
          <div class="mt-4 grid gap-4">
          <div class="grid gap-4 lg:grid-cols-2">
            <label class="grid gap-1.5 text-sm font-medium text-slate-700">
              Title
              <input bind:value={proposalTitle} placeholder="What should the fund do?" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-normal text-slate-900 outline-none focus:border-sky-500" />
            </label>
            <label class="grid gap-1.5 text-sm font-medium text-slate-700">
              Amount ({selectedProposalCurrency?.symbol ?? "select currency"})
              <input bind:value={proposalAmount} inputmode="decimal" placeholder="0.00" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-normal text-slate-900 outline-none focus:border-sky-500" />
            </label>
          </div>
          {#if isCreator}<button type="button" class="text-left text-sm font-semibold text-sky-700" on:click={()=>{showCreateProposal=false;activeSection="portfolio";configuration="currencies";}}>Manage proposal currencies</button>{/if}
          <label class="grid gap-1.5 text-sm font-medium text-slate-700">Proposal currency
            <select bind:value={proposalCurrencyId} class="rounded-xl border border-slate-300 bg-white px-3 py-2.5">{#each fundCurrencies.filter(c => c.enabled) as c}<option value={c.id}>{c.symbol} · {c.id}</option>{/each}</select>
          </label>
          <label class="grid gap-1.5 text-sm font-medium text-slate-700">
            Recipient Principal
            <input bind:value={proposalRecipient} placeholder="aaaaa-aa…" class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-mono font-normal text-slate-900 outline-none focus:border-sky-500" />
          </label>
          <label class="grid gap-1.5 text-sm font-medium text-slate-700">
            Rationale
            <textarea bind:value={proposalDescription} rows="4" placeholder="Explain the purpose, expected outcome, and why this amount is appropriate." class="rounded-xl border border-slate-300 bg-white px-3 py-2.5 font-normal text-slate-900 outline-none focus:border-sky-500"></textarea>
          </label>
          <div class="flex flex-wrap justify-end gap-2">
            <button type="button" disabled={Boolean(busyAction)} on:click={()=>showCreateProposal = false} class="rounded-xl border border-slate-300 px-4 py-2 text-sm">Cancel</button>
            <button type="button" disabled={Boolean(busyAction)} on:click={createProposal} class="rounded-xl bg-slate-950 px-5 py-2.5 text-sm font-semibold text-white hover:bg-slate-800 disabled:opacity-50">
              {busyAction === "create-proposal" ? "Creating…" : "Create proposal"}
            </button>
          </div>
        </div>
        </FormDialog>

      {/if}

      {#if proposals.length === 0}
        <div class="mt-5 rounded-2xl border border-dashed border-slate-300 px-5 py-10 text-center text-sm text-slate-500">No proposals yet.</div>
      {:else}
        <div class="mt-5 grid gap-4 xl:grid-cols-2">
          {#each proposals as proposal (proposal.id)}
            {@const yesPower = votePowerFor(proposal.yesVotes)}
            {@const noPower = votePowerFor(proposal.noVotes)}
            {@const yesPercent = percent(yesPower)}
            {@const noPercent = percent(noPower)}
            <article class="rounded-2xl border border-slate-200 p-5">
              <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
                <div class="min-w-0">
                  <div class="text-xs font-semibold uppercase tracking-wide text-slate-400">Proposal #{proposal.id.toString()}</div>
                  <h3 class="mt-1 text-lg font-semibold text-slate-950">{proposal.title}</h3>
                  <p class="mt-2 text-sm leading-6 text-slate-600">{proposal.description}</p>
                </div>
                <span class="w-fit rounded-full border px-2.5 py-1 text-xs font-semibold {statusClass(proposal.status)}">{statusLabel(proposal.status)}</span>
              </div>

              <div class="mt-4 grid gap-3 md:grid-cols-3">
                <div class="rounded-xl bg-slate-50 p-3">
                  <div class="text-[11px] font-semibold uppercase tracking-wide text-slate-400">Amount</div>
                  <div class="mt-1 font-semibold text-slate-900">{formatTokenAmount(proposal.amount, Number(proposal.currencyDefinition.decimals))} {proposal.currencyDefinition.symbol}</div>
                </div>
                <div class="rounded-xl bg-slate-50 p-3 md:col-span-2">
                  <div class="text-[11px] font-semibold uppercase tracking-wide text-slate-400">Recipient</div>
                  <div class="mt-1 break-all font-mono text-xs text-slate-700">{proposal.recipient.toText()}</div>
                </div>
              </div>

              <div class="mt-4">
                <div class="flex justify-between text-xs text-slate-500">
                  <span>Yes power {yesPower.toString()} · {yesPercent.toFixed(1)}%</span>
                  <span>No power {noPower.toString()} · {noPercent.toFixed(1)}%</span>
                </div>
                <div class="mt-2 flex h-2 overflow-hidden rounded-full bg-slate-100">
                  <div class="bg-emerald-500" style={`width: ${Math.min(100, yesPercent)}%`}></div>
                  <div class="bg-rose-400" style={`width: ${Math.min(100 - Math.min(100, yesPercent), noPercent)}%`}></div>
                </div>
                <div class="mt-2 text-xs text-slate-400">Total voting power: {totalVotingPower.toString()} · Created {formatDate(proposal.createdAt)}</div>
              </div>

              {#if statusKey(proposal.status) === "accepted"}
                <div class="mt-4 rounded-xl border border-emerald-200 bg-emerald-50 px-3 py-2 text-xs text-emerald-800">Approved by governance · treasury execution is still pending.</div>
              {/if}

              {#if statusKey(proposal.status) === "active"}
                <div class="mt-4 flex flex-wrap items-center gap-2">
                  {#if canGovern}
                    {#if hasVoted(proposal)}
                      <span class="rounded-lg bg-slate-100 px-3 py-2 text-sm font-semibold text-slate-600">Vote recorded</span>
                    {:else}
                      <button type="button" disabled={Boolean(busyAction)} on:click={() => voteOnProposal(proposal, true)} class="rounded-xl bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-500 disabled:opacity-50">Vote yes</button>
                      <button type="button" disabled={Boolean(busyAction)} on:click={() => voteOnProposal(proposal, false)} class="rounded-xl border border-rose-300 px-4 py-2 text-sm font-semibold text-rose-700 hover:bg-rose-50 disabled:opacity-50">Vote no</button>
                    {/if}
                  {/if}
                  {#if isCreator}
                    <button type="button" disabled={Boolean(busyAction)} on:click={() => closeProposalAsRejected(proposal)} class="rounded-xl border border-slate-300 px-4 py-2 text-sm font-semibold text-slate-600 hover:bg-slate-50 disabled:opacity-50">Close as rejected</button>
                  {/if}
                </div>
              {/if}
            </article>
          {/each}
        </div>
      {/if}
    </section>
    </div>
  {:else}
    <section class="rounded-2xl border border-slate-700 bg-slate-900/70 px-6 py-14 text-center text-slate-300">Loading fund…</section>
  {/if}
</div>
