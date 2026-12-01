import Debug "mo:base/Debug";
import Text "mo:base/Text";
import Nat "mo:base/Nat";
import Principal "mo:base/Principal";
import Result "mo:base/Result";
import Array "mo:base/Array";
import Iter "mo:base/Iter";
import Time "mo:base/Time";
import TrieMap "mo:base/TrieMap";
import Hash "mo:base/Hash";
import Blob "mo:base/Blob";
import Buffer "mo:base/Buffer";

import Types "types";
import BaseTypes "../types";

module {

    type GroupFund = Types.GroupFund;
    type LegacyGroupFund = Types.LegacyGroupFund;
    type GroupProposal = Types.GroupProposal;
    type Member = Types.Member;
    type AIAgentFund = Types.AIAgentFund;
    type AIAgentFundRecord = Types.AIAgentFundRecord;
    type AIAgentConfig = Types.AIAgentConfig;
    type AIProposalEvaluation = Types.AIProposalEvaluation;
    type Currency = BaseTypes.Currency;

    public class Groups(stableGroupId : Nat, stableGroups : [(Nat, LegacyGroupFund)], stableGroupCurrencies : [(Nat, Currency)], stableProposalId : Nat, stableProposals : [(Nat, GroupProposal)], mainActorPrincipal : Principal, stableAIAgentFunds : [(Nat, AIAgentFundRecord)]) {
        
        private var nextGroupId : Nat = stableGroupId;
        private var nextProposalId : Nat = stableProposalId;

        private func natHash(n : Nat) : Hash.Hash {
            Text.hash(Nat.toText(n));
        };

        var groupFunds : TrieMap.TrieMap<Nat, GroupFund> = TrieMap.TrieMap<Nat, GroupFund>(Nat.equal, natHash);
        let stableCurrencyMap = TrieMap.fromEntries<Nat, Currency>(Iter.fromArray(stableGroupCurrencies), Nat.equal, natHash);
        groupFunds := TrieMap.fromEntries<Nat, GroupFund>(
            Iter.map<(Nat, LegacyGroupFund), (Nat, GroupFund)>(
                Iter.fromArray(stableGroups),
                func((groupId, g)) {
                    let currency = switch (stableCurrencyMap.get(groupId)) {
                        case (?c) c;
                        case null #ICP;
                    };
                    (
                        groupId,
                        {
                            id = g.id;
                            name = g.name;
                            description = g.description;
                            creator = g.creator;
                            currency = currency;
                            isPublic = g.isPublic;
                            members = g.members;
                            balance = g.balance;
                            proposals = g.proposals;
                            createdAt = g.createdAt;
                            account = g.account;
                        },
                    );
                },
            ),
            Nat.equal,
            natHash,
        );

        var groupProposals : TrieMap.TrieMap<Nat, GroupProposal> = TrieMap.TrieMap<Nat, GroupProposal>(Nat.equal, natHash);
        groupProposals := TrieMap.fromEntries<Nat, GroupProposal>(Iter.fromArray(stableProposals), Nat.equal, natHash);

        // AI Agent Fund storage: groupId -> AIAgentFundRecord (AI-specific fields only)
        var aiAgentFunds : TrieMap.TrieMap<Nat, AIAgentFundRecord> = TrieMap.TrieMap<Nat, AIAgentFundRecord>(Nat.equal, natHash);
        aiAgentFunds := TrieMap.fromEntries<Nat, AIAgentFundRecord>(Iter.fromArray(stableAIAgentFunds), Nat.equal, natHash);

        public func toStable() : [(Nat, LegacyGroupFund)] {
            Iter.toArray(
                Iter.map<(Nat, GroupFund), (Nat, LegacyGroupFund)>(
                    groupFunds.entries(),
                    func((groupId, g)) {
                        (
                            groupId,
                            {
                                id = g.id;
                                name = g.name;
                                description = g.description;
                                creator = g.creator;
                                isPublic = g.isPublic;
                                members = g.members;
                                balance = g.balance;
                                proposals = g.proposals;
                                createdAt = g.createdAt;
                                account = g.account;
                            },
                        );
                    },
                )
            );
        };

        public func toStableCurrencies() : [(Nat, Currency)] {
            Iter.toArray(
                Iter.map<(Nat, GroupFund), (Nat, Currency)>(
                    groupFunds.entries(),
                    func((groupId, g)) { (groupId, g.currency) },
                )
            );
        };

        public func getNextGroupId() : Nat {
            nextGroupId;
        };

        public func toStableProposals() : [(Nat, GroupProposal)] {
            Iter.toArray(groupProposals.entries());
        };

        public func getNextProposalId() : Nat {
            nextProposalId;
        };
        // Helper to generate subaccount for group
        public func mainActorGroupSubaccount(groupId : Nat) : [Nat8] {
            let subaccount = Array.init<Nat8>(32, 0);
            subaccount[0] := 1; // 0x01 for principal-based subaccount
            let principalBytes = Blob.toArray(Principal.toBlob(mainActorPrincipal));
            let groupIdBytes = Text.encodeUtf8(Nat.toText(groupId));
            let pLen = if (principalBytes.size() > 15) 15 else principalBytes.size();
            let gLen = if (groupIdBytes.size() > 16) 16 else groupIdBytes.size();
            for (i in Iter.range(0, pLen - 1)) {
                subaccount[i + 1] := principalBytes[i];
            };
            for (j in Iter.range(0, gLen - 1)) {
                subaccount[1 + pLen + j] := groupIdBytes[j];
            };
            Array.freeze(subaccount)
        };

        public func createGroupFund(caller: Principal, name : Text, description : Text, isPublic : Bool, currency : Currency ) : GroupFund {
            let groupId = nextGroupId;
            if (Nat.toText(groupId).size() > 16) {
                Debug.trap("Fund ID exceeds treasury subaccount encoding capacity");
            };
            switch (groupFunds.get(groupId)) {
                case (?_) Debug.trap("Fund ID already exists");
                case null {};
            };
            let member : Member = {
                name = "Owner";
                principal = caller;
                votingPower = 1;
            };
            let account = mainActorGroupSubaccount(groupId);
            for (existing in groupFunds.vals()) {
                if (Blob.fromArray(existing.account) == Blob.fromArray(account)) {
                    Debug.trap("Duplicate fund treasury subaccount");
                };
            };
            let newGroup : GroupFund = {
                id = groupId;
                name = name;
                description = description;
                creator = caller;
                currency = currency;
                isPublic = isPublic;
                members = [member];
                balance = 0;
                proposals = [];
                createdAt = Time.now();
                account = account;
            };
            groupFunds.put(groupId, newGroup);
            nextGroupId += 1;
            newGroup;
        };
        // Helper to check if caller is a member
        public func isMember(members : [Member], caller : Principal) : Bool {
            for (member in members.vals()) {
                if (member.principal == caller) return true;
            };
            false;
        };

        private func containsPrincipal(principals : [Principal], target : Principal) : Bool {
            Array.find<Principal>(principals, func(p) { p == target }) != null
        };

        private func memberVotingPower(members : [Member], caller : Principal) : Nat {
            switch (Array.find<Member>(members, func(m) { m.principal == caller })) {
                case null { 0 };
                case (?member) { member.votingPower };
            }
        };

        // Count each principal once so historical duplicate memberships cannot
        // inflate the total power used by a proposal.
        private func totalMemberVotingPower(members : [Member]) : Nat {
            let seen = TrieMap.TrieMap<Principal, Bool>(Principal.equal, Principal.hash);
            var total : Nat = 0;
            for (member in members.vals()) {
                if (seen.get(member.principal) == null) {
                    seen.put(member.principal, true);
                    total += member.votingPower;
                };
            };
            total
        };

        private func votingPowerFor(members : [Member], voters : [Principal]) : Nat {
            let seen = TrieMap.TrieMap<Principal, Bool>(Principal.equal, Principal.hash);
            var total : Nat = 0;
            for (member in members.vals()) {
                if (
                    seen.get(member.principal) == null and
                    containsPrincipal(voters, member.principal)
                ) {
                    seen.put(member.principal, true);
                    total += member.votingPower;
                };
            };
            total
        };

        public func hasActiveProposals(groupId : Nat) : Bool {
            for (proposal in groupProposals.vals()) {
                if (proposal.groupId == groupId) {
                    switch (proposal.status) {
                        case (#active) { return true };
                        case (_) {};
                    };
                };
            };
            false
        };

        public func joinGroupFund(caller: Principal, groupId : Nat) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    if (not group.isPublic) {
                        #err("Group is private");
                    } else if (isMember(group.members, caller)) {
                        #err("Already a group member");
                    } else {
                        // Public discovery does not grant permissionless governance.
                        // Self-joined users enter as observers with zero voting power.
                        let member : Member = {
                            name = "";
                            principal = caller;
                            votingPower = 0;
                        };
                        let updatedMembers = Array.append(group.members, [member]);
                        let updatedGroup = {
                            group with members = updatedMembers
                        };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    };
                };
            };
        };

        public func createGroupProposal(caller: Principal, groupId : Nat, title : Text, description : Text, recipient : Principal, amount : Nat) : Result.Result<GroupProposal, Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    let votingPower = memberVotingPower(group.members, caller);
                    if (not isMember(group.members, caller)) {
                        #err("Not a group member");
                    } else if (votingPower == 0) {
                        #err("Member does not have governance voting power");
                    } else if (Text.size(title) == 0) {
                        #err("Proposal title is required");
                    } else if (amount == 0) {
                        #err("Proposal amount must be greater than zero");
                    } else {
                        let proposalId = nextProposalId;
                        let proposal : GroupProposal = {
                            id = proposalId;
                            groupId = groupId;
                            title = title;
                            description = description;
                            recipient = recipient;
                            amount = amount;
                            yesVotes = [];
                            noVotes = [];
                            status = #active;
                            createdAt = Time.now();
                        };
                        groupProposals.put(proposalId, proposal);
                        groupFunds.put(
                            groupId,
                            { group with proposals = Array.append(group.proposals, [proposalId]) },
                        );

                        nextProposalId += 1;
                        #ok(proposal);
                    };
                };
            };
        };

        public func cancelGroupProposal(caller : Principal, groupId : Nat, proposalId : Nat) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    if (group.creator != caller) {
                        return #err("Only the fund creator can close an active proposal");
                    };
                    switch (groupProposals.get(proposalId)) {
                        case null { #err("Proposal not found") };
                        case (?proposal) {
                            if (proposal.groupId != groupId) {
                                #err("Proposal does not belong to this group")
                            } else {
                                switch (proposal.status) {
                                    case (#active) {
                                        // V1 has no separate cancelled state. Closing by the owner
                                        // records the existing terminal #rejected state explicitly.
                                        groupProposals.put(proposalId, { proposal with status = #rejected });
                                        #ok();
                                    };
                                    case (_) { #err("Proposal is not active") };
                                };
                            };
                        };
                    };
                };
            };
        };

        public func vote(caller: Principal, groupId : Nat, proposalId : Nat, voteYes : Bool) : async Result.Result<(), Text> {
            switch (groupProposals.get(proposalId)) {
                case null { #err("Proposal not found") };
                case (?proposal) {
                    if (proposal.groupId != groupId) {
                        return #err("Proposal does not belong to this group");
                    };
                    switch (proposal.status) {
                        case (#active) {};
                        case (_) { return #err("Proposal is not active") };
                    };
                    switch (groupFunds.get(groupId)) {
                        case null { #err("Group not found") };
                        case (?group) {
                            let member = Array.find<Member>(group.members, func(m) { m.principal == caller });
                            switch (member) {
                                case null { #err("Not a group member") };
                                case (?memberInfo) {
                                    if (memberInfo.votingPower == 0) {
                                        return #err("Member does not have governance voting power");
                                    };
                                    if (
                                        containsPrincipal(proposal.yesVotes, caller) or
                                        containsPrincipal(proposal.noVotes, caller)
                                    ) {
                                        return #err("Member has already voted on this proposal");
                                    };

                                    let updatedProposal = if (voteYes) {
                                        {
                                            proposal with yesVotes = Array.append(proposal.yesVotes, [caller])
                                        };
                                    } else {
                                        {
                                            proposal with noVotes = Array.append(proposal.noVotes, [caller])
                                        };
                                    };

                                    let totalPower = totalMemberVotingPower(group.members);
                                    if (totalPower == 0) {
                                        return #err("Group has no voting power");
                                    };

                                    let yesPower = votingPowerFor(group.members, updatedProposal.yesVotes);
                                    let noPower = votingPowerFor(group.members, updatedProposal.noVotes);
                                    var finalProposal = updatedProposal;

                                    // Majority is calculated against total fund voting power,
                                    // not just votes already cast.
                                    if (yesPower * 2 > totalPower) {
                                        finalProposal := { updatedProposal with status = #accepted };
                                    } else if (noPower * 2 >= totalPower) {
                                        // At 50% No power, a >50% Yes majority is no longer reachable.
                                        finalProposal := { updatedProposal with status = #rejected };
                                    };

                                    groupProposals.put(proposalId, finalProposal);
                                    #ok();
                                };
                            };
                        };
                    };
                };
            };
        };

        // Member management methods
        public func addMember(groupId : Nat, member : Member) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    if (Array.find<Member>(group.members, func(m) { m.principal == member.principal }) != null) {
                        #err("Member already exists");
                    } else {
                        let updatedMembers = Array.append(group.members, [member]);
                        let updatedGroup = { group with members = updatedMembers };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    }
                }
            }
        };

        public func removeMember(groupId : Nat, principal : Principal) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    let updatedMembers = Array.filter<Member>(group.members, func(m) { m.principal != principal });
                    if (Array.size(updatedMembers) == Array.size(group.members)) {
                        #err("Member not found");
                    } else {
                        let updatedGroup = { group with members = updatedMembers };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    }
                }
            }
        };

        public func updateGroup(groupId : Nat, caller : Principal, name : Text, description : Text, isPublic : Bool) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    if (group.creator != caller) {
                        #err("Only the fund creator can update fund metadata");
                    } else {
                        let updatedGroup : GroupFund = {
                            group with
                            name = name;
                            description = description;
                            isPublic = isPublic;
                        };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    }
                }
            }
        };

        public func updateMemberVotingPower(groupId : Nat, principal : Principal, votingPower : Nat) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    var found = false;
                    let updatedMembers = Array.map<Member, Member>(group.members, func(m) {
                        if (m.principal == principal) {
                            found := true;
                            { m with votingPower = votingPower }
                        } else m
                    });
                    if (not found) {
                        #err("Member not found");
                    } else {
                        let updatedGroup = { group with members = updatedMembers };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    }
                }
            }
        };

        public func updateMemberName(groupId : Nat, principal : Principal, name : Text) : Result.Result<(), Text> {
            switch (groupFunds.get(groupId)) {
                case null { #err("Group not found") };
                case (?group) {
                    var found = false;
                    let updatedMembers = Array.map<Member, Member>(group.members, func(m) {
                        if (m.principal == principal) {
                            found := true;
                            { m with name = name }
                        } else m
                    });
                    if (not found) {
                        #err("Member not found");
                    } else {
                        let updatedGroup = { group with members = updatedMembers };
                        groupFunds.put(groupId, updatedGroup);
                        #ok();
                    }
                }
            }
        };

        // Query methods
        public func getGroup(groupId : Nat) : ?GroupFund {
            groupFunds.get(groupId)
        };

        public func getAllGroups() : [GroupFund] {
            Iter.toArray(Iter.map(groupFunds.vals(), func(g : GroupFund) : GroupFund { g }))
        };

        public func getPublicGroups() : [GroupFund] {
            let groups = Iter.toArray(groupFunds.vals());
            Array.filter<GroupFund>(groups, func(g) { g.isPublic })
        };

        public func getUserGroups(user : Principal) : [GroupFund] {
            let groups = Iter.toArray(groupFunds.vals());
            // Historical data may have a creator missing from members because the
            // legacy removal endpoint did not protect creator membership.
            Array.filter<GroupFund>(groups, func(g) { g.creator == user or isMember(g.members, user) })
        };

        public func getProposal(proposalId : Nat) : ?GroupProposal {
            groupProposals.get(proposalId)
        };

        public func getGroupProposals(groupId : Nat) : [GroupProposal] {
            let proposals = Iter.toArray(groupProposals.vals());
            Array.filter<GroupProposal>(proposals, func(p) { p.groupId == groupId })
        };

        public func getAllProposals() : [GroupProposal] {
            Iter.toArray(groupProposals.vals())
        };

        // ========= AI Agent Fund Methods =========

        // Maximum penalty percentage applied when a proposal exceeds the budget cap.
        private let AI_SCORE_PENALTY_PCT : Nat = 50;
        // Maximum bonus percentage applied when a proposal is well within budget.
        private let AI_SCORE_BONUS_PCT : Nat = 10;

        // Serialise AI Agent Fund records for canister upgrade persistence.
        public func toStableAIAgentFunds() : [(Nat, AIAgentFundRecord)] {
            Iter.toArray(aiAgentFunds.entries())
        };

        // Assemble the external AIAgentFund view by pairing the record with the
        // live GroupFund so callers always see up-to-date member and balance data.
        private func toAIAgentFundView(record : AIAgentFundRecord) : ?AIAgentFund {
            switch (groupFunds.get(record.groupId)) {
                case null null;
                case (?gf) {
                    ?{
                        groupFund = gf;
                        agentConfig = record.agentConfig;
                        evaluations = record.evaluations;
                        lastRunAt = record.lastRunAt;
                    }
                };
            }
        };

        // Create an AI Agent Fund: creates a regular GroupFund and registers an
        // AI agent record keyed on the same group ID.
        public func createAIAgentFund(caller : Principal, name : Text, description : Text, isPublic : Bool, config : AIAgentConfig) : AIAgentFund {
            let groupFund = createGroupFund(caller, name, description, isPublic, #ICP);
            let record : AIAgentFundRecord = {
                groupId = groupFund.id;
                agentConfig = config;
                evaluations = [];
                lastRunAt = null;
            };
            aiAgentFunds.put(groupFund.id, record);
            {
                groupFund = groupFund;
                agentConfig = config;
                evaluations = [];
                lastRunAt = null;
            }
        };

        // Update the AI agent configuration for a fund (creator only).
        public func setAIAgentConfig(groupId : Nat, caller : Principal, config : AIAgentConfig) : Result.Result<(), Text> {
            switch (aiAgentFunds.get(groupId)) {
                case null { #err("AI Agent Fund not found") };
                case (?record) {
                    switch (groupFunds.get(groupId)) {
                        case null { #err("Underlying group not found") };
                        case (?gf) {
                            if (gf.creator != caller) {
                                return #err("Only fund creator can update AI agent configuration");
                            };
                            let updated : AIAgentFundRecord = {
                                record with agentConfig = config
                            };
                            aiAgentFunds.put(groupId, updated);
                            #ok();
                        };
                    };
                };
            };
        };

        // Deterministic AI scoring heuristic based on proposal parameters and fund config.
        private func computeAIScore(proposal : GroupProposal, config : AIAgentConfig, groupBalance : Nat) : Nat {
            // Base score from risk tolerance
            var score : Nat = config.riskTolerance;

            // Penalise or reward proposals based on how they compare to the budget cap.
            let maxAllowed : Nat = if (groupBalance > 0) {
                (groupBalance * config.maxAllocationPct) / 100
            } else { 0 };

            if (proposal.amount > 0 and maxAllowed > 0) {
                if (proposal.amount > maxAllowed) {
                    // Exceeds budget cap: apply a percentage penalty to the score.
                    // The penalty scales linearly with the excess as a fraction of the
                    // total requested amount, capped at AI_SCORE_PENALTY_PCT (50 %).
                    // Multiplication precedes division to preserve integer precision
                    // (Motoko Nat does not support fractional division).
                    let excess = Nat.sub(proposal.amount, maxAllowed);
                    let penaltyDenominator = proposal.amount * 100;
                    let penalty = if (penaltyDenominator > 0) {
                        (score * excess * AI_SCORE_PENALTY_PCT) / penaltyDenominator
                    } else {
                        0
                    };
                    if (penalty >= score) { score := 0 } else { score := Nat.sub(score, penalty) };
                } else {
                    // Within budget: apply a percentage bonus proportional to remaining
                    // headroom, capped at AI_SCORE_BONUS_PCT (10 %) of the current score.
                    // Multiplication precedes division to preserve integer precision.
                    let headroom = Nat.sub(maxAllowed, proposal.amount);
                    let bonusDenominator = maxAllowed * 100;
                    let bonus = if (bonusDenominator > 0) {
                        (score * headroom * AI_SCORE_BONUS_PCT) / bonusDenominator
                    } else {
                        0
                    };
                    score += bonus;
                    if (score > 100) { score := 100 };
                };
            };

            // Strategy-specific adjustment
            score := switch (config.strategy) {
                case (#conservative) { if (score > 60) 60 else score };
                case (#balanced)     { score };
                case (#aggressive)   { let s = score + 10; if (s > 100) 100 else s };
                case (#custom)       { score };
            };

            score
        };

        // Run AI evaluation on all active proposals for a given AI Agent Fund.
        public func evaluateProposals(groupId : Nat, caller : Principal) : Result.Result<[AIProposalEvaluation], Text> {
            switch (aiAgentFunds.get(groupId)) {
                case null { #err("AI Agent Fund not found") };
                case (?record) {
                    switch (groupFunds.get(groupId)) {
                        case null { #err("Underlying group not found") };
                        case (?gf) {
                            if (gf.creator != caller and memberVotingPower(gf.members, caller) == 0) {
                                return #err("Not authorised to run AI evaluation for this fund");
                            };
                            if (not record.agentConfig.enabled) {
                                return #err("AI agent is disabled for this fund");
                            };

                            let activeProposals = Array.filter<GroupProposal>(
                                getGroupProposals(groupId),
                                func(p) {
                                    switch (p.status) { case (#active) true; case _ false }
                                }
                            );

                            let now = Time.now();
                            let evalsBuffer = Buffer.Buffer<AIProposalEvaluation>(activeProposals.size());

                            for (proposal in activeProposals.vals()) {
                                let score = computeAIScore(proposal, record.agentConfig, gf.balance);
                                let recommendation = if (score >= record.agentConfig.autoApproveThreshold) {
                                    #approve
                                } else if (score < 30) {
                                    #reject
                                } else {
                                    #review
                                };

                                let reasoning = switch (recommendation) {
                                    case (#approve) { "Proposal meets AI scoring criteria and is within fund allocation limits." };
                                    case (#reject)  { "Proposal score is below acceptable threshold based on current strategy." };
                                    case (#review)  { "Proposal requires human review; AI score is inconclusive." };
                                };

                                let eval : AIProposalEvaluation = {
                                    proposalId = proposal.id;
                                    score = score;
                                    recommendation = recommendation;
                                    reasoning = reasoning;
                                    evaluatedAt = now;
                                };
                                evalsBuffer.add(eval);
                            };

                            let newEvals = Buffer.toArray(evalsBuffer);

                            // Merge: keep old evaluations for proposals not in this batch.
                            let existingFiltered = Array.filter<AIProposalEvaluation>(
                                record.evaluations,
                                func(e) {
                                    Array.find<AIProposalEvaluation>(newEvals, func(n) { n.proposalId == e.proposalId }) == null
                                }
                            );
                            let mergedEvals = Array.append(existingFiltered, newEvals);

                            let updatedRecord : AIAgentFundRecord = {
                                record with
                                evaluations = mergedEvals;
                                lastRunAt = ?now;
                            };
                            aiAgentFunds.put(groupId, updatedRecord);
                            #ok(newEvals);
                        };
                    };
                };
            };
        };

        // Get AI Agent Fund view (includes live GroupFund data).
        public func getAIAgentFund(groupId : Nat) : ?AIAgentFund {
            switch (aiAgentFunds.get(groupId)) {
                case null null;
                case (?record) toAIAgentFundView(record);
            }
        };

        // List all AI Agent Funds.
        public func getAllAIAgentFunds() : [AIAgentFund] {
            let buf = Buffer.Buffer<AIAgentFund>(aiAgentFunds.size());
            for (record in aiAgentFunds.vals()) {
                switch (toAIAgentFundView(record)) {
                    case (?v) buf.add(v);
                    case null {};
                };
            };
            Buffer.toArray(buf)
        };

        // Get AI Agent Funds where the caller is a member.
        public func getUserAIAgentFunds(user : Principal) : [AIAgentFund] {
            let buf = Buffer.Buffer<AIAgentFund>(0);
            for (record in aiAgentFunds.vals()) {
                switch (toAIAgentFundView(record)) {
                    case (?v) {
                        if (v.groupFund.creator == user or isMember(v.groupFund.members, user)) buf.add(v);
                    };
                    case null {};
                };
            };
            Buffer.toArray(buf)
        };

        // Get public AI Agent Funds.
        public func getPublicAIAgentFunds() : [AIAgentFund] {
            let buf = Buffer.Buffer<AIAgentFund>(0);
            for (record in aiAgentFunds.vals()) {
                switch (toAIAgentFundView(record)) {
                    case (?v) {
                        if (v.groupFund.isPublic) buf.add(v);
                    };
                    case null {};
                };
            };
            Buffer.toArray(buf)
        };

    };
};
