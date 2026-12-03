# Deploy Agent Allowance to Aevum testnet (chain 44005)

Exact sequence used for the live deployment. All wallets are
testnet-only throwaways; the owner's main wallets are never used.

## Network facts (official starter-kit docs)

- Chain ID `44005`, RPC `https://rpc-test.qday.info` (HTTPS only)
- Explorer `https://explorer-test.qday.info` (contract verification
  not working yet — publish addresses + deployed commit instead)
- Gas token tQDAY (~1 gwei; 1 tQDAY covers hundreds of calls)
- tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483`, 6 decimals,
  EIP-712 domain name `tUSD8`, version `2`
- EVM **Shanghai**; legacy (type 0) transactions; `eth_getLogs` capped
  at 1,000 blocks per call

## 1. Faucet (Discord — recommended)

1. Join the QDay Discord, react ✅ in `#verify` for the Verified role.
2. In `#faucet`, run `/faucet` with the **deployer** address.
3. You receive **1 tQDAY + 5 tUSD8** (once per Discord account and
   once per address). The web faucet is not used: it requires an
   Ethereum mainnet balance.

## 2. Deploy the vault

```bash
cast wallet import aevum-deployer --interactive   # paste deployer key once
forge script script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
  --account aevum-deployer --legacy --broadcast
# Record: vault address, deploy block, tx hash.
```

## 3. Fund and configure (owner = deployer)

```bash
# Approve + deposit 2 tUSD8 (keep the rest of the faucet grant as buffer)
cast send $TUSD8 "approve(address,uint256)" $VAULT 2000000 --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
cast send $VAULT "deposit(uint256)" 2000000 --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
# Grant: $2 total, $0.50 per payment, $1 per day, expiry +7 days (unix)
cast send $VAULT "setAllowance(address,uint256,uint256,uint256,uint64)" $AGENT 2000000 500000 1000000 $EXPIRY --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
cast send $VAULT "setServiceAllowed(address,address,bool)" $AGENT $SVC_DATAFEED true --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
cast send $VAULT "setServiceAllowed(address,address,bool)" $AGENT $SVC_WEATHER true --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
# Gas for the relayer (agent needs none — it only signs)
cast send $RELAYER --value 0.2ether --account aevum-deployer --legacy --rpc-url https://rpc-test.qday.info
```

## 4. Run the demo server

```bash
# .env: RPC_URL=https://rpc-test.qday.info CHAIN_ID=44005 VAULT=... TOKEN=0x4565... DEPLOY_BLOCK=...
node agent/server.mjs
node agent/agent.mjs data-feed
node agent/agent.mjs premium-ads   # refusal scene
```

## 5. Record proof

Save into the README/submission: vault address + explorer link, the
exact deployed commit, and at least three transaction hashes (two
successful buys + the pause/revoke). Verify each hash on
`explorer-test.qday.info` before submitting.
