# Agent Allowance — capped spending for AI agents on Aevum

**Give your AI agent spending money — not the keys to the vault.**

Agent Allowance is a stablecoin payment flow for the Aevum Builder
Challenge #1 (QDay), built on Aevum testnet (chain 44005) with tUSD8.
A human owner funds a vault and grants an AI agent a bounded allowance —
a total cap, a per-payment cap, a daily cap, an expiry, and an allowlist
of services the agent may pay. The agent then pays per request,
gaslessly, and every payment leaves a verifiable on-chain receipt.
Anything outside the policy is refused by the contract itself, before
any funds move.

Track: **Native AI Assistants** (with Decentralized Payments mechanics).

**Live demo:** https://agent-allowance-demo.vercel.app — open it, watch
the agent hit a 402, sign, settle on Aevum testnet, and leave a receipt.
Vault: `0x4c32f91960bc22f89a9aaaa881358fbe7c8ccb65` (chain 44005).

## The problem in 30 seconds

Agents can already pay: x402-style 402 flows and EIP-3009 signatures let
software settle stablecoin payments without a human in the loop. What
they cannot do safely is hold money. Hand an agent a funded wallet and
one prompt injection, one bug, or one compromised key can drain it.
Hand it nothing and it cannot buy the data, compute, or API calls it
needs. The missing primitive is the one every parent already knows:
**an allowance** — a small, revocable, auditable budget with hard
limits enforced by code, not by trusting the agent.

Agent Allowance is that primitive for Aevum: scoped sessions, budgets
and expiry enforced in-contract (exactly what the challenge defines as
technical quality), with receipts anyone can verify.

## Demo flow (what the video shows)

1. The owner funds the vault with tUSD8 and grants the agent **$2 total,
   $0.50 per payment, $1 per day, 24-hour expiry**, allowlisting two
   services (Market Data Feed, Weather API).
2. The agent requests market data. The API answers **HTTP 402 Payment
   Required** ($0.10). The agent signs an EIP-712 `Spend` authorization
   off-chain — no gas tokens needed — and a relayer submits it. The
   vault checks every policy rule, pays the service, and writes a
   receipt. The service verifies the receipt's **exact amount** on-chain
   and delivers the data.
3. The agent buys weather the same way. Two receipts appear in the
   dashboard with explorer links.
4. The agent tries **Premium Ads**, a service that is not allowlisted.
   The vault refuses: `ServiceNotAllowed`. No funds move. The refusal
   *is* the product working.
5. The owner pauses the allowance; the next purchase is refused with
   "allowance paused by owner". The owner resumes (or revokes) in one
   transaction. The agent never held admin rights at any point.

## Architecture

```
 Owner (human wallet)                Agent (signing key only, no gas)
   | deposit tUSD8 (approve/permit)    | 1. GET /api/data-feed
   | setAllowance(caps, expiry)        |<-- 402 {price, vault, chainId}
   | setServiceAllowed(...)            | 2. sign EIP-712 Spend(...)
   v                                   v
 +-------------------+        +----------------------+
 |  AgentAllowance   |<-------|  Relayer (rails:     |
 |  vault (44005)    |  3.    |  catalog prices only,|
 |  - caps + expiry  | spend- |  simulate, rate-     |
 |  - allowlist      | With-  |  limit, 1h window)   |
 |  - pause / revoke | Auth.  +----------------------+
 |  - receipts       |
 +---------+---------+        Paid APIs (402 + receipt check)
           | 4. tUSD8 transfer        ^ 5. paymentOf(agent, orderId)
           v                          |    exact-amount verification
      Service payee ------------------+
```

- **`src/AgentAllowance.sol`** — the vault and policy engine. One
  contract, no proxies, no admin backdoors beyond the owner role.
  - `deposit` / `depositWithPermit` (EIP-2612) / `withdraw`
  - `setAllowance` (caps must satisfy `0 < perTx ≤ daily ≤ total`;
    re-capping preserves spent counters), `setServiceAllowed`,
    `setPaused`, `revoke`
  - `spend` (agent pays gas) and `spendWithAuthorization` (gasless:
    EIP-712 signature, anyone may relay). Signatures bind agent,
    service, exact amount, one `orderId`, and a validity window of at
    most one day; replay is impossible because each `(agent, orderId)`
    can be spent once.
  - `paymentOf(agent, orderId)` returns the stored receipt (service,
    exact amount, timestamp); `canSpend(...)` explains a refusal in
    plain words before submission; `Receipt` events form the audit
    trail.
- **`agent/server.mjs`** — demo server: two paid APIs behind HTTP 402,
  the gasless relayer with starter-kit-style rails (catalog prices
  only, simulate-before-send, skip already-paid, per-IP rate limit,
  daily cap, anvil keys refused on chain 44005, legacy transactions),
  and the demo-agent endpoint the dashboard calls.
- **`agent/agent.mjs`** — standalone CLI agent that runs the full 402
  flow itself: request → policy check → sign → relay → verify receipt
  → accept data only on an exact-amount match.
- **`web/index.html`** — one-page dashboard: live budget bars, expiry,
  allowlist, one-click demo purchases (including the off-allowlist
  refusal scene), owner controls, and the on-chain receipt table. No
  login needed to watch the agent spend.

### Safety model

- **Least privilege by construction.** The agent can only pay
  allowlisted services, never above any cap, never after expiry, never
  while paused or revoked. Every check is in the contract — a
  compromised server cannot widen the budget.
- **Exact-amount binding.** The classic checkout hole — paying 1 wei
  to mark an order "paid" — does not exist here: the signed
  authorization names the exact amount, the receipt stores it, and
  services compare it before delivering.
- **Signature hygiene.** EIP-712 typed data (domain `AgentAllowance`
  v1, chain-bound), low-s malleability check, ≤1-day validity window,
  single-use order IDs.
- **Owner kill-switches.** Pause, revoke, re-cap and withdraw are one
  transaction each. Receipts remain verifiable after revocation.
- **Relayer rails.** The relayer can only submit catalog-priced spends
  to this vault; it cannot redirect funds because the signature binds
  the payee.

### Honest limits

- Account abstraction and tUSD8 paymasters are not officially
  supported on Aevum testnet for this challenge, so budgets, sessions
  and expiry live in this contract and gas is abstracted with a
  relayer instead of a paymaster.
- QDay's ERC-8004 registry is still in internal testing, so the
  agent/service mapping is kept in this contract rather than claimed
  from a registry that is not open yet.
- Explorer contract verification is not working on Aevum testnet yet;
  per the official guidance, this README carries the deployed
  addresses and the exact deployed commit instead.
- The demo APIs serve demo data. The payment, policy and receipt
  layers they exercise are the real product surface.

## Run it

Requirements: Node 22+, Foundry. Aevum is a **Shanghai** EVM —
`foundry.toml` pins `evm_version = "shanghai"`; keep it that way.

### Tests (no network)

```bash
forge test
```

21 tests, all passing, including a fuzz test that a spend can never
exceed the caps and executable versions of every refusal in the demo
(over per-tx/daily/total cap, off-allowlist, expired, paused, revoked,
replayed order, forged/tampered/expired signatures).

### Local demo (anvil, Shanghai)

```bash
anvil --hardfork shanghai --port 8555
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8555 \
  --private-key <anvil-owner-key> --broadcast
cp .env.example .env   # fill VAULT / TOKEN from the deploy output
node agent/server.mjs  # http://127.0.0.1:8787
node agent/agent.mjs data-feed
node agent/agent.mjs premium-ads   # watch the refusal
```

Or run the whole rehearsal (deploy → buys → refusal → pause/resume)
with `./run-local-demo.sh`.

### Aevum testnet (chain 44005)

1. Claim the Discord faucet (1 tQDAY + 5 tUSD8, once per Discord
   account and address) to a fresh testnet-only deployer wallet.
2. Deploy with a Foundry keystore account and legacy transactions:

```bash
cast wallet import aevum-deployer --interactive
forge script script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
  --account aevum-deployer --legacy --broadcast
```

3. Fund the vault, grant the allowance, allowlist the services (see
   `docs/DEPLOY-AEVUM.md` for the exact sequence), set the server env
   (`CHAIN_ID=44005`, real tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483`),
   and start `node agent/server.mjs`. Receipt reads chunk `eth_getLogs`
   at 1,000 blocks per the network limit.

## On-chain evidence

Local rehearsal (anvil, Shanghai hardfork — same bytecode and flows as
the testnet deployment):

| Flow | Result |
| --- | --- |
| Buy market data ($0.10, gasless) | settled, receipt stored |
| Buy weather ($0.10, gasless) | settled, receipt stored |
| CLI agent buy ($0.10) | settled, receipt verified by agent |
| Buy Premium Ads (off-allowlist) | refused: `ServiceNotAllowed (0x362b1124)`, no funds moved |
| Owner pause → buy | refused: "allowance paused by owner" |
| Balances after rehearsal | vault 4.70 of 5.00 tUSD8; remaining total 1.70, today 0.70 — reconciles exactly |

Live on Aevum testnet (chain 44005), deployed 2 Dec 2026:

- Vault: [`0x4c32f91960bc22f89a9aaaa881358fbe7c8ccb65`](https://explorer-test.qday.info/address/0x4c32f91960bc22f89a9aaaa881358fbe7c8ccb65)
  (deploy block 4680609; runtime code keccak256
  `0xedb5c6e40372aa126b2e10ef0c03f36ba99f5ef6c58f692782737392ce4249cd`,
  matching this repo's artifact with constructor immutables filled in;
  explorer contract verification is unavailable, so the address + code
  hash + deployed commit are the verification path, per official docs)
- Deployed commit: [`596875e7`](https://github.com/edanteuu/agent-allowance/commit/596875e7d01e87efa8976d64f5d9180256e1b556)
  — the tree at this commit is exactly the deployed `src/` (this line
  was added in the following commit, which changes only this README).
- Grant: **4 tUSD8 total / 0.5 per payment / 1 per day, expiring
  20 Dec 2026 07:00 WIB** (unix 1797724800); allowlisted: Market Data
  Feed, Weather API. The grant was extended on 2 Dec 2026 from the
  initial 2 tUSD8 / 9 Dec expiry so the public demo stays live through
  the 11 Dec submission deadline, 12–14 Dec judging, and 15 Dec Demo
  Day. Re-capping preserves spent counters — the 0.20 tUSD8 already
  spent in the live demo still counts against the new total cap.

| Flow | Result | Transaction |
| --- | --- | --- |
| Deploy vault | live | [`0x12341c0c…cdf5c8`](https://explorer-test.qday.info/tx/0x12341c0c00f194b8975eafc2ae8cce90acce661da0a57b0badb0f760c3cdf5c8) |
| Fund vault (deposit 2 tUSD8) | settled | [`0x93015978…88642`](https://explorer-test.qday.info/tx/0x930159787a3e8377849653c41ad3911486b4d59aa2c1b86a862647c7f3388642) |
| Buy market data ($0.10, gasless) | settled, receipt stored | [`0xc3d17424…39852d`](https://explorer-test.qday.info/tx/0xc3d174240c5d0c68541bdc47a8e2c299f36476a179f15ab50de8260b4d39852d) |
| Buy weather ($0.10, gasless) | settled, receipt stored | [`0x7130ae95…58944`](https://explorer-test.qday.info/tx/0x7130ae95f6acfc15d1a430580258d64d0ab933e26b2b463dfe774c177fb58944) |
| Buy Premium Ads (off-allowlist) | refused on-chain: `ServiceNotAllowed (0x362b1124)`, receipt status 0, no funds moved | [`0xa78b56a5…a252`](https://explorer-test.qday.info/tx/0xa78b56a5db655abece1773086a48552f00fc30e715cc31e9616acf71ac59a252) |
| Owner pause → buy | refused: "allowance paused by owner" | pause [`0x1b33a600…966b`](https://explorer-test.qday.info/tx/0x1b33a60045fcdf672d7649c804ee4138f16a7579a2f184b2412a2873aabf966b) |
| Balances after live demo | vault 1.80 of 2.00 tUSD8; remaining total 1.80, today 0.80; services paid 0.10 each; agent holds 0 tQDAY — reconciles exactly | — |
| Fund vault again (deposit 2 tUSD8, 2 Dec fixup) | settled; vault 3.80 tUSD8 | [`0x349654f4…0c313`](https://explorer-test.qday.info/tx/0x349654f414fc0b97aa4b98d036d2ec73bb16fdee1cdba1f3a84f32a05860c313) |
| Extend grant to 4 tUSD8, expiry 20 Dec 2026 | settled; spent counters preserved (0.20 spent stays spent); remaining total 3.80, today 0.80; `canSpend` data-feed = ok, off-allowlist still refused | [`0x513d80c8…baa6`](https://explorer-test.qday.info/tx/0x513d80c8b5ea9722a91738299473f01aad6186a16619e561d1453e825d8abaa6) |

## Roadmap to mainnet

- ERC-4337 session keys once QDay's account abstraction lands: the
  allowance policy maps 1:1 onto scoped session permissions.
- ERC-8004 agent identities for service discovery instead of a local
  allowlist registry.
- Recurring allowances (weekly budgets with automatic reset windows),
  multi-agent budgets under one owner, and spending reports exported
  for accounting.
- A merchant SDK: "accept agent payments with a budget check" in
  three lines, settling in USD8 on mainnet.

## Credits and license

Original code for this challenge. Design patterns follow the official
Aevum Starter Kit (MIT, PQA Labs) guidance — Shanghai pinning, legacy
transactions, chunked log reads, relayer rails, and the
`receiveWithAuthorization` lesson that amounts must always be compared
exactly. The vault, policy engine, agent, relayer and dashboard were
written for this submission; `MockTUSD8` is a test-only stand-in that
mirrors tUSD8's EIP-2612/EIP-3009 surface.

MIT — see `LICENSE`.
