# Defunds

A decentralized charity fund platform built on the Internet Computer blockchain that brings transparency and community governance to charitable giving.

## Frontend development and deployment

The frontend source and the Vercel and ICP asset builds live in [bytesun/defunds_ui](https://github.com/bytesun/defunds_ui). Deploy the existing frontend canister from that repository using its deployment instructions. This repository deploys the backend canisters.

Backend integration tests use a pinned checkout of the UI. Run `git submodule update --init` before installing workspace dependencies or running UI integration tests. Make UI changes in the standalone repository and update the submodule reference when testing a new revision.

## Key Features

- **Multi-Currency Support**
  - Accept donations in multiple cryptocurrencies including ICP, ckBTC, ckETH, and USDC
  - Automatic currency conversion and tracking
  - Integrated with ICRC token standards

- **Transparent Donation Tracking**
  - Complete transaction history for all donations
  - Real-time balance updates
  - Public record of fund allocation

- **Community Governance**
  - Democratic voting system for fund allocation
  - Voting power based on donation history
  - Community-driven grant proposals and decisions

- **Grant Management**
  - Submit and review grant proposals
  - Track grant status and implementation
  - Multi-stage approval process

- **Secure Authentication**
  - Internet Identity integration
  - Secure wallet connections
  - Principal-based account management

## Technical Stack

- Frontend: SvelteKit
- Backend: Internet Computer (Motoko)
- Authentication: Internet Identity
- Token Standards: ICRC-1, ICRC-2


export DFX_WARNING=-mainnet_plaintext_identity
dfx canister --ic install backend --mode upgrade --wasm-memory-persistence keep
dfx canister --ic install governance --mode upgrade --wasm-memory-persistence keep
dfx canister --ic install personal_loan --mode upgrade --wasm-memory-persistence keep