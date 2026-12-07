import Types "types";
import CatalogTypes "./asset_catalog/types";
import Catalog "./asset_catalog/lib";
import Nat "mo:base/Nat";
import Array "mo:base/Array";
import Text "mo:base/Text";
import Iter "mo:base/Iter";
import Time "mo:base/Time";
import Buffer "mo:base/Buffer";
import Result "mo:base/Result";
import Nat64 "mo:base/Nat64";
import Nat8 "mo:base/Nat8";
import Nat32 "mo:base/Nat32";
import Int "mo:base/Int";
import Option "mo:base/Option";
import Hash "mo:base/Hash";
import Blob "mo:base/Blob";
import Char "mo:base/Char";

import Hex "./hex";

import Principal "mo:base/Principal";
import TrieMap "mo:base/TrieMap";
import Bool "mo:base/Bool";

import ICPTypes "./icptypes";
import GrantTypes "./grant/types";
import Icrc3PayoutProof "./Icrc3PayoutProof";
import Icrc3DonationProof "./Icrc3DonationProof";
import Grants "./grant";

import GroupTypes "./group/types";
import Groups "./group";
import PortfolioTypes "./portfolio/types";
import InvestmentTypes "./investment/types";
import Investments "./investment/lib";
import Strategy "./investment/strategy";
import InvestmentReviews "./investment/reviews";
import LocationTypes "./portfolio_locations/types";
import Locations "./portfolio_locations/lib";
import FundCurrencyTypes "./fund_currency/types";
import FundCurrencies "./fund_currency/lib";
import Error "mo:base/Error";
import PortfolioLedger "./portfolio/ledger";
import PortfolioPermissions "./portfolio/permissions";

persistent actor Defunds{
  var catalogNetworks : [CatalogTypes.Network] = Catalog.networks;
  var catalogTokens : [CatalogTypes.Token] = [];
  var catalogNextId : Nat = 1;
  var fundCatalogTokens : [(Nat,CatalogTypes.Token)] = [];
  public shared query ({caller}) func getGlobalAssetCatalog() : async {networks:[CatalogTypes.Network];tokens:[CatalogTypes.Token];canManage:Bool} {
    {networks=catalogNetworks;tokens=catalogTokens;canManage=not Principal.isAnonymous(caller) and Principal.isController(caller)}
  };
  public shared query ({caller}) func getFundAssetCatalog(fundId:Nat) : async Result.Result<{networks:[CatalogTypes.Network];tokens:[CatalogTypes.Token];customIds:[Nat];canManage:Bool;canPublish:Bool},Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    let custom=Array.map<(Nat,CatalogTypes.Token),CatalogTypes.Token>(Array.filter<(Nat,CatalogTypes.Token)>(fundCatalogTokens,func((f,_)){f==fundId}),func((_,t)){t});
    #ok({networks=catalogNetworks;tokens=Array.append<CatalogTypes.Token>(catalogTokens,custom);customIds=Array.map<CatalogTypes.Token,Nat>(custom,func(t){t.id});canManage=portfolioAccess(fundId,caller,true);canPublish=Principal.isController(caller)})
  };
  public shared ({caller}) func saveGlobalAsset(id:?Nat, expectedRevision:Nat, input:CatalogTypes.Input) : async Result.Result<CatalogTypes.Token,Text> {
    if(Principal.isAnonymous(caller) or not Principal.isController(caller))return #err("Only canister controllers can maintain the global catalog");
    saveCatalogAsset(null,id,expectedRevision,input)
  };
  public shared ({caller}) func saveFundCustomAsset(fundId:Nat,id:?Nat,expectedRevision:Nat,input:CatalogTypes.Input) : async Result.Result<CatalogTypes.Token,Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    if(input.verified)return #err("Custom assets remain unverified until published and reviewed globally");
    saveCatalogAsset(?fundId,id,expectedRevision,input)
  };
  private func saveCatalogAsset(scope:?Nat,id:?Nat,expectedRevision:Nat,input:CatalogTypes.Input) : Result.Result<CatalogTypes.Token,Text> {
    let entries=switch scope {case null catalogTokens;case (?fundId)Array.map<(Nat,CatalogTypes.Token),CatalogTypes.Token>(Array.filter<(Nat,CatalogTypes.Token)>(fundCatalogTokens,func((f,_)){f==fundId}),func((_,t)){t})};
    let value=switch(Catalog.validate(input,catalogNetworks)){case (#err(e))return #err(e);case (#ok(v))v};
    if(value.network=="icp" and value.standard!="native"){
      // Invalid Principal input rejects this call before any persistent mutation.
      if(Principal.toText(Principal.fromText(value.contract))!=value.contract)return #err("Use a canonical ledger Principal");
    };
    let old=switch id {case null {if(expectedRevision!=0)return #err("Invalid initial revision");null};case (?key){switch(Array.find<CatalogTypes.Token>(entries,func(t){t.id==key})){case null return #err("Asset not found");case (?t){if(t.revision!=expectedRevision)return #err("Asset changed; refresh before saving");?t}}}};
    switch old {case (?t){if(Catalog.identity(Catalog.input(t))!=Catalog.identity(value) or t.decimals!=value.decimals or t.assetKey!=value.assetKey or t.standard!=value.standard)return #err("Asset identity, grouping, standard and precision are immutable; create a separate entry")};case null {if(entries.size()>=(if(scope==null)1000 else 100))return #err("Catalog limit reached")}};
    for(t in entries.vals()){if(?t.id!=id and Catalog.identity(Catalog.input(t))==Catalog.identity(value))return #err("This network asset already exists")};
    let token : CatalogTypes.Token={id=switch id {case null catalogNextId;case (?key)key};revision=expectedRevision+1;assetKey=value.assetKey;name=value.name;symbol=value.symbol;network=value.network;standard=value.standard;contract=value.contract;decimals=value.decimals;source=value.source;verified=value.verified;enabled=value.enabled};
    let updated=Array.append<CatalogTypes.Token>(Array.filter<CatalogTypes.Token>(entries,func(t){?t.id!=id}),[token]);
    switch scope {case null {catalogTokens:=updated};case (?fundId){fundCatalogTokens:=Array.append<(Nat,CatalogTypes.Token)>(Array.filter<(Nat,CatalogTypes.Token)>(fundCatalogTokens,func((f,_)){f!=fundId}),Array.map<CatalogTypes.Token,(Nat,CatalogTypes.Token)>(updated,func(t){(fundId,t)}))}};
    if(id==null)catalogNextId+=1;
    #ok(token)
  };
  public shared ({caller}) func importGlobalAsset(fundId:Nat,tokenId:Nat) : async Result.Result<FundCurrencyTypes.Currency,Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    let available=Array.append<CatalogTypes.Token>(catalogTokens,Array.map<(Nat,CatalogTypes.Token),CatalogTypes.Token>(Array.filter<(Nat,CatalogTypes.Token)>(fundCatalogTokens,func((f,_)){f==fundId}),func((_,t)){t}));
    let token=switch(Array.find<CatalogTypes.Token>(available,func(t){t.id==tokenId and t.enabled})){case null return #err("Enabled catalog asset not found");case (?t)t};
    switch(Catalog.findImported(available,token,fundCurrencyList(fund))) {
      case (#err(e))return #err(e);
      case (#ok(?currency))return #ok(currency);
      case (#ok(null)){};
    };
    let id="catalog:" # Nat.toText(tokenId);
    switch(FundCurrencies.find(fundCurrencyEntries,fundId,fund.currency,id)){case (?c)return #ok(c);case null {}};
    if(fundCurrencyList(fund).size()>=FundCurrencies.limit)return #err("Currency limit reached");
    // Catalog imports describe manual holdings. Transfer support is configured
    // separately through validated Fund ledgers, never inferred from a contract.
    let currency : FundCurrencyTypes.Currency={id;name=Catalog.holdingName(token);symbol=token.symbol;decimals=token.decimals;ledger=null;enabled=true};
    putFundCurrency(fundId,currency);#ok(currency)
  };

  // Separate persistent fields preserve the existing GroupFund stable shape.
  var fundCurrencyEntries : [FundCurrencyTypes.Entry] = [];
  // Snapshots live outside GroupProposal to preserve old stable layouts.
  var proposalCurrencySnapshots : [(Nat, FundCurrencyTypes.Currency)] = [];

  private func fundCurrencyList(fund : GroupTypes.GroupFund) : [FundCurrencyTypes.Currency] {
    FundCurrencies.list(fundCurrencyEntries, fund.id, fund.currency)
  };
  private func proposalCurrency(proposal : GroupTypes.GroupProposal) : FundCurrencyTypes.Currency {
    switch (Array.find<(Nat, FundCurrencyTypes.Currency)>(proposalCurrencySnapshots,func((id,_)){id == proposal.id})) {
      case (?(_,currency)) currency;
      case null { switch (groups.getGroup(proposal.groupId)) { case (?fund) FundCurrencies.legacy(fund.currency); case null FundCurrencies.legacy(#ICP) } };
    }
  };
  private func putFundCurrency(fundId : Nat, currency : FundCurrencyTypes.Currency) {
    fundCurrencyEntries := Array.append<FundCurrencyTypes.Entry>(Array.filter<FundCurrencyTypes.Entry>(fundCurrencyEntries,func(e){not(e.fundId == fundId and e.currency.id == currency.id)}),[{fundId;currency}]);
  };
  public shared query ({caller}) func getFundCurrencies(fundId : Nat) : async Result.Result<[FundCurrencyTypes.Currency],Text> {
    let fund = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    if(not canReadGroup(caller,fund)) return #err("Fund access denied");
    #ok(fundCurrencyList(fund))
  };
  public shared query ({caller}) func getFundTreasuryAccount(fundId : Nat) : async Result.Result<{owner:Principal;subaccount:Blob},Text> {
    let fund = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    if(not portfolioAccess(fundId,caller,false)) return #err("Fund access denied");
    #ok({owner=Principal.fromActor(Defunds);subaccount=Blob.fromArray(fund.account)})
  };
  public shared ({caller}) func addFundManualCurrency(fundId : Nat, code : Text, name : Text, decimals : Nat8) : async Result.Result<FundCurrencyTypes.Currency,Text> {
    let fund = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    if(Principal.isAnonymous(caller) or fund.creator != caller) return #err("Only fund creator can configure currencies");
    if(not FundCurrencies.validSymbol(code) or not FundCurrencies.validName(name) or Nat8.toNat(decimals) > 18) return #err("Invalid currency code, name or precision");
    let id="manual:" # code;
    if(FundCurrencies.find(fundCurrencyEntries,fundId,fund.currency,id)!=null) return #err("Currency already configured; its precision is immutable");
    if(fundCurrencyList(fund).size() >= FundCurrencies.limit) return #err("Currency limit reached");
    let currency : FundCurrencyTypes.Currency={id;symbol=code;name;decimals;ledger=null;enabled=true};
    putFundCurrency(fundId,currency);#ok(currency)
  };
  public shared ({caller}) func addFundLedgerCurrency(fundId : Nat, ledgerId : Principal) : async Result.Result<FundCurrencyTypes.Currency,Text> {
    let fund = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    if(Principal.isAnonymous(caller) or fund.creator != caller) return #err("Only fund creator can configure currencies");
    if(Principal.isAnonymous(ledgerId) or ledgerId == Principal.fromActor(Defunds)) return #err("Invalid ledger");
    let id=FundCurrencies.ledgerId(ledgerId);
    if(Array.find<FundCurrencyTypes.Entry>(fundCurrencyEntries,func(e){e.fundId==fundId and e.currency.id==id})!=null) return #err("Ledger already configured");
    if(fundCurrencyList(fund).size() >= FundCurrencies.limit) return #err("Currency limit reached");
    let ledger : actor {icrc1_symbol:shared query ()->async Text;icrc1_name:shared query ()->async Text;icrc1_decimals:shared query ()->async Nat8}=actor(Principal.toText(ledgerId));
    let (symbol,name,decimals) = try { (await ledger.icrc1_symbol(),await ledger.icrc1_name(),await ledger.icrc1_decimals()) } catch(e){return #err("Ledger metadata unavailable: " # Error.message(e))};
    let current = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    if(current.creator != caller) return #err("Fund access changed");
    if(not FundCurrencies.validMetadata(symbol,name,decimals)) return #err("Ledger metadata exceeds supported limits");
    if(Array.find<FundCurrencyTypes.Entry>(fundCurrencyEntries,func(e){e.fundId==fundId and e.currency.id==id})!=null) return #err("Ledger already configured");
    if(fundCurrencyList(current).size() >= FundCurrencies.limit) return #err("Currency limit reached");
    let currency : FundCurrencyTypes.Currency={id;symbol;name;decimals;ledger=?ledgerId;enabled=true};
    putFundCurrency(fundId,currency);#ok(currency)
  };
  public shared ({caller}) func setFundCurrencyEnabled(fundId:Nat,id:Text,enabled:Bool) : async Result.Result<(),Text> {
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    if(Principal.isAnonymous(caller) or fund.creator != caller) return #err("Only fund creator can configure currencies");
    let currency=switch(FundCurrencies.find(fundCurrencyEntries,fundId,fund.currency,id)){case null return #err("Currency not found");case (?c)c};
    putFundCurrency(fundId,{currency with enabled});#ok(())
  };
  public shared ({caller}) func getFundTreasuryBalances(fundId:Nat) : async Result.Result<[FundCurrencyTypes.Balance],Text> {
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    if(not portfolioAccess(fundId,caller,false)) return #err("Fund access denied");
    let currencies=fundCurrencyList(fund);
    let output=Buffer.Buffer<FundCurrencyTypes.Balance>(currencies.size());
    for(currency in currencies.vals()){
      switch(currency.ledger){
        case null {};
        case (?id){
          let ledger:actor {icrc1_balance_of:shared query {owner:Principal;subaccount:?Blob}->async Nat}=actor(Principal.toText(id));
          let balance : {#ok:Nat;#err:Text}=try{#ok(await ledger.icrc1_balance_of({owner=Principal.fromActor(Defunds);subaccount=?Blob.fromArray(fund.account)}))}catch(e){#err(Error.message(e))};
          output.add({currency;balance;checkedAt=Time.now()});
        };
      }
    };
    // Recheck live membership after every external await has completed.
    if(not portfolioAccess(fundId,caller,false)) return #err("Fund access changed");
    #ok(Buffer.toArray(output))
  };
  public shared query ({caller}) func getGroupProposalsWithCurrency(fundId:Nat) : async Result.Result<[{proposal:GroupTypes.GroupProposal;currency:FundCurrencyTypes.Currency}],Text> {
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    if(not canReadGroup(caller,fund)) return #err("Fund access denied");
    #ok(Array.map<GroupTypes.GroupProposal,{proposal:GroupTypes.GroupProposal;currency:FundCurrencyTypes.Currency}>(groups.getGroupProposals(fundId),func(proposal){{proposal;currency=proposalCurrency(proposal)}}))
  };
  public shared ({caller}) func createGroupProposalWithCurrency(fundId:Nat,title:Text,description:Text,recipient:Principal,amount:Nat,currencyId:Text) : async Result.Result<GroupTypes.GroupProposal,Text> {
    if(Principal.isAnonymous(caller)) return #err("Authentication required");
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    let currency=switch(FundCurrencies.find(fundCurrencyEntries,fundId,fund.currency,currencyId)){case null return #err("Currency not configured");case (?c)c};
    if(not currency.enabled) return #err("Currency disabled for new proposals");
    if(amount > 10 ** 36 or Principal.isAnonymous(recipient)) return #err("Invalid proposal amount or recipient");
    switch(groups.createGroupProposal(caller,fundId,title,description,recipient,amount)){
      case (#err(e)) #err(e);
      case (#ok(proposal)){proposalCurrencySnapshots:=Array.append<(Nat,FundCurrencyTypes.Currency)>(proposalCurrencySnapshots,[(proposal.id,currency)]);#ok(proposal)};
    }
  };


  // Analytical journal: never sends transfers or adds duplicate Portfolio balances.
  var investmentState : InvestmentTypes.State = Investments.empty;
  var strategyState : Strategy.State = Strategy.empty;
  // Separate state preserves the previously deployed strategy record shape.
  var investmentReviewState : InvestmentReviews.State = InvestmentReviews.empty;
  public shared query ({caller}) func getFundInvestmentReviewQueue(fundId:Nat) : async Result.Result<[{decisionId:Nat;investmentId:Nat;revision:Nat;reviewAt:?Int;closed:Bool}],Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    let latestByDecision=TrieMap.TrieMap<Nat,InvestmentReviews.Review>(Nat.equal,Hash.hash);
    for(r in investmentReviewState.reviews.vals()){if(r.fundId == fundId)latestByDecision.put(r.input.decisionId,r)};
    let queue=Buffer.Buffer<{decisionId:Nat;investmentId:Nat;revision:Nat;reviewAt:?Int;closed:Bool}>(0);
    for(d in strategyState.decisions.vals()){
      if(d.fundId == fundId){
        let latest=latestByDecision.get(d.id);
        queue.add(switch latest {
          case null ({decisionId=d.id;investmentId=d.input.investmentId;revision=0;reviewAt=?d.input.reviewAt;closed=false});
          case (?r)({decisionId=d.id;investmentId=d.input.investmentId;revision=r.revision;reviewAt=r.input.nextReviewAt;closed=r.input.outcome == #close});
        });
      }
    };#ok(Buffer.toArray(queue))
  };
  public shared query ({caller}) func getFundInvestmentReviewHistory(fundId:Nat,decisionId:Nat,afterId:Nat,limit:Nat) : async Result.Result<{decision:Strategy.Decision;reviews:[InvestmentReviews.Review];latestReview:?InvestmentReviews.Review},Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 50)return #err("Limit must be 1..50");
    let decision=switch(Array.find<Strategy.Decision>(strategyState.decisions,func(d){d.id == decisionId and d.fundId == fundId})){case null return #err("Decision not found");case (?d)d};
    let reviews=Array.filter<InvestmentReviews.Review>(investmentReviewState.reviews,func(r){r.fundId == fundId and r.input.decisionId == decisionId and r.id > afterId});
    #ok({decision;latestReview=InvestmentReviews.latest(investmentReviewState,fundId,decisionId);reviews=Array.tabulate<InvestmentReviews.Review>(Nat.min(limit,reviews.size()),func(i){reviews[i]})})
  };
  public shared ({caller}) func writeFundInvestmentReview(fundId:Nat,requestId:Text,input:InvestmentReviews.Input) : async Result.Result<(),Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    switch(InvestmentReviews.replay(investmentReviewState,fundId,caller,requestId,input)){
      case (?#ok(_))return #ok(());case (?#err(e))return #err(e);case null {};
    };
    let decision=switch(Array.find<Strategy.Decision>(strategyState.decisions,func(d){d.id == input.decisionId and d.fundId == fundId})){case null return #err("Decision not found");case (?d)d};
    let item=switch(Investments.find(investmentState,fundId,decision.input.investmentId)){case null return #err("Investment not found");case (?i)i};
    let policyRevision=switch(Strategy.current(strategyState,fundId)){case null 0;case (?p)p.revision};
    switch(InvestmentReviews.apply(investmentReviewState,fundId,caller,requestId,input,item.revision,policyRevision,Time.now())){
      case (#err(e))#err(e);case (#ok(state)){investmentReviewState:=state;#ok(())};
    }
  };
  public shared query ({caller}) func getFundInvestmentStrategy(fundId:Nat) : async Result.Result<{policy:?Strategy.Policy;policies:[Strategy.Policy];decisions:[Strategy.Decision];policyCount:Nat;decisionCount:Nat},Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    let policies=Array.filter<Strategy.Policy>(strategyState.policies,func(p){p.fundId == fundId});
    let decisions=Array.filter<Strategy.Decision>(strategyState.decisions,func(d){d.fundId == fundId});
    let pc=policies.size();let dc=decisions.size();
    #ok({policy=Strategy.current(strategyState,fundId);policyCount=pc;decisionCount=dc;
      policies=Array.tabulate<Strategy.Policy>(Nat.min(pc,50),func(i){policies[(if(pc > 50)pc-50 else 0)+i]});
      decisions=Array.tabulate<Strategy.Decision>(Nat.min(dc,50),func(i){decisions[(if(dc > 50)dc-50 else 0)+i]})})
  };
  public shared ({caller}) func writeFundInvestmentStrategy(fundId:Nat,requestId:Text,operation:Strategy.Operation) : async Result.Result<(),Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    switch(Strategy.replay(strategyState,fundId,caller,requestId,operation)){
      case (?#ok(_))return #ok(());case (?#err(e))return #err(e);case null {};
    };
    switch operation {
      case (#decision(input)){
        let item=switch(Investments.find(investmentState,fundId,input.investmentId)){case null return #err("Investment not found");case (?i)i};
        if(item.revision != input.investmentRevision)return #err("Investment changed; refresh before recording a decision");
      };case _ {};
    };
    switch(Strategy.apply(strategyState,fundId,caller,requestId,operation,Time.now())){
      case (#err(e))#err(e);case (#ok(state)){strategyState:=state;#ok(())};
    }
  };

  public shared query ({caller}) func listFundInvestments(fundId:Nat,afterId:Nat,limit:Nat) : async Result.Result<[InvestmentTypes.Investment],Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 100)return #err("Limit must be 1..100");
    let items=Array.filter<InvestmentTypes.Investment>(investmentState.items,func(i){i.fundId == fundId and i.id > afterId});
    #ok(Array.tabulate<InvestmentTypes.Investment>(Nat.min(limit,items.size()),func(i){items[i]}))
  };
  public shared query ({caller}) func listFundInvestmentHistory(fundId:Nat,id:Nat,afterId:Nat,limit:Nat) : async Result.Result<[InvestmentTypes.Event],Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 100)return #err("Limit must be 1..100");
    let events=Array.filter<InvestmentTypes.Event>(investmentState.events,func(e){e.fundId == fundId and e.investmentId == id and e.id > afterId});
    #ok(Array.tabulate<InvestmentTypes.Event>(Nat.min(limit,events.size()),func(i){events[i]}))
  };
  public shared ({caller}) func writeFundInvestment(fundId:Nat,requestId:Text,operation:InvestmentTypes.Operation) : async Result.Result<InvestmentTypes.Investment,Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    for(r in investmentState.receipts.vals()){
      if(r.fundId == fundId and r.caller == caller and r.requestId == requestId){
        return if(r.operation == operation)#ok(r.result) else #err("Request ID already used with different input")
      }
    };
    // Resolve canonical metadata at creation. Existing journals retain precision
    // snapshots even after a Fund currency is changed or disabled.
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    let op=switch operation {
      case (#create(m)) {
        let currency=switch(Array.find<FundCurrencyTypes.Currency>(fundCurrencyList(fund),func(c){c.id == m.currencyId and c.enabled})){case null return #err("Choose an enabled Fund currency");case (?c)c};
        let (assetName,unit,decimals)=switch(m.definition){
          case (#currency(id)) {let c=switch(Array.find<FundCurrencyTypes.Currency>(fundCurrencyList(fund),func(c){c.id == id})){case null return #err("Asset currency not found");case (?c)c};(c.name,c.symbol,c.decimals)};
          case (#asset(id)) {let a=switch(PortfolioLedger.find(portfolioState,id)){case null return #err("Asset not found");case (?a)a};if(a.fundId != fundId or a.archived or Locations.binding(locationState,a).definition != #asset(id))return #err("Choose an active asset definition in this Fund");(a.name,a.unit,a.decimals)};
        };
        if(m.assetName != assetName or m.unit != unit or m.decimals != decimals or m.currency != currency.symbol or m.moneyDecimals != currency.decimals)return #err("Asset or currency metadata changed; refresh before saving");
        operation
      };
      case (#record(r)) {
        func validLocation(id:Nat,enabled:Bool):Bool {if(enabled){switch(Locations.bookable(locationState,fundId,id)){case (#ok(_))true;case (#err(_))false}}else{Array.find<LocationTypes.Location>(locationState.locations,func(l){l.fundId == fundId and l.id == id}) != null}};
        let valid=switch(r.action){case (#opening(t))validLocation(t.locationId,true);case (#buy(t))validLocation(t.locationId,true);case (#sell(t))validLocation(t.locationId,false);case (#transfer(t))validLocation(t.from,false) and validLocation(t.to,true);case _ true};
        if(not valid)return #err("Choose a valid Fund location; destination must be enabled");
        operation
      };
    };
    switch(Investments.apply(investmentState,fundId,caller,requestId,op,Time.now())){
      case (#err(e))#err(e);
      case (#ok((state,item))){investmentState:=state;#ok(item)};
    }
  };

  var locationState : LocationTypes.State = Locations.empty;

  public shared query ({caller}) func getFundLocationPortfolio(fundId : Nat) : async Result.Result<{
    locations : [LocationTypes.Location]; positions : [LocationTypes.Position];
    currencies : [FundCurrencyTypes.Currency]; canWrite : Bool; linkedEventIds : [Nat];
  },Text> {
    if(not portfolioAccess(fundId,caller,false)) return #err("Portfolio access denied");
    let fund = switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g) g};
    let currencies = fundCurrencyList(fund);
    #ok({locations=Array.filter<LocationTypes.Location>(locationState.locations,func(l){l.fundId == fundId});
      positions=Locations.positions(locationState,portfolioState,fundId,currencies);currencies;
      canWrite=portfolioAccess(fundId,caller,true);
      linkedEventIds=Array.flatten<Nat>(Array.map<LocationTypes.Movement,[Nat]>(Array.filter<LocationTypes.Movement>(locationState.movements,func(m){m.fundId == fundId}),func(m){[m.sourceEventId,m.targetEventId]}))})
  };
  public shared query ({caller}) func listFundLocationHistory(fundId:Nat,offset:Nat,limit:Nat) : async Result.Result<[LocationTypes.Receipt],Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 100)return #err("Limit must be 1..100");
    let history=Array.filter<LocationTypes.Receipt>(locationState.receipts,func(r){r.fundId == fundId});
    let size=if(offset >= history.size())0 else Nat.min(limit,history.size()-offset);
    #ok(Array.tabulate<LocationTypes.Receipt>(size,func(i){history[offset+i]}))
  };
  public shared query ({caller}) func listRecentFundLocationHistory(fundId:Nat,before:?Nat,limit:Nat) : async Result.Result<{entries:[LocationTypes.Receipt]; next:?Nat},Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 100)return #err("Limit must be 1..100");
    let history=Array.filter<LocationTypes.Receipt>(locationState.receipts,func(r){r.fundId == fundId});
    let end=switch(before){case null history.size();case (?cursor) Nat.min(cursor,history.size())};
    let count=Nat.min(limit,end);
    let start=end-count;
    #ok({entries=Array.tabulate<LocationTypes.Receipt>(count,func(i){history[end-1-i]});next=if(start == 0)null else ?start})
  };
  public shared ({caller}) func writeFundLocationPortfolio(fundId:Nat,requestId:Text,operation:LocationTypes.Operation) : async Result.Result<LocationTypes.Reply,Text> {
    if(not portfolioAccess(fundId,caller,true))return #err("Portfolio write access denied");
    let fund=switch(groups.getGroup(fundId)){case null return #err("Fund not found");case (?g)g};
    // Existing investment accounts also give a location financial meaning.
    // Preserve exact receipt retries before applying this current-state guard.
    if(Array.find<LocationTypes.Receipt>(locationState.receipts,func(r){r.fundId == fundId and r.caller == caller and r.requestId == requestId}) == null) {
      switch(operation) {
        case (#setLocationNetwork(input)) {
          for(item in investmentState.items.vals()) {
            if(item.fundId == fundId and Array.find<InvestmentTypes.Account>(item.accounts,func(a){a.locationId == input.id}) != null)return #err("Create a new location when this address is already referenced by an investment");
          };
        };
        case (_) {};
      };
    };
    switch(Locations.apply(locationState,portfolioState,fundId,caller,Principal.fromActor(Defunds),fundCurrencyList(fund),requestId,operation,Time.now())){
      case (#err(e)) #err(e);
      case (#ok((locations,assets,reply))) {locationState:=locations;portfolioState:=assets;#ok(reply)};
    }
  };

  var portfolioState : PortfolioTypes.State = PortfolioLedger.empty;
  var portfolioManagers : [(Nat, Principal)] = [];
  var portfolioManagerEvents : [PortfolioTypes.ManagerEvent] = [];

  private func portfolioAccess(fundId : Nat, caller : Principal, write : Bool) : Bool {
    if (Principal.isAnonymous(caller)) return false;
    switch (groups.getGroup(fundId)) {
      case null false;
      case (?fund) {
        let members = Array.map<GroupTypes.Member, Principal>(fund.members, func(m) { m.principal });
        let managers = Array.map<(Nat, Principal), Principal>(Array.filter<(Nat, Principal)>(portfolioManagers, func((id, _)) { id == fundId }), func((_, p)) { p });
        PortfolioPermissions.canAccess(caller, fund.creator, members, managers, write)
      };
    }
  };

  public shared query ({ caller }) func listFundPortfolioAssets(fundId : Nat, afterId : Nat, limit : Nat, includeArchived : Bool) : async Result.Result<[PortfolioTypes.Asset], Text> {
    if (not portfolioAccess(fundId, caller, false)) return #err("Portfolio access denied");
    if (limit == 0 or limit > 100) return #err("Limit must be 1..100");
    let found = Array.filter<PortfolioTypes.Asset>(portfolioState.assets, func(a) { a.fundId == fundId and a.id > afterId and (includeArchived or not a.archived) });
    #ok(Array.tabulate<PortfolioTypes.Asset>(Nat.min(limit, found.size()), func(i) { found[i] }))
  };

  public shared query ({ caller }) func listFundPortfolioHistory(fundId : Nat, assetId : Nat, afterId : Nat, limit : Nat) : async Result.Result<[PortfolioTypes.Event], Text> {
    if (not portfolioAccess(fundId, caller, false)) return #err("Portfolio access denied");
    if (limit == 0 or limit > 100) return #err("Limit must be 1..100");
    let found = Array.filter<PortfolioTypes.Event>(portfolioState.events, func(e) { e.fundId == fundId and e.assetId == assetId and e.id > afterId });
    #ok(Array.tabulate<PortfolioTypes.Event>(Nat.min(limit, found.size()), func(i) { found[i] }))
  };

  public shared query ({caller}) func listRecentFundPortfolioHistory(fundId:Nat,assetId:Nat,beforeId:Nat,limit:Nat) : async Result.Result<[PortfolioTypes.Event],Text> {
    if(not portfolioAccess(fundId,caller,false))return #err("Portfolio access denied");
    if(limit == 0 or limit > 100)return #err("Limit must be 1..100");
    let events=Array.filter<PortfolioTypes.Event>(portfolioState.events,func(e){e.fundId == fundId and e.assetId == assetId and (beforeId == 0 or e.id < beforeId)});
    #ok(Array.tabulate<PortfolioTypes.Event>(Nat.min(limit,events.size()),func(i){events[events.size()-1-i]}))
  };

  public shared query ({ caller }) func getFundPortfolioManagers(fundId : Nat) : async Result.Result<[Principal], Text> {
    if (not portfolioAccess(fundId, caller, false)) return #err("Portfolio access denied");
    #ok(Array.map<(Nat, Principal), Principal>(Array.filter<(Nat, Principal)>(portfolioManagers, func((id, _)) { id == fundId }), func((_, p)) { p }))
  };

  public shared query ({ caller }) func listFundPortfolioManagerHistory(fundId : Nat, offset : Nat, limit : Nat) : async Result.Result<[PortfolioTypes.ManagerEvent], Text> {
    if (not portfolioAccess(fundId, caller, false)) return #err("Portfolio access denied");
    if (limit == 0 or limit > 100) return #err("Limit must be 1..100");
    let found = Array.filter<PortfolioTypes.ManagerEvent>(portfolioManagerEvents, func(e) { e.fundId == fundId });
    let count = if (offset >= found.size()) 0 else Nat.min(limit, found.size() - offset);
    #ok(Array.tabulate<PortfolioTypes.ManagerEvent>(count, func(i) { found[offset + i] }))
  };

  public shared ({ caller }) func setFundPortfolioManager(fundId : Nat, member : Principal, enabled : Bool) : async Result.Result<(), Text> {
    let fund = switch (groups.getGroup(fundId)) { case null return #err("Portfolio access denied"); case (?g) g };
    if (Principal.isAnonymous(caller) or fund.creator != caller) return #err("Only the fund creator can manage portfolio roles");
    if (Principal.isAnonymous(member) or not groups.isMember(fund.members, member)) return #err("Manager must be a current fund member");
    let exists = Array.find<(Nat, Principal)>(portfolioManagers, func((id, p)) { id == fundId and p == member }) != null;
    if (exists == enabled) return #ok(());
    let managers = Array.filter<(Nat, Principal)>(portfolioManagers, func((id, _)) { id == fundId });
    if (enabled and managers.size() >= 50) return #err("Manager limit reached");
    let history = Array.filter<PortfolioTypes.ManagerEvent>(portfolioManagerEvents, func(e) { e.fundId == fundId });
    if (enabled and history.size() >= 5_000) return #err("Manager history limit reached; revocation remains available");
    portfolioManagers := Array.filter<(Nat, Principal)>(portfolioManagers, func((id, p)) { not (id == fundId and p == member) });
    if (enabled) portfolioManagers := Array.append<(Nat, Principal)>(portfolioManagers, [(fundId, member)]);
    portfolioManagerEvents := Array.append<PortfolioTypes.ManagerEvent>(portfolioManagerEvents, [{ fundId; principal = member; granted = enabled; performedBy = caller; at = Time.now() }]);
    #ok(())
  };

  public shared ({ caller }) func writeFundPortfolio(fundId : Nat, requestId : Text, operation : PortfolioTypes.Operation) : async Result.Result<PortfolioTypes.Asset, Text> {
    if (not portfolioAccess(fundId, caller, true)) return #err("Portfolio write access denied");
    if (Text.startsWith(requestId, #text("location:"))) return #err("Reserved request ID prefix");
    switch(operation) {
      case (#change({change=#reverse(eventId)})) {
        if(Array.find<LocationTypes.Movement>(locationState.movements,func(m){m.fundId == fundId and (m.sourceEventId == eventId or m.targetEventId == eventId)}) != null) {
          return #err("Linked movement entries cannot be reversed individually; record an opposite movement instead");
        };
      };
      case (_) {};
    };
    switch (PortfolioLedger.apply(portfolioState, fundId, caller, requestId, operation, Time.now())) {
      case (#err(e)) #err(e);
      case (#ok((next, asset))) { portfolioState := next; #ok(asset) };
    }
  };


	type Donation = Types.Donation;
	type VotingPower = Types.VotingPower;
	type PowerChange = Types.PowerChange;

	type Grant = GrantTypes.Grant;
	type NewGrant = GrantTypes.NewGrant;

	type GrantVoteSnapshot = {
		eligibleVoters : [(Principal, Nat64)];
		eligibleVoterCount : Nat;
		totalVotingPower : Nat64;
		createdAt : Int;
		minVotePercentage : Nat;
		minPowerPercentage : Nat;
		approvalPercentage : Nat;
		legacyRawWeighting : Bool;
	};

	type TreasuryCommitmentStatus = {
		#awaitingFunding;
		#committed;
		#paying : { createdAt : Nat64 };
		#reconciliationRequired : { createdAt : Nat64 };
		#paid : Nat64;
	};

	type TreasuryCommitment = {
		grantId : Nat;
		currency : Types.Currency;
		amount : Nat64;
		status : TreasuryCommitmentStatus;
		createdAt : Int;
		updatedAt : Int;
	};

	// Separate ICRC payout receipt/lock; legacy ICP commitments and Grant
	// stable records remain unchanged. Ambiguous ledger responses fail closed.
	type IcrcPayoutStatus = {
		#paying : Nat64;
		#reconciliationRequired : Nat64;
		#paid : Nat64;
	};

	transient let ICP_FEE : Nat64 = 10_000;
	transient let ICP_TX_DEDUP_WINDOW_NANOS : Nat64 = 24 * 60 * 60 * 1_000_000_000;

	var _stable_grantId = 1; // Unique ID for each grant
	var _accumulated_donations : Nat64 = 0; // Accumulated donations
	var _avaliable_funds : Nat64 = 0; // Total Available donations
	var _accumulated_voting_power : Nat64 = 0; // Accumulated voting power

	var upgradeCredits : [(Principal, Nat)] = [];
	var upgradeExchangeRates : [(Text, Nat64)] = [];
	var upgradeGrantVoteSnapshots : [(Nat, GrantVoteSnapshot)] = [];
	var upgradeTreasuryCommitments : [(Nat, TreasuryCommitment)] = [];
	var upgradeIcrcPayouts : [(Nat, IcrcPayoutStatus)] = [];
	var upgradeProcessedDonationBlocks : [Nat64] = [];
	var upgradeProcessedIcrcDonations : [Text] = [];
  type IcrcDonationReceipt = { donor : Principal; ledger : Principal; blockIndex : Nat; amount : Nat64; decimals : Nat8; rate : Nat64; score : Nat64; timestamp : Int };
  var icrcDonationReceipts : [(Text, IcrcDonationReceipt)] = [];
  public query func getRecentIcrcDonationReceipts(limit : Nat) : async [IcrcDonationReceipt] {
    let count = Nat.min(Nat.min(limit, 100), icrcDonationReceipts.size());
    Array.tabulate<IcrcDonationReceipt>(count, func(i) { icrcDonationReceipts[icrcDonationReceipts.size() - 1 - i].1 })
  };
  public query ({ caller }) func getMyIcrcDonationReceipts() : async [IcrcDonationReceipt] {
    Array.map<(Text, IcrcDonationReceipt), IcrcDonationReceipt>(Array.filter<(Text, IcrcDonationReceipt)>(icrcDonationReceipts, func(entry) { entry.1.donor == caller }), func(entry) { entry.1 })
  };
	var _stable_grants : [(Nat, Grant)] = [];
	var upgradeDonations : [(Nat64, Donation)] = [];

	var _stable_groupId = 1; // Unique ID for each grant
	var _stable_proposalId = 1; // Unique ID for each proposal
	var _stable_groups : [(Nat, GroupTypes.LegacyGroupFund)] = [];
	var _stable_groupCurrencies : [(Nat, Types.Currency)] = [];
	var _stable_proposals : [(Nat, GroupTypes.GroupProposal)] = [];
	var _stable_aiAgentFunds : [(Nat, GroupTypes.AIAgentFundRecord)] = [];

	transient let nat64Hash = func(n : Nat64) : Hash.Hash {
		Text.hash(Nat64.toText(n));
	};

	transient let natHash = func(n : Nat) : Hash.Hash {
		Text.hash(Nat.toText(n));
	};

	transient var donations = TrieMap.TrieMap<Nat64, Donation>(Nat64.equal, nat64Hash);
	transient var processedDonationBlocks = TrieMap.TrieMap<Nat64, Bool>(Nat64.equal, nat64Hash);
	transient var processedIcrcDonations = TrieMap.TrieMap<Text, Bool>(Text.equal, Text.hash);
	processedIcrcDonations := TrieMap.fromEntries<Text, Bool>(Iter.map<Text, (Text, Bool)>(Iter.fromArray(upgradeProcessedIcrcDonations), func(k) { (k, true) }), Text.equal, Text.hash);
	processedDonationBlocks := TrieMap.fromEntries<Nat64, Bool>(
		Iter.map<Nat64, (Nat64, Bool)>(
			Iter.fromArray(upgradeProcessedDonationBlocks),
			func(blockIndex) { (blockIndex, true) },
		),
		Nat64.equal,
		nat64Hash,
	);
	transient var grantVoteSnapshots = TrieMap.TrieMap<Nat, GrantVoteSnapshot>(Nat.equal, natHash);
	grantVoteSnapshots := TrieMap.fromEntries<Nat, GrantVoteSnapshot>(
		Iter.fromArray(upgradeGrantVoteSnapshots),
		Nat.equal,
		natHash,
	);

	transient var treasuryCommitments = TrieMap.TrieMap<Nat, TreasuryCommitment>(Nat.equal, natHash);
	treasuryCommitments := TrieMap.fromEntries<Nat, TreasuryCommitment>(
		Iter.fromArray(upgradeTreasuryCommitments),
		Nat.equal,
		natHash,
	);
	transient var icrcPayouts = TrieMap.TrieMap<Nat, IcrcPayoutStatus>(Nat.equal, natHash);
	icrcPayouts := TrieMap.fromEntries<Nat, IcrcPayoutStatus>(
		Iter.fromArray(upgradeIcrcPayouts),
		Nat.equal,
		natHash,
	);
	transient var treasuryMutationVersion : Nat = 0;

	private func bumpTreasuryVersion() {
		treasuryMutationVersion += 1;
	};

	var upgradeConcilMembers : [Principal] = [];
	transient var concilMembers = TrieMap.TrieMap<Principal, Bool>(Principal.equal, Principal.hash);
	concilMembers := TrieMap.fromEntries<Principal, Bool>(Iter.map<Principal, (Principal, Bool)>(Iter.fromArray(upgradeConcilMembers), func(p) { (p, true) }), Principal.equal, Principal.hash);

	var DEFAULT_PAGE_SIZE = 50;

	transient let grants = Grants.Grants(_stable_grantId, _stable_grants);
	transient let groups = Groups.Groups(_stable_groupId, _stable_groups, _stable_groupCurrencies, _stable_proposalId, _stable_proposals, Principal.fromActor(Defunds), _stable_aiAgentFunds);

	transient let ICPLedger : actor {
		query_blocks : shared query ICPTypes.GetBlocksArgs -> async ICPTypes.QueryBlocksResponse;
		transfer : shared ICPTypes.TransferArgs -> async ICPTypes.Result_6;
		account_balance : shared query ICPTypes.BinaryAccountBalanceArgs -> async ICPTypes.Tokens;
		account_identifier : shared query ICPTypes.Account -> async Blob;

	} = actor "ryjl3-tyaaa-aaaaa-aaaba-cai";

	type Icrc1Account = {
		owner : Principal;
		subaccount : ?Blob;
	};

	type Icrc1TransferArg = {
		from_subaccount : ?Blob;
		to : Icrc1Account;
		amount : Nat;
		fee : ?Nat;
		memo : ?Blob;
		created_at_time : ?Nat64;
	};

	type Icrc1TransferError = {
		#BadFee : { expected_fee : Nat };
		#BadBurn : { min_burn_amount : Nat };
		#InsufficientFunds : { balance : Nat };
		#TooOld;
		#CreatedInFuture : { ledger_time : Nat64 };
		#TemporarilyUnavailable;
		#Duplicate : { duplicate_of : Nat };
		#GenericError : { error_code : Nat; message : Text };
	};

	type Icrc1TransferResult = {
		#Ok : Nat;
		#Err : Icrc1TransferError;
	};

	private func icrc1LedgerActor(canisterId : Principal) : actor {
		icrc1_transfer : shared Icrc1TransferArg -> async Icrc1TransferResult;
	} {
		actor (Principal.toText(canisterId));
	};

	type Icrc3BlocksArg = { start : Nat; length : Nat };
	type Icrc3BlocksResult = {
		log_length : Nat;
		blocks : [{ id : Nat; block : Icrc3PayoutProof.Value }];
		archived_blocks : [{
			args : [Icrc3BlocksArg];
			callback : shared query [Icrc3BlocksArg] -> async Icrc3BlocksResult;
		}];
	};

	private func icrc3LedgerActor(canisterId : Principal) : actor {
		icrc3_get_blocks : shared query [Icrc3BlocksArg] -> async Icrc3BlocksResult;
	} {
		actor (Principal.toText(canisterId));
	};

	private func verifyIcrcPayoutBlock(
		grantId : Nat,
		grant : Grant,
		blockIndex : Nat64,
		attemptCreatedAt : Nat64,
	) : async Result.Result<(), Text> {
		let ledgerId = switch (getIcrcLedgerCanister(grant.currency)) {
			case null return #err("ICRC ledger not available");
			case (?principal) principal;
		};
		let recipient = Principal.fromText(grant.recipient);
		let ledger = icrc3LedgerActor(ledgerId);
		let args : [Icrc3BlocksArg] = [{
			start = Nat64.toNat(blockIndex);
			length = 1;
		}];
		let response = await ledger.icrc3_get_blocks(args);
		let desired : Nat = Nat64.toNat(blockIndex);

		func matchingBlock(result : Icrc3BlocksResult) : ?Icrc3PayoutProof.Value {
			for (entry in result.blocks.vals()) {
				if (entry.id == desired) return ?entry.block;
			};
			null
		};

		let proof = switch (matchingBlock(response)) {
			case (?value) ?value;
			case null {
				var archived : ?Icrc3PayoutProof.Value = null;
				for (range in response.archived_blocks.vals()) {
					for (section in range.args.vals()) {
						if (desired >= section.start and desired - section.start < section.length) {
							let page = await range.callback(args);
							archived := matchingBlock(page);
						};
					};
				};
				archived
			};
		};
		switch (proof) {
			case null #err("ICRC-3 ledger block not found; keep payout locked");
			case (?block) {
				if (Icrc3PayoutProof.isGrantTransfer(
					block,
					Principal.toBlob(Principal.fromActor(Defunds)),
					Principal.toBlob(recipient),
					Nat64.toNat(grant.amount),
					Text.encodeUtf8("grant:" # Nat.toText(grantId)),
					Nat64.toNat(attemptCreatedAt),
				)) {
					#ok(())
				} else {
					#err("ICRC-3 block does not match treasury, grant, memo, timestamp, or amount")
				}
			};
		}
	};

	private func getIcrcLedgerCanister(currency : Types.Currency) : ?Principal {
		switch (currency) {
			case (#ICP) { null };
			case (#ckBTC) { ?Principal.fromText("mxzaz-hqaaa-aaaar-qaada-cai") };
			case (#ckETH) { ?Principal.fromText("ss2fx-dyaaa-aaaar-qacoq-cai") };
			case (#ckUSDC) { ?Principal.fromText("xevnm-gaaaa-aaaar-qafnq-cai") };
			case (#ICRC(canisterText)) {
				let ledgerPrincipal = Principal.fromText(canisterText);
				if (ledgerPrincipal == Principal.fromText("ryjl3-tyaaa-aaaaa-aaaba-cai")) {
					null
				} else {
					?ledgerPrincipal
				};
			};
		};
	};

	transient var donorCredits = TrieMap.TrieMap<Principal, Nat>(Principal.equal, Principal.hash);
	donorCredits := TrieMap.fromEntries<Principal, Nat>(Iter.fromArray(upgradeCredits), Principal.equal, Principal.hash);
	transient var donorExchangeRates = TrieMap.TrieMap<Text, Nat64>(Text.equal, Text.hash);
	donorExchangeRates := TrieMap.fromEntries<Text, Nat64>(Iter.fromArray(upgradeExchangeRates), Text.equal, Text.hash);

	// Add these state variables
	var upgradeVotingPowers : [(Principal, VotingPower)] = [];
	transient var votingPowers = TrieMap.TrieMap<Principal, VotingPower>(Principal.equal, Principal.hash);
	votingPowers := TrieMap.fromEntries<Principal, VotingPower>(Iter.fromArray(upgradeVotingPowers), Principal.equal, Principal.hash);

	private func currencyToText(currency : Types.Currency) : Text {
		switch (currency) {
			case (#ICP) { "ICP" };
			case (#ckBTC) { "ckBTC" };
			case (#ckETH) { "ckETH" };
			case (#ckUSDC) { "ckUSDC" };
			case (#ICRC(token)) { token };
		};
	};
	var minVotePercentage : Nat = 50; // minimum share of snapshotted contributors who must vote
	var minPowerPercentage : Nat = 50; // minimum share of snapshotted governance power that must participate
	var approvalPercentage : Nat = 50; // approval power must be strictly greater than this percentage of participating power
	var maxAmountPercentage : Nat = 5; // Advisory application risk threshold (percent)

	private func integerSqrt(value : Nat64) : Nat64 {
		if (value < 2) {
			return value;
		};
		var x0 = value / 2;
		var x1 = (x0 + value / x0) / 2;
		while (x1 < x0) {
			x0 := x1;
			x1 := (x0 + value / x0) / 2;
		};
		x0;
	};

	private func currentGovernancePower() : Nat64 {
		var total : Nat64 = 0;
		for ((_, power) in votingPowers.entries()) {
			if (power.totalPower > 0) {
				total += integerSqrt(power.totalPower);
			};
		};
		total;
	};

	private func contributionScoreAt(power : VotingPower, snapshotAt : Int) : Nat64 {
		var score : Nat64 = 0;
		for (change in power.powerHistory.vals()) {
			if (change.timestamp <= snapshotAt) {
				score += change.amount;
			};
		};
		score;
	};

	private func buildGrantVoteSnapshotAt(snapshotAt : Int) : GrantVoteSnapshot {
		let voters = Buffer.Buffer<(Principal, Nat64)>(0);
		var eligibleVoterCount : Nat = 0;
		var total : Nat64 = 0;
		for ((principal, power) in votingPowers.entries()) {
			let historicalScore = contributionScoreAt(power, snapshotAt);
			if (historicalScore > 0) {
				let governancePower = integerSqrt(historicalScore);
				if (governancePower > 0) {
					voters.add((principal, governancePower));
					eligibleVoterCount += 1;
					total += governancePower;
				};
			};
		};
		{
			eligibleVoters = Buffer.toArray(voters);
			eligibleVoterCount = eligibleVoterCount;
			totalVotingPower = total;
			createdAt = snapshotAt;
			minVotePercentage = minVotePercentage;
			minPowerPercentage = minPowerPercentage;
			approvalPercentage = approvalPercentage;
			legacyRawWeighting = false;
		};
	};

	private func buildGrantVoteSnapshot() : GrantVoteSnapshot {
		buildGrantVoteSnapshotAt(Time.now());
	};

	private func snapshotVotingPower(snapshot : GrantVoteSnapshot, voter : Principal) : ?Nat64 {
		if (snapshot.legacyRawWeighting) {
			switch (votingPowers.get(voter)) {
				case null { null };
				case (?power) {
					if (power.totalPower == 0) { null } else { ?power.totalPower };
				};
			};
		} else {
			for ((principal, power) in snapshot.eligibleVoters.vals()) {
				if (principal == voter) {
					return ?power;
				};
			};
			null;
		};
	};

	private func getIcpBlock(blockIndex : Nat64) : async ?ICPTypes.CandidBlock {
		let response = await ICPLedger.query_blocks({
			start = blockIndex;
			length = 1;
		});

		if (
			response.blocks.size() > 0 and
			response.first_block_index == blockIndex
		) {
			return ?response.blocks[0];
		};

		for (range in response.archived_blocks.vals()) {
			if (
				blockIndex >= range.start and
				blockIndex < range.start + range.length
			) {
				switch (await range.callback({ start = blockIndex; length = 1 })) {
					case (#Ok(blockRange)) {
						if (blockRange.blocks.size() > 0) {
							return ?blockRange.blocks[0];
						};
					};
					case (#Err(_)) {};
				};
			};
		};
		null;
	};

	private func verifyIcpPayoutBlock(
		grantId : Nat,
		grant : Grant,
		commitment : TreasuryCommitment,
		blockIndex : Nat64,
		attemptCreatedAt : Nat64,
	) : async Result.Result<(), Text> {
		if (not isValidIcpAccountIdentifier(grant.recipient)) {
			return #err("Invalid ICP recipient account identifier");
		};

		let expectedTreasury = await ICPLedger.account_identifier({
			owner = Principal.fromActor(Defunds);
			subaccount = null;
		});
		let expectedRecipient = Blob.fromArray(Hex.decode(grant.recipient));

		switch (await getIcpBlock(blockIndex)) {
			case null { #err("ICP payout block was not found") };
			case (?block) {
				let tx = block.transaction;
				if (tx.memo != Nat64.fromNat(grantId)) {
					return #err("ICP payout block memo does not match grant");
				};
				if (tx.created_at_time.timestamp_nanos != attemptCreatedAt) {
					return #err("ICP payout block timestamp does not match payout attempt");
				};
				switch (tx.operation) {
					case (?#Transfer(transfer)) {
						if (transfer.from != expectedTreasury) {
							return #err("ICP payout block sender does not match treasury");
						};
						if (transfer.to != expectedRecipient) {
							return #err("ICP payout block recipient does not match grant");
						};
						if (transfer.amount.e8s != commitment.amount) {
							return #err("ICP payout block amount does not match commitment");
						};
						if (transfer.fee.e8s != ICP_FEE) {
							return #err("ICP payout block fee does not match expected fee");
						};
						#ok(());
					};
					case (_) { #err("ICP payout block is not a transfer") };
				};
			};
		};
	};

	private func crc32(bytes : [Nat8]) : Nat32 {
		var crc : Nat32 = 0xFFFFFFFF;
		let polynomial : Nat32 = 0xEDB88320;
		for (byte in bytes.vals()) {
			crc := crc ^ Nat32.fromNat(Nat8.toNat(byte));
			var bit : Nat = 0;
			while (bit < 8) {
				if ((crc & 1) == 1) {
					crc := (crc >> 1) ^ polynomial;
				} else {
					crc := crc >> 1;
				};
				bit += 1;
			};
		};
		crc ^ 0xFFFFFFFF;
	};

	private func isValidIcpAccountIdentifier(value : Text) : Bool {
		if (Text.size(value) != 64) {
			return false;
		};
		for (char in Text.toIter(value)) {
			let n = Char.toNat32(char);
			let isDigit = n >= 48 and n <= 57;
			let isLowerHex = n >= 97 and n <= 102;
			let isUpperHex = n >= 65 and n <= 70;
			if (not (isDigit or isLowerHex or isUpperHex)) {
				return false;
			};
		};

		let decoded = Hex.decode(value);
		if (decoded.size() != 32) {
			return false;
		};

		let checksum : Nat32 =
			Nat32.fromNat(Nat8.toNat(decoded[0])) * 16_777_216 +
			Nat32.fromNat(Nat8.toNat(decoded[1])) * 65_536 +
			Nat32.fromNat(Nat8.toNat(decoded[2])) * 256 +
			Nat32.fromNat(Nat8.toNat(decoded[3]));

		let hash = Array.tabulate<Nat8>(
			28,
			func(index : Nat) : Nat8 {
				decoded[index + 4];
			},
		);

		checksum == crc32(hash);
	};

	private func releaseVotingReservation(grantId : Nat) {
		switch (treasuryCommitments.get(grantId)) {
			case (?entry) {
				switch (entry.status) {
					case (#committed) {
						treasuryCommitments.delete(grantId);
						bumpTreasuryVersion();
					};
					case (_) {};
				};
			};
			case null {};
		};
	};

	// Resolve ended reserved ballots locally before allocating new ICP.
	// Never release a successful ballot's reservation.
	private func settleGrantVotingLocal(id : Nat) : Result.Result<Nat, Text> {
		switch (grants.getGrant(id), grantVoteSnapshots.get(id)) {
			case (?grant, ?snapshot) {
				if (grant.grantStatus != #voting) return #err("Grant is not voting");
				switch (grant.votingStatus) {
					case null { #err("No voting status found") };
					case (?status) {
						if (Time.now() <= status.endTime) return #err("Voting has not ended");
						let count = if (snapshot.legacyRawWeighting) votingPowers.size() else snapshot.eligibleVoterCount;
						let power = if (snapshot.legacyRawWeighting) _accumulated_voting_power else snapshot.totalVotingPower;
						if (status.votes.size() * 100 < count * snapshot.minVotePercentage or
							Nat64.toNat(status.totalVotePower) * 100 < Nat64.toNat(power) * snapshot.minPowerPercentage) {
							if (grants.changeGrantStatus(id, #expired)) { releaseVotingReservation(id) };
							return #err("Insufficient voting participation");
						};
						if (not grants.finalizeVoting(id, snapshot.approvalPercentage)) return #err("Failed to finalize voting");
						switch (grants.getGrant(id)) {
							case (?finalGrant) { if (finalGrant.grantStatus == #rejected) { releaseVotingReservation(id) } };
							case null {};
						};
						#ok(1)
					};
				}
			};
			case (_) { #err("Grant or voting snapshot not found") };
		}
	};

	private func settleEndedReservedVoting() {
		let entries = Iter.toArray(treasuryCommitments.entries());
		var processed : Nat = 0;
		for ((id, entry) in entries.vals()) {
			if (processed < 50 and entry.status == #committed ) {
				switch (grants.getGrant(id)) {
					case (?grant) {
						if (grant.grantStatus == #voting) {
							switch (grant.votingStatus) {
								case (?status) {
									if (Time.now() > status.endTime) {
										ignore settleGrantVotingLocal(id);
										processed += 1;
									};
								};
								case null {};
							};
						};
					};
					case null {};
				};
			};
		};
	};

	private func readIcrcTreasury(ledgerId : Principal) : async { balance : Nat; fee : Nat } {
		let ledger : actor { icrc1_balance_of : shared query Icrc1Account -> async Nat; icrc1_fee : shared query () -> async Nat } = actor (Principal.toText(ledgerId));
		let fee = await ledger.icrc1_fee();
		let balance = await ledger.icrc1_balance_of({owner = Principal.fromActor(Defunds); subaccount = null});
		{balance; fee}
	};
	private func currencyMatchesIcrcLedger(currency : Types.Currency, ledgerId : Principal) : Bool {
		switch (currency) {
			case (#ICRC(value)) { value == Principal.toText(ledgerId) };
			case (_) { getIcrcLedgerCanister(currency) == ?ledgerId };
		}
	};
	private func icrcLiability(ledgerId : Principal, fee : Nat, exclude : ?Nat) : Nat {
		var total : Nat = 0;
		for ((id, entry) in treasuryCommitments.entries()) {
			if (?id != exclude and currencyMatchesIcrcLedger(entry.currency, ledgerId)) {
				switch (entry.status) {
					case (#committed or #paying(_) or #reconciliationRequired(_)) { total += Nat64.toNat(entry.amount) + fee };
					case (_) {};
				};
			};
		};
		// Legacy in-flight payments without a commitment remain liabilities.
		for ((id, state) in icrcPayouts.entries()) {
			if (?id != exclude and (switch (treasuryCommitments.get(id)) { case null true; case (?c) c.status == #awaitingFunding })) {
				switch (state, grants.getGrant(id)) {
					case ((#paying(_) or #reconciliationRequired(_)), ?g) {
						if (currencyMatchesIcrcLedger(g.currency, ledgerId)) total += Nat64.toNat(g.amount) + fee;
					};
					case (_) {};
				};
			};
		};
		total
	};
	public shared func getMainFundIcrcTreasuryState(currency : Types.Currency) : async Result.Result<{balance:Nat;reserved:Nat;available:Nat;fee:Nat},Text> {
		let id = switch (getIcrcLedgerCanister(currency)) { case null return #err("Invalid ICRC ledger"); case (?v) v };
		let version = treasuryMutationVersion;
		try {
			let live = await readIcrcTreasury(id);
			if (version != treasuryMutationVersion) return #err("Treasury changed; retry");
			let reserved = icrcLiability(id, live.fee, null);
			#ok({balance=live.balance;reserved;available=if(live.balance > reserved) live.balance - reserved else 0;fee=live.fee})
		} catch (_) { #err("Ledger unavailable") }
	};
	private func committedIcpLiability() : Nat {
		var total : Nat = 0;
		for ((_, commitment) in treasuryCommitments.entries()) {
			switch (commitment.status) {
				case (#committed) {
					switch (commitment.currency) {
						case (#ICP) {
							total += Nat64.toNat(commitment.amount) + Nat64.toNat(ICP_FEE);
						};
						case (_) {};
					};
				};
				case (#paying(_)) {
					switch (commitment.currency) {
						case (#ICP) {
							total += Nat64.toNat(commitment.amount) + Nat64.toNat(ICP_FEE);
						};
						case (_) {};
					};
				};
				case (#reconciliationRequired(_)) {
					switch (commitment.currency) {
						case (#ICP) {
							total += Nat64.toNat(commitment.amount) + Nat64.toNat(ICP_FEE);
						};
						case (_) {};
					};
				};
				case (_) {};
			};
		};
		total;
	};

	private func upsertAwaitingFunding(grant : Grant) {
		let now = Time.now();
		switch (treasuryCommitments.get(Int.abs(grant.grantId))) {
			case null {
				treasuryCommitments.put(
					Int.abs(grant.grantId),
					{
						grantId = Int.abs(grant.grantId);
						currency = grant.currency;
						amount = grant.amount;
						status = #awaitingFunding;
						createdAt = now;
						updatedAt = now;
					},
				);
				bumpTreasuryVersion();
			};
			case (?existing) {
				switch (existing.status) {
					case (#paid(_)) {};
					case (#paying(_)) {};
					case (#reconciliationRequired(_)) {};
					case (_) {
						treasuryCommitments.put(
							existing.grantId,
							{
								existing with
								currency = grant.currency;
								amount = grant.amount;
								status = #awaitingFunding;
								updatedAt = now;
							},
						);
				bumpTreasuryVersion();
					};
				};
			};
		};
	};

	private func markCommitted(grant : Grant) {
		let grantId = Int.abs(grant.grantId);
		let now = Time.now();
		switch (treasuryCommitments.get(grantId)) {
			case null {
				treasuryCommitments.put(
					grantId,
					{
						grantId = grantId;
						currency = grant.currency;
						amount = grant.amount;
						status = #committed;
						createdAt = now;
						updatedAt = now;
					},
				);
				bumpTreasuryVersion();
			};
			case (?existing) {
				treasuryCommitments.put(
					grantId,
					{
						existing with
						currency = grant.currency;
						amount = grant.amount;
						status = #committed;
						updatedAt = now;
					},
				);
				bumpTreasuryVersion();
			};
		};
	};

	private func markIcrcPaying(grantId : Nat, createdAt : Nat64) {
		switch (treasuryCommitments.get(grantId)) {
			case null {};
			case (?existing) {
				treasuryCommitments.put(grantId, { existing with status = #paying({createdAt}); updatedAt = Time.now() });
				bumpTreasuryVersion();
			};
		};
	};

	private func resetPayoutToCommitted(grantId : Nat, createdAt : Nat64) {
		switch (treasuryCommitments.get(grantId)) {
			case null {};
			case (?existing) {
				switch (existing.status) {
					case (#paying({ createdAt = currentCreatedAt })) {
						if (currentCreatedAt == createdAt) {
							treasuryCommitments.put(
								grantId,
								{
									existing with
									status = #committed;
									updatedAt = Time.now();
								},
							);
							bumpTreasuryVersion();
						};
					};
					case (_) {};
				};
			};
		};
	};

	private func requirePayoutReconciliation(grantId : Nat, createdAt : Nat64) {
		switch (treasuryCommitments.get(grantId)) {
			case null {};
			case (?existing) {
				switch (existing.status) {
					case (#paying({ createdAt = currentCreatedAt })) {
						if (currentCreatedAt == createdAt) {
							treasuryCommitments.put(
								grantId,
								{
									existing with
									status = #reconciliationRequired({ createdAt = createdAt });
									updatedAt = Time.now();
								},
							);
							bumpTreasuryVersion();
						};
					};
					case (_) {};
				};
			};
		};
	};

	private func beginOrResumeIcpPayout(grantId : Nat) : Result.Result<Nat64, Text> {
		switch (treasuryCommitments.get(grantId)) {
			case null { #err("Treasury commitment not found") };
			case (?existing) {
				switch (existing.status) {
					case (#awaitingFunding) {
						#err("Grant is approved but awaiting treasury funding")
					};
					case (#paid(blockIndex)) {
						#err("PAID:" # Nat64.toText(blockIndex))
					};
					case (#paying({ createdAt })) {
						let nowInt = Time.now();
						if (nowInt < 0) {
							return #err("Invalid system time");
						};
						let nowNat = Int.abs(nowInt);
						if (nowNat > 18_446_744_073_709_551_615) {
							return #err("System time exceeds Nat64 range");
						};
						let now = Nat64.fromNat(nowNat);

						// An old ambiguous attempt must never be silently resent with a
						// fresh timestamp: the first transfer may have succeeded even if
						// this canister never received the response.
						if (
							now > createdAt and
							now - createdAt > ICP_TX_DEDUP_WINDOW_NANOS
						) {
							treasuryCommitments.put(
								grantId,
								{
									existing with
									status = #reconciliationRequired({ createdAt = createdAt });
									updatedAt = nowInt;
								},
							);
							bumpTreasuryVersion();
							#err("Payout requires ledger reconciliation before retry")
						} else {
							#ok(createdAt)
						};
					};
					case (#reconciliationRequired(_)) {
						#err("Payout requires ledger reconciliation before retry")
					};
					case (#committed) {
						let nowInt = Time.now();
						if (nowInt < 0) {
							return #err("Invalid system time");
						};
						let nowNat = Int.abs(nowInt);
						if (nowNat > 18_446_744_073_709_551_615) {
							return #err("System time exceeds Nat64 range");
						};
						let createdAt = Nat64.fromNat(nowNat);
						treasuryCommitments.put(
							grantId,
							{
								existing with
								status = #paying({ createdAt = createdAt });
								updatedAt = nowInt;
							},
						);
						bumpTreasuryVersion();
						#ok(createdAt);
					};
				};
			};
		};
	};

	private func ensureGrantReleased(grantId : Nat) : Bool {
		switch (grants.getGrant(grantId)) {
			case null { false };
			case (?grant) {
				switch (grant.grantStatus) {
					case (#released) { true };
					case (#approved) { grants.changeGrantStatus(grantId, #released) };
					case (_) { false };
				};
			};
		};
	};

	private func markPaid(grantId : Nat, blockIndex : Nat64) {
		switch (treasuryCommitments.get(grantId)) {
			case null {};
			case (?existing) {
				 switch (existing.status) { case (#paid(_)) { return }; case (_) {} };
				 if (existing.currency == #ICP and _avaliable_funds >= existing.amount) { _avaliable_funds -= existing.amount };
				treasuryCommitments.put(
					grantId,
					{
						existing with
						status = #paid(blockIndex);
						updatedAt = Time.now();
					},
				);
				bumpTreasuryVersion();
			};
		};
	};

	private func tryCommitApprovedGrant(grant : Grant) : async Result.Result<TreasuryCommitment, Text> {
		let grantId = Int.abs(grant.grantId);
		if (grant.grantStatus != #approved) {
			return #err("Grant must be approved before funds can be committed");
		};

		switch (treasuryCommitments.get(grantId)) {
			case (?existing) {
				switch (existing.status) {
					case (#committed) { return #ok(existing) };
					case (#paying(_)) { return #ok(existing) };
					case (#reconciliationRequired(_)) { return #ok(existing) };
					case (#paid(_)) { return #ok(existing) };
					case (#awaitingFunding) {};
				};
			};
			case null {};
		};

		switch (grant.currency) {
			case (#ICP) {
				if (not isValidIcpAccountIdentifier(grant.recipient)) {
					return #err("Invalid ICP recipient account identifier");
				};
				let treasuryAccount = await ICPLedger.account_identifier({
					owner = Principal.fromActor(Defunds);
					subaccount = null;
				});

				// Snapshot the local treasury version before querying the ledger. If a
				// payout or reservation mutates treasury state while this query is in
				// flight, discard the returned balance and retry from the top.
				let versionBeforeBalance = treasuryMutationVersion;
				let freshBalance = await ICPLedger.account_balance({ account = treasuryAccount });
				if (treasuryMutationVersion != versionBeforeBalance) {
					return await tryCommitApprovedGrant(grant);
				};

				switch (treasuryCommitments.get(grantId)) {
					case (?current) {
						switch (current.status) {
							case (#committed) { return #ok(current) };
							case (#paying(_)) { return #ok(current) };
							case (#reconciliationRequired(_)) { return #ok(current) };
							case (#paid(_)) { return #ok(current) };
							case (#awaitingFunding) {};
						};
					};
					case null {};
				};

				let requiredNat = Nat64.toNat(grant.amount) + Nat64.toNat(ICP_FEE);
				let liveNat = Nat64.toNat(freshBalance.e8s);
				let refreshedReservedNat = committedIcpLiability();

				if (refreshedReservedNat + requiredNat > liveNat) {
					upsertAwaitingFunding(grant);
					switch (treasuryCommitments.get(grantId)) {
						case (?commitment) { #ok(commitment) };
						case null { #err("Failed to record awaiting-funding commitment") };
					};
				} else {
					markCommitted(grant);
					switch (treasuryCommitments.get(grantId)) {
						case (?commitment) { #ok(commitment) };
						case null { #err("Failed to record treasury commitment") };
					};
				};
			};
			case (_) {
				let id = switch (getIcrcLedgerCanister(grant.currency)) { case null return #err("Invalid ICRC ledger"); case (?v) v };
				let version = treasuryMutationVersion;
				let live = try { await readIcrcTreasury(id) } catch (_) { return #err("Ledger unavailable") };
				if (version != treasuryMutationVersion) return #err("Treasury changed; retry");
				let current = switch (grants.getGrant(grantId)) { case null return #err("Grant missing"); case (?v) v };
				if (Option.isSome(icrcPayouts.get(grantId))) return #err("Existing payout requires reconciliation");
				if (current.grantStatus != #approved or current.currency != grant.currency or current.amount != grant.amount) return #err("Grant changed");
				if (icrcLiability(id, live.fee, ?grantId) + Nat64.toNat(grant.amount) + live.fee > live.balance) upsertAwaitingFunding(grant) else markCommitted(grant);
				switch (treasuryCommitments.get(grantId)) { case (?v) #ok(v); case null #err("Commitment missing") }
			};
		};
	};

	private func isConcilMemberInternal(member : Principal) : Bool {
		Option.isSome(concilMembers.get(member));
	};

	private func canManageConcilMembers(caller : Principal) : Bool {
		Principal.isController(caller) or isConcilMemberInternal(caller);
	};

	public shared ({ caller }) func updateVotingPolicy(
		newMinVote : Nat,
		newMinPower : Nat,
		newMaxAmount : Nat,
	) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot update policy");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controllers or council members can update policy");
		} else if (newMinVote > 100 or newMinPower > 100 or newMaxAmount > 100) {
			#err("Policy percentages must be between 0 and 100");
		} else {
			minVotePercentage := newMinVote;
			minPowerPercentage := newMinPower;
			maxAmountPercentage := newMaxAmount;
			#ok(1);
		};
	};

	public shared ({ caller }) func updateMainFundGovernancePolicy(
		newMinVote : Nat,
		newMinPower : Nat,
		newApproval : Nat,
		newMaxAmount : Nat,
	) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot update policy");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controllers or council members can update policy");
		} else if (
			newMinVote > 100 or
			newMinPower > 100 or
			newApproval >= 100 or
			newMaxAmount > 100
		) {
			#err("Policy percentages are out of range");
		} else {
			minVotePercentage := newMinVote;
			minPowerPercentage := newMinPower;
			approvalPercentage := newApproval;
			maxAmountPercentage := newMaxAmount;
			#ok(1);
		};
	};

	public query func getVotingPolicy() : async (Nat, Nat, Nat) {
		(minVotePercentage, minPowerPercentage, maxAmountPercentage);
	};

	public query func getMainFundGovernancePolicy() : async (Nat, Nat, Nat, Nat) {
		(minVotePercentage, minPowerPercentage, approvalPercentage, maxAmountPercentage);
	};

	system func preupgrade() {
		upgradeCredits := Iter.toArray(donorCredits.entries());
		upgradeExchangeRates := Iter.toArray(donorExchangeRates.entries());
		upgradeGrantVoteSnapshots := Iter.toArray(grantVoteSnapshots.entries());
		upgradeTreasuryCommitments := Iter.toArray(treasuryCommitments.entries());
		upgradeIcrcPayouts := Iter.toArray(icrcPayouts.entries());
		upgradeProcessedDonationBlocks := Iter.toArray(processedDonationBlocks.keys());
		upgradeProcessedIcrcDonations := Iter.toArray(processedIcrcDonations.keys());
		upgradeDonations := Iter.toArray(donations.entries());

		_stable_grants := grants.toStable();
		_stable_grantId := grants.getNextGrantId();
		_stable_groups := groups.toStable();
		_stable_groupCurrencies := groups.toStableCurrencies();
		_stable_groupId := groups.getNextGroupId();
		_stable_proposals := groups.toStableProposals();
		_stable_proposalId := groups.getNextProposalId();
		_stable_aiAgentFunds := groups.toStableAIAgentFunds();

		upgradeVotingPowers := Iter.toArray(votingPowers.entries());
		upgradeConcilMembers := Iter.toArray(Iter.map<(Principal, Bool), Principal>(concilMembers.entries(), func((p, _)) { p }));
	};

	system func postupgrade() {
		upgradeCredits := [];
		upgradeExchangeRates := [];
		upgradeVotingPowers := [];
		upgradeConcilMembers := [];
		grantVoteSnapshots := TrieMap.fromEntries<Nat, GrantVoteSnapshot>(
			Iter.fromArray(upgradeGrantVoteSnapshots),
			Nat.equal,
			natHash,
		);
		upgradeGrantVoteSnapshots := [];
		treasuryCommitments := TrieMap.fromEntries<Nat, TreasuryCommitment>(
			Iter.fromArray(upgradeTreasuryCommitments),
			Nat.equal,
			natHash,
		);
		upgradeTreasuryCommitments := [];
		icrcPayouts := TrieMap.fromEntries<Nat, IcrcPayoutStatus>(
			Iter.fromArray(upgradeIcrcPayouts),
			Nat.equal,
			natHash,
		);
		upgradeIcrcPayouts := [];
		// Restore legacy ICRC locks into the common treasury view. Never
		// unlock an ambiguous transfer during an upgrade.
		for ((id, payout) in icrcPayouts.entries()) {
			switch (grants.getGrant(id)) {
				case null {};
				case (?grant) {
					if (grant.currency != #ICP) {
						let status : TreasuryCommitmentStatus = switch (payout) {
							case (#paying(at)) #reconciliationRequired({createdAt = at});
							case (#reconciliationRequired(at)) #reconciliationRequired({createdAt = at});
							case (#paid(block)) #paid(block);
						};
						let now = Time.now();
						let createdAt = switch (treasuryCommitments.get(id)) { case null now; case (?old) old.createdAt };
						treasuryCommitments.put(id, {grantId = id; currency = grant.currency; amount = grant.amount; status; createdAt; updatedAt = now});
					};
				};
			};
		};
		// Convert interrupted calls to reconciliation locks without issuing a transfer.
		for ((id, payout) in Iter.toArray(icrcPayouts.entries()).vals()) {
			switch (payout) {
				case (#paying(at)) { icrcPayouts.put(id, #reconciliationRequired(at)) };
				case (_) {};
			};
		};
		processedDonationBlocks := TrieMap.fromEntries<Nat64, Bool>(
			Iter.map<Nat64, (Nat64, Bool)>(
				Iter.fromArray(upgradeProcessedDonationBlocks),
				func(blockIndex) { (blockIndex, true) },
			),
			Nat64.equal,
			nat64Hash,
		);
		// Backfill immutable vote snapshots for grants that were already in
		// #voting before Governance V2 was introduced. Their original voting
		// startTime is used so donations made later do not enter the electorate.
		for (grant in grants.getGrants().vals()) {
			if (grant.grantStatus == #voting) {
				let grantId = Int.abs(grant.grantId);
				if (grantVoteSnapshots.get(grantId) == null) {
					switch (grant.votingStatus) {
						case (?status) {
							let baseSnapshot = buildGrantVoteSnapshotAt(status.startTime);
							grantVoteSnapshots.put(
								grantId,
								{
									baseSnapshot with
									eligibleVoters = [];
									eligibleVoterCount = votingPowers.size();
									totalVotingPower = _accumulated_voting_power;
									legacyRawWeighting = true;
								},
							);
						};
						case null {};
					};
				};
			};
		};

		// On the first upgrade that introduces the replay index, seed it from
		// historical confirmed donations already retained in voting power history.
		for ((_, power) in votingPowers.entries()) {
			for (change in power.powerHistory.vals()) {
				if (change.source.isConfirmed and change.source.currency == #ICP) {
					processedDonationBlocks.put(change.source.blockIndex, true);
				};
			};
		};
		upgradeProcessedDonationBlocks := [];
		processedIcrcDonations := TrieMap.fromEntries<Text, Bool>(Iter.map<Text, (Text, Bool)>(Iter.fromArray(upgradeProcessedIcrcDonations), func(k) { (k, true) }), Text.equal, Text.hash);
		upgradeProcessedIcrcDonations := [];
		donations := TrieMap.fromEntries<Nat64, Donation>(
			Iter.fromArray(upgradeDonations),
			Nat64.equal,
			nat64Hash,
		);
		upgradeDonations := [];
	};

	public shared ({ caller }) func updateExchangeRates(currency : Types.Currency, rate : Nat64) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("no permission for anonymous caller to set exchange rate");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controllers or council members can set exchange rates");
		} else if (rate == 0) {
			#err("Exchange rate must be greater than zero");
		} else {
			let currencyText = currencyToText(currency);
			donorExchangeRates.put(currencyText, rate);
			#ok(1);
		};
	};

	// Explicit ledger-specific rate prevents a user-supplied currency label from
	// changing the valuation of an otherwise valid ledger transaction.
	public shared ({ caller }) func setIcrcLedgerGovernanceRate(ledgerId : Principal, rate : Nat64) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller) or not canManageConcilMembers(caller)) return #err("Only controller/council may configure rates");
		if (rate == 0) return #err("Rate must be positive");
		if (ledgerId == Principal.fromText("ryjl3-tyaaa-aaaaa-aaaba-cai")) return #err("ICP ledger is not ICRC donation ledger");
		donorExchangeRates.put(Principal.toText(ledgerId), rate);
		#ok(())
	};

	public query func getExchangeRates() : async [(Text, Nat64)] {
		Iter.toArray(donorExchangeRates.entries());
	};

	// Currency-specific totals are derived from confirmed contribution history.
	// Legacy getTotalDonations() and _avaliable_funds remain ICP-only.
	public query func getMainFundDonationTotalsByCurrency() : async [(Text, Nat)] {
		let totals = TrieMap.TrieMap<Text, Nat>(Text.equal, Text.hash);
		for ((_, power) in votingPowers.entries()) {
			for (change in power.powerHistory.vals()) {
				if (change.source.isConfirmed) {
					let currencyLabel = currencyToText(change.source.currency);
					let previous = switch (totals.get(currencyLabel)) {
						case null 0;
						case (?n) n;
					};
					totals.put(currencyLabel, previous + Nat64.toNat(change.source.amount));
				};
			};
		};
		Iter.toArray(totals.entries())
	};

	public query func getTotalDonations() : async Nat64 {
		return _accumulated_donations;
	};

	public query func getTotalVotingPower() : async Nat64 {
		return currentGovernancePower();
	};

	public shared ({ caller }) func addConcilMember(member : Principal) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot add council members");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controller or council members can add new members");
		} else if (Principal.isAnonymous(member)) {
			#err("Cannot add anonymous principal as council member");
		} else if (isConcilMemberInternal(member)) {
			#err("Principal is already a council member");
		} else {
			concilMembers.put(member, true);
			#ok(1);
		};
	};

	public shared ({ caller }) func removeConcilMember(member : Principal) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot remove council members");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controller or council members can remove members");
		} else if (not isConcilMemberInternal(member)) {
			#err("Principal is not a council member");
		} else {
			ignore concilMembers.remove(member);
			#ok(1);
		};
	};

	public query func getConcilMembers() : async [Principal] {
		Iter.toArray(concilMembers.keys());
	};

	public query func isConcilMember(member : Principal) : async Bool {
		isConcilMemberInternal(member);
	};

	//---------------------------------------
	// Donations
	//---------------------------------------
	// Native ICRC-3 donation ingestion. Only authenticated direct transfers to
	// the default treasury account qualify; unknown metadata/rates fail closed.
	public shared ({ caller }) func donateIcrc(currency : Types.Currency, blockIndex : Nat, amount : Nat64) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) return #err("Authentication required");
		if (currency == #ICP or amount == 0) return #err("Invalid ICRC donation");
		if (blockIndex > 18_446_744_073_709_551_615) return #err("Block index exceeds supported history range");
		// Canonicalize known ledgers: a generic ICRC alias cannot create a
		// second currency identity for the same underlying transaction.
		switch (currency) {
			case (#ICRC(id)) {
				if (id == "mxzaz-hqaaa-aaaar-qaada-cai" or id == "ss2fx-dyaaa-aaaar-qacoq-cai" or id == "xevnm-gaaaa-aaaar-qafnq-cai") {
					return #err("Use the canonical ckBTC, ckETH or ckUSDC currency");
				};
			};
			case (_) {};
		};
		let ledgerId = switch (getIcrcLedgerCanister(currency)) {
			case null return #err("Invalid ICRC ledger");
			case (?id) id;
		};
		let key = Principal.toText(ledgerId) # ":" # Nat.toText(blockIndex);
		if (Option.isSome(processedIcrcDonations.get(key))) {
			for ((receiptKey, receipt) in icrcDonationReceipts.vals()) {
				if (receiptKey == key and receipt.donor == caller and receipt.amount == amount and receipt.ledger == ledgerId) return #ok(1);
			};
			return #err("Transaction already credited");
		};
		// Reject unapproved ledgers before making any external calls.
    if (Option.isNull(donorExchangeRates.get(Principal.toText(ledgerId)))) return #err("Ledger-specific governance exchange rate not configured");
    try {
    let ledger = icrc3LedgerActor(ledgerId);
		let args : [Icrc3BlocksArg] = [{ start = blockIndex; length = 1 }];
		let response = await ledger.icrc3_get_blocks(args);
		var proof : ?Icrc3PayoutProof.Value = null;
		for (entry in response.blocks.vals()) {
			if (entry.id == blockIndex) proof := ?entry.block;
		};
		if (Option.isNull(proof)) {
			for (range in response.archived_blocks.vals()) {
				for (section in range.args.vals()) {
					if (blockIndex >= section.start and blockIndex - section.start < section.length) {
						let page = await range.callback(args);
						for (entry in page.blocks.vals()) {
							if (entry.id == blockIndex) proof := ?entry.block;
						};
					};
				};
			};
		};
		switch (proof) {
			case null return #err("ICRC-3 transaction not found");
			case (?block) {
				if (not Icrc3DonationProof.isDonationTransfer(block, caller, Principal.fromActor(Defunds), Nat64.toNat(amount))) {
					return #err("ICRC-3 transfer sender, recipient or amount mismatch");
				};
			};
		};
		// Score units: 10^8 reference units. Rates are explicit reference
		// units per whole token; never assume all ICRC tokens have 8 decimals.
		let metadataLedger : actor { icrc1_decimals : shared query () -> async Nat8 } = actor (Principal.toText(ledgerId));
		let decimals = await metadataLedger.icrc1_decimals();
		if (decimals > 30) return #err("Unsupported token precision");
		// Reject a currency/ledger mismatch even when a valid transfer exists.
		// Only the canonical ledger is accepted for built-in ck-token variants.
		switch (currency) {
			case (#ckBTC) { if (ledgerId != Principal.fromText("mxzaz-hqaaa-aaaar-qaada-cai")) return #err("ckBTC ledger mismatch") };
			case (#ckETH) { if (ledgerId != Principal.fromText("ss2fx-dyaaa-aaaar-qacoq-cai")) return #err("ckETH ledger mismatch") };
			case (#ckUSDC) { if (ledgerId != Principal.fromText("xevnm-gaaaa-aaaar-qafnq-cai")) return #err("ckUSDC ledger mismatch") };
			case (_) {};
		};
		let rate = switch (donorExchangeRates.get(Principal.toText(ledgerId))) {
			case null return #err("Ledger-specific governance exchange rate not configured");
			case (?value) value;
		};
		if (rate == 0) return #err("Invalid exchange rate");
		var scale : Nat = 1;
		var digit : Nat = 0;
		while (digit < Nat8.toNat(decimals)) {
			scale *= 10;
			digit += 1;
		};
		let score = Nat64.toNat(amount) * Nat64.toNat(rate) / scale;
		let max : Nat = 18_446_744_073_709_551_615;
		if (score == 0 or score > max or Nat64.toNat(_accumulated_voting_power) + score > max) return #err("Contribution score out of range");
		let existing = votingPowers.get(caller);
		switch (existing) {
			case (?power) { if (Nat64.toNat(power.totalPower) + score > max) return #err("Donor score overflow") };
			case null {};
		};
		// No await beyond this point: replay protection and credit are atomic.
		if (Option.isSome(processedIcrcDonations.get(key))) {
			for ((receiptKey, receipt) in icrcDonationReceipts.vals()) {
				if (receiptKey == key and receipt.donor == caller and receipt.amount == amount and receipt.ledger == ledgerId) return #ok(1);
			};
			return #err("Transaction already credited");
		};
		processedIcrcDonations.put(key, true);
    icrcDonationReceipts := Array.append(icrcDonationReceipts, [(key, { donor = caller; ledger = ledgerId; blockIndex; amount; decimals; rate; score = Nat64.fromNat(score); timestamp = Time.now() })]);
		let donation : Donation = { donorId = caller; amount = amount; currency = currency; timestamp = Time.now(); blockIndex = Nat64.fromNat(blockIndex); isConfirmed = true };
		let change : PowerChange = { amount = Nat64.fromNat(score); timestamp = Time.now(); source = donation };
		switch (existing) {
			case null { votingPowers.put(caller, { userId = caller; totalPower = change.amount; powerHistory = [change] }); };
			case (?power) { votingPowers.put(caller, { userId = caller; totalPower = power.totalPower + change.amount; powerHistory = Array.append(power.powerHistory, [change]) }); };
		};
		_accumulated_voting_power := Nat64.fromNat(Nat64.toNat(_accumulated_voting_power) + score);
		#ok(1)
    } catch (_) { #err("ICRC ledger proof or metadata unavailable; no donation credited") }
	};

	public shared ({ caller }) func donate(amount : Nat64, currency : Types.Currency, blockIndex : Nat64) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("no permission for anonymous caller to donate");
		} else if (currency != #ICP) {
			#err("This donation verification path currently supports ICP only");
		} else if (amount == 0) {
			#err("Donation amount must be greater than zero");
		} else if (Option.isSome(processedDonationBlocks.get(blockIndex))) {
			switch (donations.get(blockIndex)) {
				case (?d) { if (d.isConfirmed and d.donorId == caller and d.amount == amount and d.currency == currency) #ok(1) else #err("This block index has already been processed") };
				case null #err("This block index has already been processed");
			};
		} else {
			let tempDonation : Donation = {
				donorId = caller;
				amount = amount;
				currency = currency;
				timestamp = Time.now();
				blockIndex = blockIndex;
				isConfirmed = false;
			};

			switch (donations.get(blockIndex)) {
				case null {
					donations.put(blockIndex, tempDonation);
					#ok(1);
				};
				case (?pending) {
					if (pending.donorId == caller) {
						donations.put(blockIndex, tempDonation);
						#ok(1);
					} else {
						// Do not let an unverified pending record permanently squat
						// a ledger index. The authenticated caller may replace it,
						// but confirmation still succeeds only if the ledger sender
						// matches this caller and destination/amount checks pass.
						donations.put(blockIndex, tempDonation);
						#ok(1);
					};
				};
			};
		};
	};

	public shared ({ caller }) func confirmDonation(blockIndex : Nat64) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot confirm donations");
		};
		switch (donations.get(blockIndex)) {
			case null { return #err("Donation not found") };
			case (?tempDonation) {
				if (tempDonation.donorId != caller) {
					return #err("Only the recorded donor can confirm this donation");
				};
				if (tempDonation.isConfirmed) {
					return #ok(1);
				};
				if (tempDonation.currency != #ICP) {
					return #err("This donation verification path currently supports ICP only");
				};

				let block = switch (await getIcpBlock(blockIndex)) {
					case (?found) found;
					case null { return #err("Ledger block not found") };
				};

				switch (block.transaction.operation) {
					case (?#Transfer(transfer)) {
						if (transfer.amount.e8s != tempDonation.amount) {
							return #err("Amount mismatch");
						};

						let expectedFrom = await ICPLedger.account_identifier({
							owner = caller;
							subaccount = null;
						});
						if (not Blob.equal(transfer.from, expectedFrom)) {
							return #err("Donation sender does not match caller");
						};

						let expectedTo = await ICPLedger.account_identifier({
							owner = Principal.fromActor(Defunds);
							subaccount = null;
						});
						if (not Blob.equal(transfer.to, expectedTo)) {
							return #err("Donation was not sent to the Defunds treasury");
						};

						let currencyText = currencyToText(tempDonation.currency);
						let rate : Nat64 = switch (donorExchangeRates.get(currencyText)) {
							case (null) 1;
							case (?configuredRate) configuredRate;
						};

						// Validate all Nat64 arithmetic before marking the ledger block as
						// processed. A rejected overflow must remain retryable after policy
						// or accounting remediation.
						let maxNat64 : Nat = 18_446_744_073_709_551_615;
						let contributionScoreNat =
							Nat64.toNat(tempDonation.amount) * Nat64.toNat(rate);
						let newAccumulatedDonationsNat =
							Nat64.toNat(_accumulated_donations) + Nat64.toNat(tempDonation.amount);
						let newAvailableFundsNat =
							Nat64.toNat(_avaliable_funds) + Nat64.toNat(tempDonation.amount);
						let newAccumulatedScoreNat =
							Nat64.toNat(_accumulated_voting_power) + contributionScoreNat;
						if (
							contributionScoreNat > maxNat64 or
							newAccumulatedDonationsNat > maxNat64 or
							newAvailableFundsNat > maxNat64 or
							newAccumulatedScoreNat > maxNat64
						) {
							return #err("Donation would overflow Main Fund accounting");
						};

						switch (votingPowers.get(tempDonation.donorId)) {
							case null {};
							case (?existingPower) {
								if (
									Nat64.toNat(existingPower.totalPower) + contributionScoreNat >
									maxNat64
								) {
									return #err("Donation would overflow contributor score");
								};
							};
						};

						// All external awaits and arithmetic validation are complete. Re-check
						// and atomically mark the ledger block before mutating contribution
						// state so concurrent confirmations cannot credit it twice.
						if (Option.isSome(processedDonationBlocks.get(blockIndex))) {
							donations.delete(blockIndex);
							return #err("This block index has already been processed");
						};
						processedDonationBlocks.put(blockIndex, true);

						// totalPower remains a normalized cumulative contribution score.
						// Actual governance power is sqrt(totalPower), snapshotted per grant.
						let contributionScore = Nat64.fromNat(contributionScoreNat);
						_accumulated_donations := Nat64.fromNat(newAccumulatedDonationsNat);
						_avaliable_funds := Nat64.fromNat(newAvailableFundsNat);
						_accumulated_voting_power := Nat64.fromNat(newAccumulatedScoreNat);

						let donation : Donation = {
							donorId = tempDonation.donorId;
							amount = tempDonation.amount;
							currency = tempDonation.currency;
							timestamp = tempDonation.timestamp;
							blockIndex = blockIndex;
							isConfirmed = true;
						};

						let powerChange : PowerChange = {
							amount = contributionScore;
							timestamp = Time.now();
							source = donation;
						};

						switch (votingPowers.get(tempDonation.donorId)) {
							case null {
								votingPowers.put(
									tempDonation.donorId,
									{
										userId = tempDonation.donorId;
										totalPower = contributionScore;
										powerHistory = [powerChange];
									},
								);
							};
							case (?existingPower) {
								let updatedHistory = Buffer.fromArray<PowerChange>(existingPower.powerHistory);
								updatedHistory.add(powerChange);
								votingPowers.put(
									tempDonation.donorId,
									{
										userId = tempDonation.donorId;
										totalPower = existingPower.totalPower + contributionScore;
										powerHistory = Buffer.toArray(updatedHistory);
									},
								);
							};
						};
						donations.delete(blockIndex);
						#ok(1);
					};
					case (_) { #err("Ledger block is not an ICP transfer") };
				};
			};
		};
	};

	public query ({ caller }) func getMyDonations() : async [Donation] {
		let allDonations = Buffer.Buffer<Donation>(0);

		// Get confirmed donations from voting power history
		switch (votingPowers.get(caller)) {
			case (null) {};
			case (?power) {
				for (powerChange in power.powerHistory.vals()) {
					allDonations.add(powerChange.source);
				};
			};
		};

		// Get pending donations
		for ((_, donation) in donations.entries()) {
			if (donation.donorId == caller) {
				allDonations.add({
					donorId = donation.donorId;
					amount = donation.amount;
					currency = donation.currency;
					timestamp = donation.timestamp;
					blockIndex = donation.blockIndex;
					isConfirmed = donation.isConfirmed;
				});
			};
		};

		return Buffer.toArray(allDonations);
	};
	//---------------------------------------
	// Grant
	//---------------------------------------

	public shared ({ caller }) func applyGrant(application : NewGrant) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("no permission for anonymous caller to apply grant");
		} else {
			switch (application.currency) {
				case (#ICP) {
					if (not isValidIcpAccountIdentifier(application.recipient)) return #err("Invalid ICP account identifier");
				};
				case (#ICRC(_)) {
					return #err("Custom ICRC grants are not enabled for the public treasury; use a supported canonical currency");
				};
				case (_) {
					let recipient = Principal.fromText(application.recipient);
					if (Principal.isAnonymous(recipient) or recipient == Principal.fromActor(Defunds)) return #err("Invalid ICRC recipient");
				};
			};
			if (application.amount == 0) {
				return #err("Requested amount must be greater than zero");
			};
			// Applications express demand; funding is checked at commitment/payment.
			grants.apply(caller, application);
			#ok(1);
		};
	};

	public query func getGrants(status : [GrantTypes.Status], page : Nat) : async [Grant] {
		let pageSize = DEFAULT_PAGE_SIZE;

		var filteredGrants : [Grant] = [];
		// Filter grants by status
		if (status.size() == 0) {
			filteredGrants := grants.getGrants();
		} else {
			let bufferGrants = Buffer.Buffer<Grant>(0);
			for (s in status.vals()) {
				let statusGrants = grants.getGrantsByStatus(s);
				bufferGrants.append(Buffer.fromArray(statusGrants));
				filteredGrants := Buffer.toArray(bufferGrants);
			};
		};

		// let filteredGrants = Array.sort<Grant>(
		//     Buffer.toArray(bufferGrants),
		//     func(a : Grant, b : Grant) : Order.Order {
		//         Int.compare(b.submitime, a.submitime);
		//     },
		// );

		// Calculate pagination
		let startIndex = page * pageSize;
		let endIndex = Nat.min(startIndex + pageSize, filteredGrants.size());

		if (startIndex >= filteredGrants.size()) {
			return [];
		};

		Iter.toArray(Array.slice<Grant>(filteredGrants, startIndex, endIndex - startIndex));
	};

	public query func getGrant(grantId : Nat) : async ?Grant {
		grants.getGrant(grantId);
	};

	public query ({ caller }) func getMyGrants() : async [Grant] {
		let allGrants = grants.getGrants();

		// Filter grants where recipient matches caller
		Array.filter<Grant>(
			allGrants,
			func(grant : Grant) : Bool {
				grant.applicant == caller;
			},
		);
	};

	public query func getAllGrants() : async [Grant] {
		let allGrants = grants.getGrants();
		allGrants;
	};

	public shared ({ caller }) func cancelGrant(grantId : Nat) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot cancel grants");
		} else {
			switch (grants.getGrant(grantId)) {
				case null { #err("Grant not found") };
				case (?grant) {
					if (grant.applicant != caller) {
						#err("Only grant owner can cancel");
					} else {
						if (grants.changeGrantStatus(grantId, #cancelled)) {
					releaseVotingReservation(grantId);
							#ok(1);
						} else {
							#err("Failed to cancel grant");
						};
					};
				};
			};
		};
	};

	// Query available voting power
	public query func getVotingPower(userId : Principal) : async ?VotingPower {
		votingPowers.get(userId);
	};

	public query func getGovernancePower(userId : Principal) : async ?Nat64 {
		switch (votingPowers.get(userId)) {
			case null { null };
			case (?power) {
				if (power.totalPower == 0) {
					null
				} else {
					?integerSqrt(power.totalPower)
				};
			};
		};
	};

	public query func getDonorCredit(donor : Text) : async ?Nat {
		return donorCredits.get(Principal.fromText(donor));
	};

	public query func getGrantVotingSnapshot(grantId : Nat) : async ?{
		eligibleVoterCount : Nat;
		totalVotingPower : Nat64;
		createdAt : Int;
		minVotePercentage : Nat;
		minPowerPercentage : Nat;
		approvalPercentage : Nat;
		legacyRawWeighting : Bool;
	} {
		switch (grantVoteSnapshots.get(grantId)) {
			case null { null };
			case (?snapshot) {
				?{
					eligibleVoterCount = snapshot.eligibleVoterCount;
					totalVotingPower = snapshot.totalVotingPower;
					createdAt = snapshot.createdAt;
					minVotePercentage = snapshot.minVotePercentage;
					minPowerPercentage = snapshot.minPowerPercentage;
					approvalPercentage = snapshot.approvalPercentage;
					legacyRawWeighting = snapshot.legacyRawWeighting;
				};
			};
		};
	};

	private func readMainFundIcpTreasuryState() : async {
		balance : Nat64;
		reserved : Nat64;
		available : Nat64;
	} {
		let treasuryAccount = await ICPLedger.account_identifier({
			owner = Principal.fromActor(Defunds);
			subaccount = null;
		});
		let versionBeforeBalance = treasuryMutationVersion;
		let liveBalance = await ICPLedger.account_balance({ account = treasuryAccount });
		if (treasuryMutationVersion != versionBeforeBalance) {
			return await readMainFundIcpTreasuryState();
		};
		let reservedNat = committedIcpLiability();
		let maxNat64 : Nat = 18_446_744_073_709_551_615;
		let cappedReservedNat = Nat.min(reservedNat, maxNat64);
		let reserved = Nat64.fromNat(cappedReservedNat);
		let available : Nat64 = if (reserved >= liveBalance.e8s) {
			0
		} else {
			liveBalance.e8s - reserved
		};
		{
			balance = liveBalance.e8s;
			reserved = reserved;
			available = available;
		};
	};

	public shared func getMainFundIcpTreasuryState() : async {
		balance : Nat64;
		reserved : Nat64;
		available : Nat64;
	} {
		await readMainFundIcpTreasuryState();
	};

	public query func getGrantTreasuryCommitment(grantId : Nat) : async ?TreasuryCommitment {
		treasuryCommitments.get(grantId);
	};

	public query func getTreasuryCommitments() : async [TreasuryCommitment] {
		Iter.toArray(treasuryCommitments.vals());
	};

	public shared ({ caller }) func commitApprovedGrant(grantId : Nat) : async Result.Result<TreasuryCommitment, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot commit grant funds");
		};
		switch (grants.getGrant(grantId)) {
			case null { #err("Grant not found") };
			case (?grant) {
				await tryCommitApprovedGrant(grant);
			};
		};
	};

	public shared ({ caller }) func startReview(grantId : Nat) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot start review");
		} else if (Option.isNull(concilMembers.get(caller))) {
			#err("Only council members can start review");
		} else {
			if (grants.startReview(grantId)) {
				#ok(1);
			} else {
				#err("Failed to start review for grant");
			};
		};
	};

	// Update startGrantVoting with concilMember check
	public shared ({ caller }) func startGrantVoting(grantId : Nat) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot start voting");
		} else if (not canManageConcilMembers(caller)) {
			#err("Only controllers or council members can start voting");
		} else {
			let snapshot = buildGrantVoteSnapshot();
			if (snapshot.eligibleVoterCount == 0 or snapshot.totalVotingPower == 0) {
				return #err("No eligible contributors are available for voting");
			};
			let initial = switch (grants.getGrant(grantId)) {
				case null { return #err("Grant not found") };
				case (?value) value;
			};
			switch (initial.currency) {
				case (#ICP) {
					let account = await ICPLedger.account_identifier({
						owner = Principal.fromActor(Defunds);
						subaccount = null;
					});
					let version = treasuryMutationVersion;
					let balance = await ICPLedger.account_balance({ account = account });
					if (version != treasuryMutationVersion) return #err("Treasury changed; retry starting voting");
					if (not canManageConcilMembers(caller)) return #err("Voting permission changed");
					let current = switch (grants.getGrant(grantId)) {
						case null { return #err("Grant not found") };
						case (?value) value;
					};
					if (current.amount != initial.amount or current.currency != initial.currency) return #err("Grant changed; retry");
					if (not isValidIcpAccountIdentifier(current.recipient)) return #err("Invalid ICP recipient");
					switch (treasuryCommitments.get(grantId)) {
						case (?_) { return #err("Existing treasury commitment; reconcile before starting voting") };
						case null {};
					};
					settleEndedReservedVoting();
					let required = Nat64.toNat(current.amount) + Nat64.toNat(ICP_FEE);
					if (committedIcpLiability() + required > Nat64.toNat(balance.e8s)) {
						return #err("Insufficient available ICP including transfer fee");
					};
					let freshSnapshot = buildGrantVoteSnapshot();
					if (freshSnapshot.eligibleVoterCount == 0 or freshSnapshot.totalVotingPower == 0) return #err("No eligible contributors are available for voting");
					if (not grants.startVoting(grantId)) return #err("Failed to start voting for grant");
					markCommitted(current);
					grantVoteSnapshots.put(grantId, freshSnapshot);
					return #ok(1);
				};
				case (_) {
					let recipient = Principal.fromText(initial.recipient);
					if (Principal.isAnonymous(recipient) or recipient == Principal.fromActor(Defunds)) return #err("Invalid ICRC recipient");
					let id = switch (getIcrcLedgerCanister(initial.currency)) { case null return #err("Invalid ICRC ledger"); case (?v) v };
					let version = treasuryMutationVersion;
					let live = try { await readIcrcTreasury(id) } catch (_) { return #err("Ledger unavailable") };
					if (version != treasuryMutationVersion or not canManageConcilMembers(caller)) return #err("Treasury or permission changed; retry");
					let current = switch (grants.getGrant(grantId)) { case null return #err("Grant missing"); case (?v) v };
					if (current.amount != initial.amount or current.currency != initial.currency or Option.isSome(treasuryCommitments.get(grantId))) return #err("Grant changed or already reserved");
					settleEndedReservedVoting();
					if (icrcLiability(id, live.fee, null) + Nat64.toNat(current.amount) + live.fee > live.balance) return #err("Insufficient available token balance including fee");
					let fresh = buildGrantVoteSnapshot();
					if (fresh.eligibleVoterCount == 0 or fresh.totalVotingPower == 0) return #err("No eligible contributors");
					if (not grants.startVoting(grantId)) return #err("Failed to start voting");
					markCommitted(current);
					grantVoteSnapshots.put(grantId, fresh);
					return #ok(1);
				};
			};
		};
	};

	public shared ({ caller }) func rejectGrant(grantId : Nat) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot reject grants");
		} else if (Option.isNull(concilMembers.get(caller))) {
			#err("Only council members can reject grants");
		} else {
			if (grants.changeGrantStatus(grantId, #rejected)) {
					releaseVotingReservation(grantId);
				#ok(1);
			} else {
				#err("Failed to reject grant");
			};
		};
	};

	// Cast vote on a grant
	public shared ({ caller }) func voteOnGrant(grantId : Nat, voteType : GrantTypes.VoteType) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot vote");
		};

		switch (grantVoteSnapshots.get(grantId)) {
			case null {
				#err("Voting snapshot not found; restart voting for this grant");
			};
			case (?snapshot) {
				switch (snapshotVotingPower(snapshot, caller)) {
					case null {
						#err("Only contributors eligible when voting started may vote");
					};
					case (?votePowerAmount) {
						if (votePowerAmount == 0) {
							#err("Insufficient voting power");
						} else {
							let voteResult = grants.vote(grantId, caller, votePowerAmount, voteType);
							if (voteResult) {
								#ok(1);
							} else {
								#err("Vote could not be recorded");
							};
						};
					};
				};
			};
		};
	};
	// Finalize voting for a grant
	public shared ({ caller }) func finalizeGrantVoting(grantId : Nat) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) return #err("Anonymous users cannot finalize voting");
		let result = settleGrantVotingLocal(grantId);
		switch (result) {
			case (#ok(_)) {
				switch (grants.getGrant(grantId)) {
					case (?grant) {
						if (grant.grantStatus == #approved) {
							ignore await tryCommitApprovedGrant(grant);
						};
					};
					case null {};
				};
			};
			case (#err(_)) {};
		};
		result
	};

	// Operator-only read access to the durable payout ledger sidecar.
	// Unknown outcomes stay locked until canonical ledger proof is checked.
	public query ({ caller }) func getIcrcGrantPayoutState(grantId : Nat) : async Result.Result<?IcrcPayoutStatus, Text> {
		if (Principal.isAnonymous(caller) or not canManageConcilMembers(caller)) {
			return #err("Only controllers or council members can inspect ICRC payouts");
		};
		#ok(icrcPayouts.get(grantId))
	};

	// Finish local Grant bookkeeping after a durable ICRC receipt. The receipt
	// is never cleared; the Grant transition and accounting have no awaits.
	private func settleIcrcPayout(grantId : Nat, amount : Nat64, blockIndex : Nat64) : Result.Result<Nat64, Text> {
		switch (grants.getGrant(grantId)) {
			case null { #err("ICRC payment recorded but Grant missing; reconcile locally") };
			case (?current) {
				switch (current.grantStatus) {
					case (#approved) {
						if (not ensureGrantReleased(grantId)) {
							return #err("ICRC payment recorded but Grant release failed");
						};
						
					};
					case (#released) {};
					case (_) { return #err("ICRC payment recorded but Grant status incompatible") };
				};
				markPaid(grantId, blockIndex);
				bumpTreasuryVersion();
				#ok(blockIndex)
			};
		};
	};

	// Operators can confirm an ambiguous payment only with an actual ledger
	// block that matches this canister's unique ICRC-1 transfer arguments.
	// Unknown/absent blocks do not prove non-payment and never unlock a retry.
	public shared ({ caller }) func reconcileIcrcGrantPayout(
		grantId : Nat,
		paidBlockIndex : Nat64,
	) : async Result.Result<Nat64, Text> {
		if (Principal.isAnonymous(caller) or not canManageConcilMembers(caller)) {
			return #err("Only controllers or council members can reconcile ICRC payouts");
		};
		let original = switch (grants.getGrant(grantId)) {
			case null return #err("Grant not found");
			case (?value) value;
		};
		if (original.currency == #ICP) return #err("Use ICP payout reconciliation for ICP");
		let expectedCreatedAt = switch (icrcPayouts.get(grantId)) {
			case null return #err("No ICRC payout attempt found");
			case (?status) {
				switch (status) {
					case (#paying(createdAt)) createdAt;
					case (#reconciliationRequired(createdAt)) createdAt;
					case (#paid(recordedBlock)) {
						return settleIcrcPayout(grantId, original.amount, recordedBlock);
					};
				};
			};
		};
		// A concurrent ICRC transfer reply must not remove this payout lock
		// while the operator awaits proof from the ledger and its archives.
		switch (icrcPayouts.get(grantId)) {
			case (?(#paying(currentAt))) {
				if (currentAt != expectedCreatedAt) return #err("ICRC payout attempt changed");
				icrcPayouts.put(grantId, #reconciliationRequired(currentAt));
				requirePayoutReconciliation(grantId, currentAt);
			};
			case (_) {};
		};
		switch (try {
			await verifyIcrcPayoutBlock(grantId, original, paidBlockIndex, expectedCreatedAt)
		} catch (_) {
			#err("ICRC-3 ledger lookup failed; payout remains locked")
		}) {
			case (#err(message)) return #err(message);
			case (#ok(())) {};
		};
		// Ledger reads are awaits; another payout/reconciliation may have
		// advanced the state. Never overwrite or rebind that newer outcome.
		switch (icrcPayouts.get(grantId)) {
			case null return #err("Payout attempt disappeared during reconciliation");
			case (?status) {
				switch (status) {
					case (#paid(existingBlock)) {
						if (existingBlock != paidBlockIndex) return #err("A different ICRC receipt is already recorded");
						return settleIcrcPayout(grantId, original.amount, existingBlock);
					};
					case (#paying(createdAt)) {
						if (createdAt != expectedCreatedAt) return #err("ICRC payout attempt changed");
					};
					case (#reconciliationRequired(createdAt)) {
						if (createdAt != expectedCreatedAt) return #err("ICRC payout attempt changed");
					};
				};
			};
		};
		let currentGrant = switch (grants.getGrant(grantId)) {
			case null return #err("Grant disappeared during reconciliation");
			case (?value) value;
		};
		if (
			currentGrant.currency != original.currency or
			currentGrant.amount != original.amount or
			currentGrant.recipient != original.recipient
		) return #err("Grant payment details changed during reconciliation");
		icrcPayouts.put(grantId, #paid(paidBlockIndex));
		settleIcrcPayout(grantId, original.amount, paidBlockIndex)
	};

	public shared ({ caller }) func claimGrant(grantId : Nat) : async Result.Result<Nat64, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot claim grants");
		};

		switch (grants.getGrant(grantId)) {
			case null { #err("Grant not found") };
			case (?grant) {
				if (grant.applicant != caller) {
					return #err("Only grant applicant can claim");
				};

				// Keep the existing ICP commitment mechanism. All ICRC grants
				// now acquire a durable per-grant lock before the ledger await.
				switch (grant.currency) {
					case (#ICP) {};
					case (_) {
						// Check before grant status: a successful retry after a
						// lost response must return the original ledger receipt.
						switch (icrcPayouts.get(grantId)) {
							case (?status) {
								switch (status) {
									case (#paid(blockIndex)) { return settleIcrcPayout(grantId, grant.amount, blockIndex) };
									case (#paying(_)) { return #err("ICRC payout is in flight; do not retry") };
									case (#reconciliationRequired(_)) {
										return #err("ICRC payout requires ledger reconciliation before retry");
									};
								};
							};
							case null {};
						};
						if (grant.grantStatus != #approved) {
							return #err("Grant must be approved to claim");
						};
						switch (getIcrcLedgerCanister(grant.currency)) {
							case null { return #err("Unsupported token ledger for grant currency") };
							case (?ledgerCanister) {
								let version = treasuryMutationVersion;
								let live = try { await readIcrcTreasury(ledgerCanister) } catch (_) { return #err("Ledger unavailable") };
								if (version != treasuryMutationVersion or Option.isSome(icrcPayouts.get(grantId))) return #err("Treasury changed; retry");
								let current = switch (grants.getGrant(grantId)) { case null return #err("Grant missing"); case (?v) v };
								if (current.grantStatus != #approved or current.amount != grant.amount or current.currency != grant.currency) return #err("Grant changed");
								if (icrcLiability(ledgerCanister, live.fee, ?grantId) + Nat64.toNat(grant.amount) + live.fee > live.balance) return #err("Insufficient reserved treasury funds");
								// Validate inputs before taking the payout lock.
								let recipientOwner = Principal.fromText(grant.recipient);
								if (Principal.isAnonymous(recipientOwner) or recipientOwner == Principal.fromActor(Defunds)) return #err("Invalid ICRC recipient");
								let nowInt = Time.now();
								if (nowInt < 0 or Int.abs(nowInt) > 18_446_744_073_709_551_615) {
									return #err("Invalid ICRC payout timestamp");
								};
								let createdAt = Nat64.fromNat(Int.abs(nowInt));
								let transferArgs : Icrc1TransferArg = {
									from_subaccount = null;
									to = { owner = recipientOwner; subaccount = null };
									amount = Nat64.toNat(grant.amount);
									fee = ?live.fee;
									memo = ?Text.encodeUtf8("grant:" # Nat.toText(grantId));
									created_at_time = ?createdAt;
								};
								let ledger = icrc1LedgerActor(ledgerCanister);
								markCommitted(grant);
								icrcPayouts.put(grantId, #paying(createdAt));
								markIcrcPaying(grantId, createdAt);

								try {
									let transferResult = await ledger.icrc1_transfer(transferArgs);
									// Reconciliation may have completed while the ledger
									// call was in flight. Never overwrite a recorded
									// receipt, or mutate a newer payout attempt.
									switch (icrcPayouts.get(grantId)) {
										case null { return #err("ICRC payout state changed during transfer") };
										case (?current) {
											switch (current) {
												case (#paid(blockIndex)) {
													return settleIcrcPayout(grantId, grant.amount, blockIndex);
												};
												case (#paying(currentAt)) {
													if (currentAt != createdAt) return #err("ICRC payout attempt changed");
												};
												case (#reconciliationRequired(currentAt)) {
													if (currentAt != createdAt) return #err("ICRC payout attempt changed");
												};
											};
										};
									};
									switch (transferResult) {
										case (#Ok(blockIndexNat)) {
											if (blockIndexNat > 18_446_744_073_709_551_615) {
												icrcPayouts.put(grantId, #reconciliationRequired(createdAt));
									requirePayoutReconciliation(grantId, createdAt);
												return #err("ICRC transfer succeeded; block index needs reconciliation");
											};
											let blockIndex = Nat64.fromNat(blockIndexNat);
											// Save the receipt first; a later state error must
											// never permit a second on-chain payment.
											icrcPayouts.put(grantId, #paid(blockIndex));
											return settleIcrcPayout(grantId, grant.amount, blockIndex);
										};
										case (#Err(#Duplicate({ duplicate_of }))) {
											if (duplicate_of > 18_446_744_073_709_551_615) {
												icrcPayouts.put(grantId, #reconciliationRequired(createdAt));
									requirePayoutReconciliation(grantId, createdAt);
												return #err("ICRC duplicate block index needs reconciliation");
											};
											let blockIndex = Nat64.fromNat(duplicate_of);
											icrcPayouts.put(grantId, #paid(blockIndex));
											return settleIcrcPayout(grantId, grant.amount, blockIndex);
										};
										case (#Err(_)) {
											// A definitive ledger rejection did not transfer
											// funds. Allow a new, explicit retry.
											// A privileged reconciliation may have locked
											// this exact attempt. Do not clear that lock
											// while an operator verifies a block.
											switch (icrcPayouts.get(grantId)) {
												case (?(#paying(currentAt))) {
													if (currentAt == createdAt) {
														ignore icrcPayouts.remove(grantId);
														resetPayoutToCommitted(grantId, createdAt);
													};
												};
												case (_) {};
											};
											return #err("ICRC transfer rejected by ledger");
										};
									};
								} catch (_) {
									// A network rejection is ambiguous. A concurrent
									// operator may already have verified a receipt.
									switch (icrcPayouts.get(grantId)) {
										case null { return #err("ICRC payout state disappeared after ledger call") };
										case (?current) {
											switch (current) {
												case (#paid(blockIndex)) {
													return settleIcrcPayout(grantId, grant.amount, blockIndex);
												};
												case (#paying(currentAt)) {
													if (currentAt != createdAt) return #err("ICRC payout attempt changed");
												};
												case (#reconciliationRequired(currentAt)) {
													if (currentAt != createdAt) return #err("ICRC payout attempt changed");
												};
											};
										};
									};
									icrcPayouts.put(grantId, #reconciliationRequired(createdAt));
									requirePayoutReconciliation(grantId, createdAt);
									return #err("ICRC transfer outcome unknown; manual reconciliation required");
								};
							};
						};
					};
				};

				// A completed payout is idempotent even after the Grant has moved
				// from #approved to #released. This lets callers recover the ledger
				// receipt after a client timeout or lost response.
				switch (treasuryCommitments.get(grantId)) {
					case (?existing) {
						switch (existing.status) {
							case (#paid(blockIndex)) { return #ok(blockIndex) };
							case (_) {};
						};
					};
					case null {};
				};

				if (grant.grantStatus != #approved) {
					return #err("Grant must be approved to claim");
				};

				let commitment = switch (treasuryCommitments.get(grantId)) {
					case (?existing) {
						switch (existing.status) {
							case (#awaitingFunding) {
								switch (await tryCommitApprovedGrant(grant)) {
									case (#err(message)) { return #err(message) };
									case (#ok(updated)) { updated };
								};
							};
							case (_) { existing };
						};
					};
					case null {
						switch (await tryCommitApprovedGrant(grant)) {
							case (#err(message)) { return #err(message) };
							case (#ok(created)) { created };
						};
					};
				};

				switch (commitment.status) {
					case (#awaitingFunding) {
						return #err("Grant is approved but awaiting treasury funding");
					};
					case (#paid(blockIndex)) {
						return #ok(blockIndex);
					};
					case (#committed) {};
					case (#paying(_)) {};
					case (#reconciliationRequired(_)) {
						return #err("Payout requires ledger reconciliation before retry");
					};
				};

				switch (grant.currency) {
					case (#ICP) {
						if (not isValidIcpAccountIdentifier(grant.recipient)) {
							return #err("Invalid ICP recipient account identifier");
						};
						let payoutCreatedAt = switch (beginOrResumeIcpPayout(grantId)) {
							case (#ok(timestamp)) { timestamp };
							case (#err(message)) {
								if (Text.startsWith(message, #text("PAID:"))) {
									switch (treasuryCommitments.get(grantId)) {
										case (?paidCommitment) {
											switch (paidCommitment.status) {
												case (#paid(blockIndex)) { return #ok(blockIndex) };
												case (_) {};
											};
										};
										case null {};
									};
								};
								return #err(message);
							};
						};

						let transferArgs : ICPTypes.TransferArgs = {
							memo = Nat64.fromNat(grantId);
							amount = { e8s = grant.amount };
							fee = { e8s = ICP_FEE };
							from_subaccount = null;
							to = Blob.fromArray(Hex.decode(grant.recipient));
							created_at_time = ?{ timestamp_nanos = payoutCreatedAt };
						};

						try {
							let transferResult = await ICPLedger.transfer(transferArgs);
							switch (transferResult) {
								case (#Ok(blockIndex)) {
									if (not ensureGrantReleased(grantId)) {
										return #err("Transfer succeeded but grant status could not be reconciled");
									};
									markPaid(grantId, blockIndex);
									
									#ok(blockIndex);
								};
								case (#Err(#TxDuplicate({ duplicate_of }))) {
									if (not ensureGrantReleased(grantId)) {
										return #err("Transfer already succeeded but grant status could not be reconciled");
									};
									markPaid(grantId, duplicate_of);
									#ok(duplicate_of);
								};
								case (#Err(#InsufficientFunds(_))) {
									resetPayoutToCommitted(grantId, payoutCreatedAt);
									#err("Treasury ledger balance is insufficient; commitment remains reserved");
								};
								case (#Err(#BadFee(_))) {
									resetPayoutToCommitted(grantId, payoutCreatedAt);
									#err("Ledger fee changed; payout can be retried after fee configuration is updated");
								};
								case (#Err(#TxCreatedInFuture)) {
									resetPayoutToCommitted(grantId, payoutCreatedAt);
									#err("Ledger rejected payout timestamp as future; payout can be retried");
								};
								case (#Err(#TxTooOld(_))) {
									requirePayoutReconciliation(grantId, payoutCreatedAt);
									#err("Payout attempt is outside the ledger deduplication window and requires reconciliation");
								};
							};
						} catch (_) {
							requirePayoutReconciliation(grantId, payoutCreatedAt);
							#err("Payout result is uncertain; ledger reconciliation is required before retry");
						};
					};
					case (_) {
						#err("This currency is not yet enabled for committed Main Fund payout");
					};
				};
			};
		};
	};

	public shared ({ caller }) func reconcileIcpGrantPayout(
		grantId : Nat,
		paidBlockIndex : ?Nat64,
	) : async Result.Result<TreasuryCommitment, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot reconcile payouts");
		};
		if (not canManageConcilMembers(caller)) {
			return #err("Only controllers or council members can reconcile payouts");
		};

		switch (treasuryCommitments.get(grantId)) {
			case null { #err("Treasury commitment not found") };
			case (?existing) {
					if (existing.currency != #ICP) return #err("Use ICRC payout reconciliation for this currency");
				switch (existing.status) {
					case (#reconciliationRequired({ createdAt })) {
						switch (paidBlockIndex) {
							case (?blockIndex) {
								switch (grants.getGrant(grantId)) {
									case null { return #err("Grant not found") };
									case (?grant) {
										switch (
											await verifyIcpPayoutBlock(
												grantId,
												grant,
												existing,
												blockIndex,
												createdAt,
											)
										) {
											case (#err(message)) { return #err(message) };
											case (#ok(())) {};
										};
									};
								};

								// Re-check the same reconciliation attempt after all
								// ledger awaits before making irreversible state changes.
								switch (treasuryCommitments.get(grantId)) {
									case (?current) {
										switch (current.status) {
											case (#reconciliationRequired({ createdAt = currentCreatedAt })) {
												if (currentCreatedAt != createdAt) {
													return #err("Payout reconciliation state changed during verification");
												};
											};
											case (#paid(existingBlock)) {
												return #ok(current);
											};
											case (_) {
												return #err("Payout is no longer awaiting reconciliation");
											};
										};
									};
									case null { return #err("Treasury commitment disappeared during reconciliation") };
								};

								if (not ensureGrantReleased(grantId)) {
									return #err("Could not reconcile grant status to released");
								};
								markPaid(grantId, blockIndex);
							};
							case null {
								// Reconciliation is a privileged explicit decision that
								// the old attempt did not settle. Return it to committed
								// only if the same reconciliation attempt is still current.
								switch (treasuryCommitments.get(grantId)) {
									case (?current) {
										switch (current.status) {
											case (#reconciliationRequired({ createdAt = currentCreatedAt })) {
												if (currentCreatedAt == createdAt) {
													treasuryCommitments.put(
														grantId,
														{
															current with
															status = #committed;
															updatedAt = Time.now();
														},
													);
													bumpTreasuryVersion();
												};
											};
											case (_) {};
										};
									};
									case null {};
								};
							};
						};
						switch (treasuryCommitments.get(grantId)) {
							case (?updated) { #ok(updated) };
							case null { #err("Treasury commitment disappeared during reconciliation") };
						};
					};
					case (_) {
						#err("Payout is not awaiting reconciliation");
					};
				};
			};
		};
	};

	// Get voting status for a grant
	public query func getGrantVotingStatus(grantId : Nat) : async ?GrantTypes.VotingStatus {
		switch (grants.getGrant(grantId)) {
			case null { null };
			case (?grant) { grant.votingStatus };
		};
	};

	public shared ({ caller }) func addGrantComment(grantId : Nat, content : Text) : async Result.Result<Nat, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot comment");
		} else {
			let comment : GrantTypes.Comment = {
				authorId = caller;
				content = content;
				timestamp = Time.now();
			};

			if (grants.addComment(grantId, comment)) {
				#ok(1);
			} else {
				#err("Failed to add comment");
			};
		};
	};

	public query func getGrantComments(grantId : Nat) : async [GrantTypes.Comment] {
		switch (grants.getGrant(grantId)) {
			case null { [] };
			case (?grant) { grant.comments };
		};
	};

	//============================================================================================================
	// Group Management
	//============================================================================================================
	public shared ({ caller }) func createGroup(name : Text, description : Text, isPublic : Bool, currency : Types.Currency) : async Result.Result<GroupTypes.GroupFund, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot create groups");
		} else {
			switch (votingPowers.get(caller)) {
				case (null) {
					#err("User must have voting power to create groups");
				};
				case (?power) {
					if (power.totalPower == 0) {
						#err("Insufficient voting power to create groups");
					} else {
						let r = groups.createGroupFund(caller, name, description, isPublic, currency);
						#ok(r);
					};
				};
			};
		};
	};

	public shared ({ caller }) func addGroupMember(groupId : Nat, memberName : Text, memberPrincipal : Principal, votingPower : Nat) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot manage members");
		} else {
			switch (groups.getGroup(groupId)) {
				case null { #err("Group not found") };
				case (?group) {
					if (group.creator != caller) {
						#err("Only the fund creator can manage members");
					} else if (groups.hasActiveProposals(groupId)) {
						#err("Voting membership is frozen while a proposal is active");
					} else if (Principal.isAnonymous(memberPrincipal)) {
						#err("Cannot add anonymous principal as a fund member");
					} else {
						let member : GroupTypes.Member = {
							name = memberName;
							principal = memberPrincipal;
							votingPower = votingPower;
						};
						groups.addMember(groupId, member);
					};
				};
			};
		};
	};

	public shared ({ caller }) func removeGroupMember(groupId : Nat, memberPrincipal : Principal) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot manage members");
		} else {
			switch (groups.getGroup(groupId)) {
				case null { #err("Group not found") };
				case (?group) {
					if (group.creator != caller) {
						#err("Only the fund creator can manage members");
					} else if (memberPrincipal == group.creator) {
						#err("The fund creator cannot be removed");
					} else if (groups.hasActiveProposals(groupId)) {
						#err("Voting membership is frozen while a proposal is active");
					} else {
						switch (groups.removeMember(groupId, memberPrincipal)) {
              case (#err(e)) #err(e);
              case (#ok()) {
                let wasManager = Array.find<(Nat, Principal)>(portfolioManagers, func((id, p)) { id == groupId and p == memberPrincipal }) != null;
                portfolioManagers := Array.filter<(Nat, Principal)>(portfolioManagers, func((id, p)) { not (id == groupId and p == memberPrincipal) });
                if (wasManager) portfolioManagerEvents := Array.append<PortfolioTypes.ManagerEvent>(portfolioManagerEvents, [{ fundId = groupId; principal = memberPrincipal; granted = false; performedBy = caller; at = Time.now() }]);
                #ok(())
              };
            };
					};
				};
			};
		};
	};

	public shared ({ caller }) func updateGroup(groupId : Nat, name : Text, description : Text, isPublic : Bool) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot update groups");
		} else {
			groups.updateGroup(groupId, caller, name, description, isPublic);
		};
	};

	public shared ({ caller }) func updateGroupMemberVotingPower(groupId : Nat, memberPrincipal : Principal, votingPower : Nat) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot manage members");
		} else {
			switch (groups.getGroup(groupId)) {
				case null { #err("Group not found") };
				case (?group) {
					if (group.creator != caller) {
						#err("Only the fund creator can manage voting power");
					} else if (groups.hasActiveProposals(groupId)) {
						#err("Voting power is frozen while a proposal is active");
					} else if (memberPrincipal == group.creator and votingPower == 0) {
						#err("The fund creator must retain voting power");
					} else {
						groups.updateMemberVotingPower(groupId, memberPrincipal, votingPower);
					};
				};
			};
		};
	};

	public shared ({ caller }) func updateGroupMemberName(groupId : Nat, memberPrincipal : Principal, memberName : Text) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot manage members");
		} else {
			switch (groups.getGroup(groupId)) {
				case null { #err("Group not found") };
				case (?group) {
					if (group.creator != caller) {
						#err("Only the fund creator can manage member names");
					} else {
						groups.updateMemberName(groupId, memberPrincipal, memberName);
					};
				};
			};
		};
	};

	private func canReadGroup(caller : Principal, group : GroupTypes.GroupFund) : Bool {
		group.isPublic or (
			not Principal.isAnonymous(caller) and
			(group.creator == caller or groups.isMember(group.members, caller))
		)
	};

	// Group query methods. Public funds are inspectable by everyone; private
	// funds are visible only to their members.
	public query ({ caller }) func getGroup(groupId : Nat) : async ?GroupTypes.GroupFund {
		switch (groups.getGroup(groupId)) {
			case null { null };
			case (?group) {
				if (canReadGroup(caller, group)) { ?group } else { null };
			};
		};
	};

	public query ({ caller }) func getAllGroups() : async [GroupTypes.GroupFund] {
		Array.filter<GroupTypes.GroupFund>(
			groups.getAllGroups(),
			func(group : GroupTypes.GroupFund) : Bool { canReadGroup(caller, group) },
		);
	};

	public query func getPublicGroups() : async [GroupTypes.GroupFund] {
		groups.getPublicGroups();
	};

	public query ({ caller }) func getMyGroups() : async [GroupTypes.GroupFund] {
		if (Principal.isAnonymous(caller)) {
			[];
		} else {
			groups.getUserGroups(caller);
		};
	};

	// Proposal methods
	public shared ({ caller }) func createGroupProposal(groupId : Nat, title : Text, description : Text, recipient : Principal, amount : Nat) : async Result.Result<GroupTypes.GroupProposal, Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot create proposals");
		} else {
			let fund=switch(groups.getGroup(groupId)){case null return #err("Fund not found");case (?g)g};
      let legacy=FundCurrencies.legacy(fund.currency);
      let configured=switch(FundCurrencies.find(fundCurrencyEntries,groupId,fund.currency,legacy.id)){case null legacy;case (?c)c};
      if(not configured.enabled) return #err("Currency disabled for new proposals");
      switch(groups.createGroupProposal(caller,groupId,title,description,recipient,amount)){
        case (#err(e)) #err(e);
        case (#ok(proposal)){proposalCurrencySnapshots:=Array.append<(Nat,FundCurrencyTypes.Currency)>(proposalCurrencySnapshots,[(proposal.id,legacy)]);#ok(proposal)};
      };
		};
	};

	public shared ({ caller }) func cancelGroupProposal(groupId : Nat, proposalId : Nat) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot close proposals");
		} else {
			groups.cancelGroupProposal(caller, groupId, proposalId);
		};
	};

	public shared ({ caller }) func voteOnProposal(groupId : Nat, proposalId : Nat, voteYes : Bool) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot vote");
		} else {
			await groups.vote(caller, groupId, proposalId, voteYes);
		};
	};

	public query ({ caller }) func getProposal(proposalId : Nat) : async ?GroupTypes.GroupProposal {
		switch (groups.getProposal(proposalId)) {
			case null { null };
			case (?proposal) {
				switch (groups.getGroup(proposal.groupId)) {
					case null { null };
					case (?group) {
						if (canReadGroup(caller, group)) { ?proposal } else { null };
					};
				};
			};
		};
	};

	public query ({ caller }) func getGroupProposals(groupId : Nat) : async [GroupTypes.GroupProposal] {
		switch (groups.getGroup(groupId)) {
			case null { [] };
			case (?group) {
				if (canReadGroup(caller, group)) {
					groups.getGroupProposals(groupId)
				} else {
					[]
				};
			};
		};
	};

	public query ({ caller }) func getAllProposals() : async [GroupTypes.GroupProposal] {
		Array.filter<GroupTypes.GroupProposal>(
			groups.getAllProposals(),
			func(proposal : GroupTypes.GroupProposal) : Bool {
				switch (groups.getGroup(proposal.groupId)) {
					case null { false };
					case (?group) { canReadGroup(caller, group) };
				};
			},
		);
	};

	public shared ({ caller }) func joinGroup(groupId : Nat) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			#err("Anonymous users cannot join groups");
		} else {
			groups.joinGroupFund(caller, groupId);
		};
	};

	//============================================================================================================
	// AI Agent Fund Management
	//============================================================================================================

	public shared ({ caller }) func createAIAgentFund(
		name : Text,
		description : Text,
		isPublic : Bool,
		strategy : GroupTypes.AIStrategy,
		riskTolerance : Nat,
		maxAllocationPct : Nat,
		autoApproveThreshold : Nat,
	) : async Result.Result<GroupTypes.AIAgentFund, Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot create AI Agent Funds");
		};
		if (riskTolerance < 1 or riskTolerance > 100) {
			return #err("riskTolerance must be between 1 and 100");
		};
		if (maxAllocationPct < 1 or maxAllocationPct > 100) {
			return #err("maxAllocationPct must be between 1 and 100");
		};
		if (autoApproveThreshold > 100) {
			return #err("autoApproveThreshold must be between 0 and 100");
		};
		let config : GroupTypes.AIAgentConfig = {
			strategy = strategy;
			riskTolerance = riskTolerance;
			maxAllocationPct = maxAllocationPct;
			autoApproveThreshold = autoApproveThreshold;
			enabled = true;
		};
		let aiFund = groups.createAIAgentFund(caller, name, description, isPublic, config);
		#ok(aiFund);
	};

	public shared ({ caller }) func setAIAgentConfig(
		groupId : Nat,
		strategy : GroupTypes.AIStrategy,
		riskTolerance : Nat,
		maxAllocationPct : Nat,
		autoApproveThreshold : Nat,
		enabled : Bool,
	) : async Result.Result<(), Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot update AI Agent configuration");
		};
		if (riskTolerance < 1 or riskTolerance > 100) {
			return #err("riskTolerance must be between 1 and 100");
		};
		if (maxAllocationPct < 1 or maxAllocationPct > 100) {
			return #err("maxAllocationPct must be between 1 and 100");
		};
		if (autoApproveThreshold > 100) {
			return #err("autoApproveThreshold must be between 0 and 100");
		};
		let config : GroupTypes.AIAgentConfig = {
			strategy = strategy;
			riskTolerance = riskTolerance;
			maxAllocationPct = maxAllocationPct;
			autoApproveThreshold = autoApproveThreshold;
			enabled = enabled;
		};
		groups.setAIAgentConfig(groupId, caller, config);
	};

	public shared ({ caller }) func runAIEvaluation(groupId : Nat) : async Result.Result<[GroupTypes.AIProposalEvaluation], Text> {
		if (Principal.isAnonymous(caller)) {
			return #err("Anonymous users cannot run AI evaluations");
		};
		let fund=switch(groups.getGroup(groupId)){case null return #err("Fund not found");case (?g)g};
    let legacy=FundCurrencies.legacy(fund.currency);
    for (proposal in groups.getGroupProposals(groupId).vals()) {
      // Match evaluateProposals: closed proposals must not block active work.
      if (proposal.status == #active) {
        let denomination = proposalCurrency(proposal);
        if (denomination.id != legacy.id or denomination.decimals != legacy.decimals) {
          return #err("AI budget scoring is unavailable for mixed-currency proposals");
        };
      };
    };
    groups.evaluateProposals(groupId, caller);
	};

	public query ({ caller }) func getAIAgentFund(groupId : Nat) : async ?GroupTypes.AIAgentFund {
		switch (groups.getAIAgentFund(groupId)) {
			case null { null };
			case (?fund) {
				if (canReadGroup(caller, fund.groupFund)) { ?fund } else { null };
			};
		};
	};

	public query ({ caller }) func getAllAIAgentFunds() : async [GroupTypes.AIAgentFund] {
		Array.filter<GroupTypes.AIAgentFund>(
			groups.getAllAIAgentFunds(),
			func(fund : GroupTypes.AIAgentFund) : Bool {
				canReadGroup(caller, fund.groupFund)
			},
		);
	};

	public query func getPublicAIAgentFunds() : async [GroupTypes.AIAgentFund] {
		groups.getPublicAIAgentFunds();
	};

	public query ({ caller }) func getMyAIAgentFunds() : async [GroupTypes.AIAgentFund] {
		if (Principal.isAnonymous(caller)) {
			[];
		} else {
			groups.getUserAIAgentFunds(caller);
		};
	};


	
};
