#!/usr/bin/env bash
# Local-only integration test. Test fixture bypasses only Fund creation eligibility;
# every Portfolio operation executes the unmodified production actor after upgrade.
set -euo pipefail
export DFX_WARNING=-mainnet_plaintext_identity
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TASK_TMP="$(mktemp -d)"
FIXTURE_CANISTER="portfolio-e2e"
cleanup() { if [[ -f "$TASK_TMP/dfx.json" ]]; then (cd "$TASK_TMP" && dfx stop >/dev/null 2>&1) || true; fi; rm -rf "$TASK_TMP"; }
trap cleanup EXIT
for role in owner member outsider; do
  dfx identity new "portfolio-test-$role" --storage-mode plaintext >/dev/null 2>&1 || true
done
OWNER="$(dfx identity get-principal --identity portfolio-test-owner)"
MEMBER="$(dfx identity get-principal --identity portfolio-test-member)"
OUTSIDER="$(dfx identity get-principal --identity portfolio-test-outsider)"
# A separate project and state directory keep this from resetting any developer replica.
cp -R src/backend "$TASK_TMP/backend"
cp test/fixtures/FundLedger.mo "$TASK_TMP/FundLedger.mo"
python3 - "$TASK_TMP" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
p = root / 'backend/main.mo'
s = p.read_text()
needle = 'persistent actor Defunds{'
assert s.count(needle) == 1
s = s.replace(needle, needle + '''
  // Generated test fixture only; removed by upgrade before exercising Portfolio.
  public shared ({ caller }) func portfolioTestCreateFund() : async Nat {
    groups.createGroupFund(caller, "Portfolio test", "Local fixture", true, #ICP).id
  };
  public shared ({ caller }) func portfolioTestCreateAIFund() : async Nat {
    groups.createAIAgentFund(caller, "AI test", "Local fixture", true, {
      strategy = #balanced; riskTolerance = 50; maxAllocationPct = 25;
      autoApproveThreshold = 75; enabled = true;
    }).groupFund.id
  };
''')
p.write_text(s)
(root / 'dfx.json').write_text(json.dumps({
 'canisters': {'portfolio-e2e': {'type':'motoko','main':'backend/main.mo','args':'--enhanced-orthogonal-persistence'}, 'fund-test-ledger': {'type':'motoko','main':'FundLedger.mo','args':'--enhanced-orthogonal-persistence'}},
 'networks': {'local': {'bind':'127.0.0.1:4957','type':'ephemeral'}}, 'version': 1
}))
PY
CACHE="$(dfx cache show)"
# Compile production source independently. No test-only endpoint in this WASM.
"$CACHE/moc" --enhanced-orthogonal-persistence --package base "$CACHE/base" -o "$TASK_TMP/production.wasm" src/backend/main.mo
# dfx needs the current production Candid for all post-upgrade calls.
"$CACHE/moc" --idl --enhanced-orthogonal-persistence --package base "$CACHE/base" -o "$TASK_TMP/production.wasm" src/backend/main.mo
cd "$TASK_TMP"
dfx start --clean --background
dfx deploy "$FIXTURE_CANISTER" --identity portfolio-test-owner
call() { local who="$1" method="$2" args="$3"; dfx canister call "$FIXTURE_CANISTER" "$method" "$args" --network local --identity "$who"; }
ok() { if ! grep -Eq '(^|[[:space:]])ok([[:space:]]|=|\})' <<< "$1"; then echo "Expected ok: $1" >&2; exit 1; fi; }
err() { if ! grep -Eq '(^|[[:space:]])err([[:space:]]|=|\})' <<< "$1"; then echo "Expected err: $1" >&2; exit 1; fi; }
contains() { if ! grep -Fq "$2" <<< "${1//_/}"; then echo "Missing '$2' in: $1" >&2; exit 1; fi; }
call portfolio-test-owner portfolioTestCreateFund '()' >/dev/null
call portfolio-test-outsider portfolioTestCreateFund '()' >/dev/null
call portfolio-test-owner portfolioTestCreateAIFund '()' >/dev/null
# Preserve fixture-created groups through the real upgrade hooks.
dfx canister install "$FIXTURE_CANISTER" --mode upgrade --wasm-memory-persistence keep --upgrade-unchanged --wasm "$TASK_TMP/production.wasm" --network local --identity portfolio-test-owner
cp "$TASK_TMP/production.did" "$TASK_TMP/.dfx/local/canisters/$FIXTURE_CANISTER/$FIXTURE_CANISTER.did"
ok "$(call portfolio-test-owner addGroupMember "(1, \"Observer\", principal \"$MEMBER\", 0)")"
CREATE='(1, "create-asset", variant { create = record { name="ETH"; category="crypto"; unit="ETH"; decimals=2:nat8; quantity=200; source=null; note="opening" } })'
RESULT="$(call portfolio-test-owner writeFundPortfolio "$CREATE")"; ok "$RESULT"; contains "$RESULT" 'quantity = 200'
ok "$(call portfolio-test-owner writeFundPortfolio "$CREATE")" # same request, one asset/event
READ='(1, 0, 100, false)'
ok "$(call portfolio-test-member listFundPortfolioAssets "$READ")" # zero voting power
err "$(call portfolio-test-outsider listFundPortfolioAssets "$READ")" # even public Fund
err "$(call anonymous listFundPortfolioAssets "$READ")"
CHANGE='(1, "increase", variant { change = record {assetId=1; expectedRevision=1; change=variant {increase=100}; note="add"} })'
err "$(call portfolio-test-member writeFundPortfolio "$CHANGE")"
ok "$(call portfolio-test-owner setFundPortfolioManager "(1, principal \"$MEMBER\", true)")"
RESULT="$(call portfolio-test-member writeFundPortfolio "$CHANGE")"; ok "$RESULT"; contains "$RESULT" 'quantity = 300'
ok "$(call portfolio-test-member writeFundPortfolio "$CHANGE")" # no duplicate increase
err "$(call portfolio-test-owner writeFundPortfolio '(1, "stale", variant {change=record {assetId=1;expectedRevision=1;change=variant {decrease=50};note=""}})')"
err "$(call portfolio-test-outsider writeFundPortfolio '(2, "cross-fund", variant {change=record {assetId=1;expectedRevision=2;change=variant {decrease=50};note=""}})')"
RESULT="$(call portfolio-test-owner writeFundPortfolio '(1, "sell", variant {change=record {assetId=1;expectedRevision=2;change=variant {decrease=50};note="sell"}})')"; ok "$RESULT"; contains "$RESULT" 'quantity = 250'
err "$(call portfolio-test-owner writeFundPortfolio '(1, "overdraw", variant {change=record {assetId=1;expectedRevision=3;change=variant {decrease=251};note=""}})')"
ok "$(call portfolio-test-owner writeFundPortfolio '(1, "value", variant {change=record {assetId=1;expectedRevision=3;change=variant {valuation=record {amount=720000;currency="USD";decimals=2:nat8}};note="value"}})')"
# Upgrade populated Portfolio: assets, valuations, grants, receipts and histories persist.
BEFORE="$(call portfolio-test-owner listFundPortfolioAssets "$READ")"
HISTORY="$(call portfolio-test-owner listFundPortfolioHistory '(1,1,0,100)')"
dfx canister install "$FIXTURE_CANISTER" --mode upgrade --wasm-memory-persistence keep --upgrade-unchanged --wasm "$TASK_TMP/production.wasm" --network local --identity portfolio-test-owner
AFTER="$(call portfolio-test-owner listFundPortfolioAssets "$READ")"
[[ "$BEFORE" == "$AFTER" ]] || { echo 'Assets changed across upgrade' >&2; exit 1; }
[[ "$HISTORY" == "$(call portfolio-test-owner listFundPortfolioHistory '(1,1,0,100)')" ]] || { echo 'History changed across upgrade' >&2; exit 1; }
MANAGERS="$(call portfolio-test-owner getFundPortfolioManagers '(1)')"; ok "$MANAGERS"; contains "$MANAGERS" "$MEMBER"
ok "$(call portfolio-test-owner writeFundPortfolio "$CREATE")" # receipt persisted; no extra event
[[ "$HISTORY" == "$(call portfolio-test-owner listFundPortfolioHistory '(1,1,0,100)')" ]] || { echo 'Retry appended duplicate history' >&2; exit 1; }
ok "$(call portfolio-test-owner removeGroupMember "(1, principal \"$MEMBER\")")"
err "$(call portfolio-test-member listFundPortfolioAssets "$READ")"
ok "$(call portfolio-test-owner addGroupMember "(1, \"Observer\", principal \"$MEMBER\", 0)")"
err "$(call portfolio-test-member writeFundPortfolio '(1, "removed-manager", variant {change=record {assetId=1;expectedRevision=4;change=variant {increase=1};note=""}})')"
ok "$(call portfolio-test-owner writeFundPortfolio '(1, "reverse", variant {change=record {assetId=1;expectedRevision=4;change=variant {reverse=3};note="correct sale"}})')"
err "$(call portfolio-test-owner writeFundPortfolio '(1, "reverse-again", variant {change=record {assetId=1;expectedRevision=5;change=variant {reverse=3};note=""}})')"
ok "$(call portfolio-test-owner writeFundPortfolio '(1, "exit", variant {change=record {assetId=1;expectedRevision=5;change=variant {decrease=300};note="exit"}})')"
ok "$(call portfolio-test-owner writeFundPortfolio '(1, "archive", variant {change=record {assetId=1;expectedRevision=6;change=variant {archive=true};note="archive"}})')"
RESULT="$(call portfolio-test-owner listFundPortfolioAssets "$READ")"; ok "$RESULT"; contains "$RESULT" 'vec {}'
ok "$(call portfolio-test-owner listFundPortfolioHistory '(1,1,0,100)')"

# Multi-currency configuration and proposal snapshots use production endpoints.
err "$(call portfolio-test-member addFundManualCurrency '(1,"CAD","Canadian dollar",2:nat8)')"
ok "$(call portfolio-test-owner addFundManualCurrency '(1,"CAD","Canadian dollar",2:nat8)')"
err "$(call portfolio-test-owner addFundManualCurrency '(1,"CAD","Different precision",3:nat8)')"
err "$(call portfolio-test-owner addFundManualCurrency '(1,"bad code","Invalid",2:nat8)')"
ok "$(call portfolio-test-owner createGroupProposalWithCurrency "(1,\"CAD expense\",\"Accounting proposal\",principal \"$MEMBER\",12345,\"manual:CAD\")")"
ok "$(call portfolio-test-owner setFundCurrencyEnabled '(1,"manual:CAD",false)')"
err "$(call portfolio-test-owner createGroupProposalWithCurrency "(1,\"Disabled\",\"Must fail\",principal \"$MEMBER\",1,\"manual:CAD\")")"
RESULT="$(call portfolio-test-owner getGroupProposalsWithCurrency '(1)')"; ok "$RESULT"; contains "$RESULT" 'amount = 12345'; contains "$RESULT" 'symbol = "CAD"'; contains "$RESULT" 'decimals = 2'
dfx deploy fund-test-ledger --identity portfolio-test-owner
LEDGER="$(dfx canister id fund-test-ledger --network local)"
ok "$(call portfolio-test-owner addFundLedgerCurrency "(1,principal \"$LEDGER\")")"
err "$(call portfolio-test-owner addFundLedgerCurrency "(1,principal \"$LEDGER\")")"
ACCOUNT="$(call portfolio-test-owner getFundTreasuryAccount '(1)')"; ok "$ACCOUNT"
SUBACCOUNT="$(python3 - "$ACCOUNT" <<'PY_SUB'
import re,sys
m=re.search(r'subaccount\s*=\s*(blob\s+"(?:\\.|[^"\\])*")',sys.argv[1])
assert m, 'Missing fund subaccount in Candid output'
print(m.group(1))
PY_SUB
)"
BACKEND="$(dfx canister id "$FIXTURE_CANISTER" --network local)"
dfx canister call fund-test-ledger setTestBalance "(record {owner=principal \"$BACKEND\";subaccount=opt $SUBACCOUNT},2500000)" --network local >/dev/null
RESULT="$(call portfolio-test-owner getFundTreasuryBalances '(1)')"; ok "$RESULT"; contains "$RESULT" 'symbol = "TEST"'; contains "$RESULT" 'ok = 2500000'; contains "$RESULT" 'decimals = 6'
# Repeated reads are snapshots, not additive manual credits.
RESULT="$(call portfolio-test-owner getFundTreasuryBalances '(1)')"; contains "$RESULT" 'ok = 2500000'
err "$(call portfolio-test-outsider getFundTreasuryBalances '(1)')"
err "$(call anonymous getFundTreasuryBalances '(1)')"
ok "$(call portfolio-test-outsider addFundLedgerCurrency "(2,principal \"$LEDGER\")")"
RESULT="$(call portfolio-test-outsider getFundTreasuryBalances '(2)')"; contains "$RESULT" 'ok = 0'
# Disabling a token stops new proposals but must not hide an existing balance.
ok "$(call portfolio-test-owner setFundCurrencyEnabled "(1,\"ic:$LEDGER\",false)")"
RESULT="$(call portfolio-test-owner getFundTreasuryBalances '(1)')"; contains "$RESULT" 'ok = 2500000'
CURRENCIES="$(call portfolio-test-owner getFundCurrencies '(1)')"
PROPOSALS="$(call portfolio-test-owner getGroupProposalsWithCurrency '(1)')"
dfx canister install "$FIXTURE_CANISTER" --mode upgrade --wasm-memory-persistence keep --upgrade-unchanged --wasm "$TASK_TMP/production.wasm" --network local --identity portfolio-test-owner
[[ "$CURRENCIES" == "$(call portfolio-test-owner getFundCurrencies '(1)')" ]] || { echo 'Currencies lost across upgrade' >&2; exit 1; }
[[ "$PROPOSALS" == "$(call portfolio-test-owner getGroupProposalsWithCurrency '(1)')" ]] || { echo 'Proposal denomination lost across upgrade' >&2; exit 1; }
RESULT="$(call portfolio-test-owner getFundTreasuryBalances '(1)')"; contains "$RESULT" 'ok = 2500000'
# AI scoring must ignore non-active foreign-currency proposal history.
# Existing CAD proposal is #1; the AI fixture was seeded as Fund #3.
ok "$(call portfolio-test-owner createGroupProposal "(3,\"Default asset proposal\",\"AI eligible\",principal \"$MEMBER\",100)")"
ok "$(call portfolio-test-owner addFundManualCurrency '(3,"CAD","Canadian dollar",2:nat8)')"
ok "$(call portfolio-test-owner createGroupProposalWithCurrency "(3,\"Foreign currency\",\"Blocks only while active\",principal \"$MEMBER\",100,\"manual:CAD\")")"
err "$(call portfolio-test-owner runAIEvaluation '(3)')"
ok "$(call portfolio-test-owner cancelGroupProposal '(3,3)')"
RESULT="$(call portfolio-test-owner runAIEvaluation '(3)')"; ok "$RESULT"; contains "$RESULT" 'proposalId = 2'
ok "$(call portfolio-test-owner createGroupProposalWithCurrency "(3,\"Approved foreign\",\"Closed by vote\",principal \"$MEMBER\",100,\"manual:CAD\")")"
err "$(call portfolio-test-owner runAIEvaluation '(3)')"
ok "$(call portfolio-test-owner voteOnProposal '(3,4,true)')"
RESULT="$(call portfolio-test-owner runAIEvaluation '(3)')"; ok "$RESULT"; contains "$RESULT" 'proposalId = 2'
ok "$(call portfolio-test-owner createGroupProposalWithCurrency "(3,\"Rejected foreign\",\"Closed by vote\",principal \"$MEMBER\",100,\"manual:CAD\")")"
err "$(call portfolio-test-owner runAIEvaluation '(3)')"
ok "$(call portfolio-test-owner voteOnProposal '(3,5,false)')"
RESULT="$(call portfolio-test-owner runAIEvaluation '(3)')"; ok "$RESULT"; contains "$RESULT" 'proposalId = 2'
# Locations reuse existing holdings and atomically record manual movements.
err "$(call portfolio-test-member writeFundLocationPortfolio '(1,"member-location",variant {addLocation=record {name="Denied";kind=variant {storage="denied"}}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"location-a",variant {addLocation=record {name="Location A";kind=variant {storage="warehouse-a"}}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"location-a",variant {addLocation=record {name="Location A";kind=variant {storage="warehouse-a"}}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"location-b",variant {addLocation=record {name="Location B";kind=variant {storage="warehouse-b"}}})')"
err "$(call portfolio-test-owner writeFundLocationPortfolio "(1,\"treasury-alias\",variant {addLocation=record {name=\"Not external\";kind=variant {wallet=record {owner=principal \"$BACKEND\";subaccount=null}}}})")"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"holding-a",variant {create=record {definition=variant {currency="manual:CAD"};locationId=1;quantity=1000;note="Fund share"}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"holding-b",variant {create=record {definition=variant {currency="manual:CAD"};locationId=2;quantity=0;note="Destination"}})')"
MOVE='(1,"move-cad",variant {move=record {sourceId=2;targetId=3;sourceRevision=1;targetRevision=1;quantity=200;fee=10;note="Already moved externally"}})'
RESULT="$(call portfolio-test-owner writeFundLocationPortfolio "$MOVE")";ok "$RESULT"
SOURCE_EVENT="$(python3 - "$RESULT" <<'PY_MOVE'
import re,sys
m=re.search(r'sourceEventId\s*=\s*([0-9_]+)',sys.argv[1]);assert m
print(m.group(1).replace('_',''))
PY_MOVE
)"
ok "$(call portfolio-test-owner writeFundLocationPortfolio "$MOVE")"
RESULT="$(call portfolio-test-owner getFundLocationPortfolio '(1)')";ok "$RESULT";contains "$RESULT" 'quantity = 790';contains "$RESULT" 'quantity = 200'
err "$(call portfolio-test-owner writeFundPortfolio "(1,\"reverse-linked\",variant {change=record {assetId=2;expectedRevision=2;change=variant {reverse=$SOURCE_EVENT};note=\"Must not reverse one side\"}})")"
err "$(call portfolio-test-owner writeFundPortfolio '(1,"location:reserved:out",variant {change=record {assetId=2;expectedRevision=2;change=variant {increase=1};note=""}})')"
# Canonical network/address identity, same address on two chains, and migration guards.
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"eth-location",variant {addLocation=record {name="Ethereum";kind=variant {chainAccount=record {network="eip155:1";address="0xAbCd000000000000000000000000000000001234"}}}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"base-location",variant {addLocation=record {name="Base";kind=variant {chainAccount=record {network="eip155:8453";address="0xabcd000000000000000000000000000000001234"}}}})')"
err "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"duplicate-chain",variant {addLocation=record {name="Duplicate";kind=variant {chainAccount=record {network="eip155:1";address="0xabcd000000000000000000000000000000001234"}}}})')"
NETWORK_EDIT='(1,"network-edit",variant {setLocationNetwork=record {id=3;expectedRevision=1;network="eip155:10";address="0xabcd000000000000000000000000000000001234"}})'
err "$(call portfolio-test-member writeFundLocationPortfolio "$NETWORK_EDIT")"
ok "$(call portfolio-test-owner writeFundLocationPortfolio "$NETWORK_EDIT")"
ok "$(call portfolio-test-owner writeFundLocationPortfolio "$NETWORK_EDIT")"
err "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"stale-chain",variant {setLocationNetwork=record {id=3;expectedRevision=1;network="eip155:1";address="0xabcd000000000000000000000000000000001234"}})')"
ok "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"located-chain-holding",variant {create=record {definition=variant {currency="manual:CAD"};locationId=3;quantity=0;note="No silent relabel"}})')"
err "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"relabel-holding",variant {setLocationNetwork=record {id=3;expectedRevision=2;network="eip155:1";address="0xabcd000000000000000000000000000000001234"}})')"
BEFORE_POSITIONS="$(call portfolio-test-owner getFundLocationPortfolio '(1)')"
err "$(call portfolio-test-owner writeFundLocationPortfolio '(1,"stale-destination",variant {move=record {sourceId=2;targetId=3;sourceRevision=2;targetRevision=1;quantity=100;fee=0;note="No partial debit"}})')"
[[ "$BEFORE_POSITIONS" == "$(call portfolio-test-owner getFundLocationPortfolio '(1)')" ]] || { echo 'Movement partially changed holdings' >&2;exit 1; }
err "$(call portfolio-test-outsider getFundLocationPortfolio '(1)')"
err "$(call anonymous listFundLocationHistory '(1,0,100)')"
err "$(call portfolio-test-outsider writeFundLocationPortfolio '(2,"cross-location",variant {create=record {definition=variant {currency="ic:ryjl3-tyaaa-aaaaa-aaaba-cai"};locationId=1;quantity=1;note="Denied"}})')"
# Investment journal: permissions, canonical metadata, stale writes and upgrade replay.
ok "$(call portfolio-test-owner setFundCurrencyEnabled '(1,"manual:CAD",true)')"
BEFORE_POSITIONS="$(call portfolio-test-owner getFundLocationPortfolio '(1)')"
INV_CREATE='(1,"investment-create",variant {create=record {name="CAD strategy";definition=variant {currency="manual:CAD"};assetName="Canadian dollar";unit="CAD";decimals=2:nat8;currencyId="manual:CAD";currency="CAD";moneyDecimals=2:nat8}})'
err "$(call portfolio-test-member writeFundInvestment "$INV_CREATE")"
err "$(call portfolio-test-outsider listFundInvestments '(1,0,100)')"
err "$(call anonymous listFundInvestmentHistory '(1,1,0,100)')"
ok "$(call portfolio-test-owner writeFundInvestment "$INV_CREATE")"
ok "$(call portfolio-test-member listFundInvestments '(1,0,100)')"
INV_BUY='(1,"investment-buy",variant {"record"=record {id=1;expectedRevision=1;action=variant {buy=record {locationId=1;quantity=100;amount=1000;fee=0}};note="Confirmed external buy"}})'
ok "$(call portfolio-test-owner writeFundInvestment "$INV_BUY")"
ok "$(call portfolio-test-owner writeFundInvestment "$INV_BUY")"
err "$(call portfolio-test-owner writeFundInvestment '(1,"stale-investment",variant {"record"=record {id=1;expectedRevision=1;action=variant {expense=1};note=""}})')"
err "$(call portfolio-test-outsider writeFundInvestment '(2,"cross-investment",variant {"record"=record {id=1;expectedRevision=2;action=variant {expense=1};note=""}})')"
err "$(call portfolio-test-owner writeFundInvestment '(1,"invalid-location",variant {"record"=record {id=1;expectedRevision=2;action=variant {buy=record {locationId=999;quantity=1;amount=1;fee=0}};note=""}})')"
ok "$(call portfolio-test-owner writeFundInvestment '(1,"investment-sell",variant {"record"=record {id=1;expectedRevision=2;action=variant {sell=record {locationId=1;quantity=30;amount=400;fee=0}};note="Partial exit"}})')"
ok "$(call portfolio-test-owner writeFundInvestment '(1,"investment-value",variant {"record"=record {id=1;expectedRevision=3;action=variant {valuation=record {amount=650;source="manual estimate"}};note=""}})')"
# Opening entries exercise the real Candid variant, authorization and upgrade persistence.
OPEN_CREATE='(1,"opening-create",variant {create=record {name="Opening strategy";definition=variant {currency="manual:CAD"};assetName="Canadian dollar";unit="CAD";decimals=2:nat8;currencyId="manual:CAD";currency="CAD";moneyDecimals=2:nat8}})'
ok "$(call portfolio-test-owner writeFundInvestment "$OPEN_CREATE")"
OPEN_ENTRY='(1,"opening-entry",variant {"record"=record {id=2;expectedRevision=1;action=variant {opening=record {locationId=1;quantity=100;amount=1600}};note="Historical statement"}})'
err "$(call portfolio-test-member writeFundInvestment "$OPEN_ENTRY")"
ok "$(call portfolio-test-owner writeFundInvestment "$OPEN_ENTRY")"
ok "$(call portfolio-test-owner writeFundInvestment "$OPEN_ENTRY")"
OPEN_HISTORY="$(call portfolio-test-owner listFundInvestmentHistory '(1,2,0,100)')";ok "$OPEN_HISTORY"
INV_ITEMS="$(call portfolio-test-owner listFundInvestments '(1,0,100)')";ok "$INV_ITEMS";contains "$INV_ITEMS" 'cost = 700';contains "$INV_ITEMS" 'realized = 100';contains "$INV_ITEMS" 'quantity = 70'
INV_HISTORY="$(call portfolio-test-owner listFundInvestmentHistory '(1,1,0,100)')";ok "$INV_HISTORY"
[[ "$BEFORE_POSITIONS" == "$(call portfolio-test-owner getFundLocationPortfolio '(1)')" ]] || { echo 'Journal changed Portfolio balances' >&2;exit 1; }
# Strategy storage uses the same actor authorization; journal writes never move funds.
STRATEGY='(1,"strategy-create",variant {policy=record {expectedRevision=0;rules=record {maxWeight=25;staleDays=7;shock=20;thesis="Long term; reassess concentration"}}})'
err "$(call portfolio-test-member writeFundInvestmentStrategy "$STRATEGY")"
err "$(call portfolio-test-outsider getFundInvestmentStrategy '(1)')"
err "$(call anonymous getFundInvestmentStrategy '(1)')"
ok "$(call portfolio-test-owner writeFundInvestmentStrategy "$STRATEGY")"
ok "$(call portfolio-test-owner writeFundInvestmentStrategy "$STRATEGY")"
ok "$(call portfolio-test-member getFundInvestmentStrategy '(1)')"
err "$(call portfolio-test-owner writeFundInvestmentStrategy '(1,"stale-strategy",variant {policy=record {expectedRevision=0;rules=record {maxWeight=25;staleDays=7;shock=20;thesis="Stale"}}})')"
REVIEW_AT="$(python3 -c 'import time;print(time.time_ns()+86400000000000)')"
DECISION="(1,\"decision-create\",variant {decision=record {investmentId=1;investmentRevision=4;policyRevision=1;action=variant {hold};rationale=\"Review next day\";reviewAt=$REVIEW_AT}})"
ok "$(call portfolio-test-owner writeFundInvestmentStrategy "$DECISION")"
ok "$(call portfolio-test-owner writeFundInvestmentStrategy "$DECISION")"
err "$(call portfolio-test-owner writeFundInvestmentStrategy '(1,"stale-decision",variant {decision=record {investmentId=1;investmentRevision=1;policyRevision=1;action=variant {hold};rationale="Stale";reviewAt=1}})')"
# Follow-up review authorization, optimistic checks and append-only history.
REVIEW="(1,\"review-create\",record {decisionId=1;expectedRevision=0;investmentRevision=4;policyRevision=1;outcome=variant {maintain};conclusion=\"Thesis checked\";nextAction=\"Review valuation tomorrow\";nextReviewAt=opt $REVIEW_AT})"
err "$(call portfolio-test-member writeFundInvestmentReview "$REVIEW")"
err "$(call portfolio-test-outsider getFundInvestmentReviewQueue '(1)')"
err "$(call anonymous getFundInvestmentReviewHistory '(1,1,0,50)')"
err "$(call portfolio-test-owner writeFundInvestmentReview '(1,"review-missing",record {decisionId=999;expectedRevision=0;investmentRevision=4;policyRevision=1;outcome=variant {close};conclusion="Missing";nextAction="None";nextReviewAt=null})')"
err "$(call portfolio-test-owner writeFundInvestmentReview '(1,"review-stale-investment",record {decisionId=1;expectedRevision=0;investmentRevision=1;policyRevision=1;outcome=variant {close};conclusion="Stale";nextAction="None";nextReviewAt=null})')"
ok "$(call portfolio-test-owner writeFundInvestmentReview "$REVIEW")"
ok "$(call portfolio-test-owner writeFundInvestmentReview "$REVIEW")"
err "$(call portfolio-test-owner writeFundInvestmentReview '(1,"review-stale",record {decisionId=1;expectedRevision=0;investmentRevision=4;policyRevision=1;outcome=variant {close};conclusion="Stale";nextAction="None";nextReviewAt=null})')"
REVIEW_QUEUE="$(call portfolio-test-member getFundInvestmentReviewQueue '(1)')";ok "$REVIEW_QUEUE";contains "$REVIEW_QUEUE" 'revision = 1'
REVIEW_HISTORY="$(call portfolio-test-member getFundInvestmentReviewHistory '(1,1,0,50)')";ok "$REVIEW_HISTORY"
STRATEGY_BEFORE="$(call portfolio-test-owner getFundInvestmentStrategy '(1)')";ok "$STRATEGY_BEFORE";contains "$STRATEGY_BEFORE" 'decisionCount = 1'
LOCATION_HISTORY="$(call portfolio-test-owner listFundLocationHistory '(1,0,100)')";ok "$LOCATION_HISTORY"
dfx canister install "$FIXTURE_CANISTER" --mode upgrade --wasm-memory-persistence keep --upgrade-unchanged --wasm "$TASK_TMP/production.wasm" --network local --identity portfolio-test-owner
[[ "$BEFORE_POSITIONS" == "$(call portfolio-test-owner getFundLocationPortfolio '(1)')" ]] || { echo 'Located holdings lost across upgrade' >&2;exit 1; }
[[ "$LOCATION_HISTORY" == "$(call portfolio-test-owner listFundLocationHistory '(1,0,100)')" ]] || { echo 'Movement history lost across upgrade' >&2;exit 1; }
ok "$(call portfolio-test-owner writeFundLocationPortfolio "$MOVE")"
[[ "$BEFORE_POSITIONS" == "$(call portfolio-test-owner getFundLocationPortfolio '(1)')" ]] || { echo 'Movement retry duplicated after upgrade' >&2;exit 1; }
[[ "$INV_ITEMS" == "$(call portfolio-test-owner listFundInvestments '(1,0,100)')" ]] || { echo 'Investments lost across upgrade' >&2;exit 1; }
[[ "$INV_HISTORY" == "$(call portfolio-test-owner listFundInvestmentHistory '(1,1,0,100)')" ]] || { echo 'Investment history lost across upgrade' >&2;exit 1; }
[[ "$OPEN_HISTORY" == "$(call portfolio-test-owner listFundInvestmentHistory '(1,2,0,100)')" ]] || { echo 'Opening history lost across upgrade' >&2;exit 1; }
ok "$(call portfolio-test-owner writeFundInvestment "$OPEN_ENTRY")"
ok "$(call portfolio-test-owner writeFundInvestment "$INV_BUY")"
[[ "$INV_ITEMS" == "$(call portfolio-test-owner listFundInvestments '(1,0,100)')" ]] || { echo 'Investment retry duplicated after upgrade' >&2;exit 1; }
[[ "$STRATEGY_BEFORE" == "$(call portfolio-test-owner getFundInvestmentStrategy '(1)')" ]] || { echo 'Strategy history lost across upgrade' >&2;exit 1; }
ok "$(call portfolio-test-owner writeFundInvestmentStrategy "$DECISION")"
[[ "$STRATEGY_BEFORE" == "$(call portfolio-test-owner getFundInvestmentStrategy '(1)')" ]] || { echo 'Decision retry duplicated after upgrade' >&2;exit 1; }
[[ "$REVIEW_QUEUE" == "$(call portfolio-test-member getFundInvestmentReviewQueue '(1)')" ]] || { echo 'Review queue lost across upgrade' >&2;exit 1; }
[[ "$REVIEW_HISTORY" == "$(call portfolio-test-member getFundInvestmentReviewHistory '(1,1,0,50)')" ]] || { echo 'Review history lost across upgrade' >&2;exit 1; }
ok "$(call portfolio-test-owner writeFundInvestmentReview "$REVIEW")"
[[ "$REVIEW_HISTORY" == "$(call portfolio-test-member getFundInvestmentReviewHistory '(1,1,0,50)')" ]] || { echo 'Review retry duplicated after upgrade' >&2;exit 1; }
ok "$(call portfolio-test-owner writeFundInvestmentReview '(1,"review-close",record {decisionId=1;expectedRevision=1;investmentRevision=4;policyRevision=1;outcome=variant {close};conclusion="Complete";nextAction="Archive decision";nextReviewAt=null})')"
RESULT="$(call portfolio-test-member getFundInvestmentReviewQueue '(1)')";ok "$RESULT";contains "$RESULT" 'closed = true'
echo 'PASS: Portfolio, currencies, AI guard, locations, atomic movements and populated upgrades'

# Shared and Fund-scoped asset catalogs: access, immutable identity, import and upgrade.
CATALOG_NATIVE='record {assetKey="bitcoin";name="Bitcoin";symbol="BTC";network="bitcoin";standard="native";contract="";decimals=8:nat8;source="fixture";verified=false;enabled=true}'
CATALOG_CUSTOM='record {assetKey="custom:test";name="Custom token";symbol="TEST";network="ethereum";standard="erc20";contract="0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";decimals=6:nat8;source="";verified=false;enabled=true}'
err "$(call portfolio-test-member saveGlobalAsset "(null,0,$CATALOG_NATIVE)")"
ok "$(call portfolio-test-owner saveGlobalAsset "(null,0,$CATALOG_NATIVE)")"
err "$(call portfolio-test-owner saveGlobalAsset "(null,0,$CATALOG_NATIVE)")" # duplicate network identity
err "$(call portfolio-test-outsider saveFundCustomAsset "(1,null,0,$CATALOG_CUSTOM)")"
ok "$(call portfolio-test-owner saveFundCustomAsset "(1,null,0,$CATALOG_CUSTOM)")"
err "$(call portfolio-test-owner saveFundCustomAsset "(1,opt 2,0,$CATALOG_CUSTOM)")" # stale revision
err "$(call portfolio-test-outsider getFundAssetCatalog '(1)')"
err "$(call anonymous getFundAssetCatalog '(1)')"
GLOBAL_CATALOG="$(call anonymous getGlobalAssetCatalog '()')"
[[ "$GLOBAL_CATALOG" != *'Custom token'* ]] || { echo 'Private custom definition leaked' >&2; exit 1; }
err "$(call portfolio-test-outsider importGlobalAsset '(2,2)')" # private asset in another Fund
ok "$(call portfolio-test-owner importGlobalAsset '(1,2)')"
ok "$(call portfolio-test-owner importGlobalAsset '(1,2)')" # idempotent import
CATALOG_BEFORE="$(call portfolio-test-owner getFundAssetCatalog '(1)')"
dfx canister install "$FIXTURE_CANISTER" --mode upgrade --wasm-memory-persistence keep --upgrade-unchanged --wasm "$TASK_TMP/production.wasm" --network local --identity portfolio-test-owner
[[ "$CATALOG_BEFORE" == "$(call portfolio-test-owner getFundAssetCatalog '(1)')" ]] || { echo 'Catalog changed across upgrade' >&2; exit 1; }
echo 'Asset catalog production API and upgrade checks passed'
