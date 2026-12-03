// Standalone demo agent (CLI): buys one API call through the 402 flow.
//
//   node agent/agent.mjs data-feed     # or: weather | premium-ads
//
// It talks to the demo server's paid API, signs the EIP-712 Spend
// authorization with AGENT_KEY, relays it gaslessly, verifies the
// on-chain receipt itself, and only then accepts the data. The refusal
// path (off-allowlist service, exhausted cap, revoked allowance) prints
// the vault's policy reason — that is the safety story in one command.
import { createPublicClient, http as viemHttp, defineChain, parseSignature, keccak256, toHex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { vaultAbi, spendTypes, spendDomain } from "../web/abi.mjs";

const SERVER = process.env.SERVER || "http://127.0.0.1:8787";
const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8555";
const CHAIN_ID = Number(process.env.CHAIN_ID || 31337);
const serviceKey = process.argv[2] || "data-feed";
if (!process.env.AGENT_KEY) { console.error("Set AGENT_KEY (testnet throwaway) first."); process.exit(1); }

const status = await (await fetch(`${SERVER}/status`)).json();
const svc = status.catalog[serviceKey];
if (!svc) { console.error(`Unknown service ${serviceKey}. Try: ${Object.keys(status.catalog).join(", ")}`); process.exit(1); }

const chain = defineChain({
  id: CHAIN_ID, name: "Aevum", nativeCurrency: { name: "tQDAY", symbol: "tQDAY", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
});
const client = createPublicClient({ chain, transport: viemHttp(RPC_URL) });
const agent = privateKeyToAccount(process.env.AGENT_KEY);
const read = (functionName, args) => client.readContract({ address: status.vault, abi: vaultAbi, functionName, args });

console.log(`1) GET /api/${serviceKey} ...`);
const first = await fetch(`${SERVER}/api/${serviceKey}`);
console.log(`   HTTP ${first.status}`, JSON.stringify(await first.json()));
if (first.status !== 402) process.exit(0);

const orderId = keccak256(toHex(`cli-${serviceKey}-${Date.now()}`));
const amount = BigInt(svc.price);
const [ok, reason] = await read("canSpend", [agent.address, svc.address, amount, orderId]);
console.log(`2) Vault policy check: ${ok ? "OK" : `REFUSED — ${reason}`}`);
if (!ok) { console.log("   No funds moved. The allowance did its job."); process.exit(0); }

const now = BigInt(Math.floor(Date.now() / 1000)) - 60n; // backdate: block time can lag wall clock
const sig = await agent.signTypedData({
  domain: spendDomain(CHAIN_ID, status.vault), types: spendTypes, primaryType: "Spend",
  message: { agent: agent.address, service: svc.address, amount, orderId, validAfter: now, validBefore: now + 3600n },
});
const { v, r, s } = parseSignature(sig);
console.log("3) Signed EIP-712 Spend authorization (agent pays no gas). Relaying...");
const relayRes = await fetch(`${SERVER}/relay`, {
  method: "POST", headers: { "Content-Type": "application/json" },
  body: JSON.stringify({
    agent: agent.address, service: svc.address, amount: amount.toString(), orderId,
    validAfter: now.toString(), validBefore: (now + 3600n).toString(), v: Number(v), r, s,
  }),
});
const relayed = await relayRes.json();
if (!relayRes.ok) { console.error("   Relay failed:", relayed); process.exit(1); }
console.log(`   Settled on-chain. Tx: ${relayed.hash}`);

const [paid, paidService, paidAmount] = await read("paymentOf", [agent.address, orderId]);
console.log(`4) Receipt check: paid=${paid} service=${paidService} amount=${paidAmount}`);
if (!paid || paidAmount !== amount) { console.error("   Receipt mismatch — refusing the data."); process.exit(1); }

const second = await fetch(`${SERVER}/api/${serviceKey}`, { headers: { "x-payment-order": orderId } });
console.log(`5) Retry with payment proof: HTTP ${second.status}`, JSON.stringify(await second.json()));
console.log("Done. Budget remaining today:", (await read("remainingToday", [agent.address])).toString(), "base units");
