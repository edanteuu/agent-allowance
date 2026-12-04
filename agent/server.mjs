// Agent Allowance demo server: paid APIs (HTTP 402) + gasless relayer +
// demo agent, in one dependency-light Node process.
//
//   node agent/server.mjs
//
// Environment (see .env.example):
//   RPC_URL, CHAIN_ID, VAULT, TOKEN, DEPLOY_BLOCK, EXPLORER
//   AGENT_KEY    demo agent signing key (testnet throwaway)
//   RELAYER_KEY  pays gas for spendWithAuthorization (testnet throwaway)
//   SERVICE_DATAFEED / SERVICE_WEATHER / SERVICE_OFFLIST  payee addresses
//   DEMO_OWNER=1 enables /owner/* demo actions (local rehearsal only)
//
// Relayer rails (mirroring the official starter kit): only
// spendWithAuthorization on our vault, only catalog prices, simulate
// before sending, skip already-paid orders, 1-hour signature window,
// per-IP rate limit, daily relay cap, anvil's public keys refused on
// chain 44005, legacy (type 0) transactions.
import http from "node:http";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import {
  createPublicClient, createWalletClient, http as viemHttp, defineChain,
  parseSignature, keccak256, toHex, formatUnits,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { vaultAbi, tokenAbi, spendTypes, spendDomain } from "../web/abi.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const webDir = path.join(here, "..", "web");

const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8555";
const CHAIN_ID = Number(process.env.CHAIN_ID || 31337);
const VAULT = process.env.VAULT;
const TOKEN = process.env.TOKEN;
const DEPLOY_BLOCK = BigInt(process.env.DEPLOY_BLOCK || 0);
const EXPLORER = process.env.EXPLORER || "https://explorer-test.qday.info";
const PORT = Number(process.env.PORT || 8787);
if (!VAULT || !TOKEN || !process.env.AGENT_KEY || !process.env.RELAYER_KEY) {
  console.error("Missing VAULT / TOKEN / AGENT_KEY / RELAYER_KEY — copy .env.example to .env first.");
  process.exit(1);
}

const chain = defineChain({
  id: CHAIN_ID, name: CHAIN_ID === 44005 ? "QDay Aevum Testnet" : "Local Aevum (anvil)",
  nativeCurrency: { name: "tQDAY", symbol: "tQDAY", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
});
const publicClient = createPublicClient({ chain, transport: viemHttp(RPC_URL) });
const agentAccount = privateKeyToAccount(process.env.AGENT_KEY);
const relayerAccount = privateKeyToAccount(process.env.RELAYER_KEY);
const relayer = createWalletClient({ account: relayerAccount, chain, transport: viemHttp(RPC_URL) });
const ownerAccount = process.env.DEMO_OWNER === "1" && process.env.OWNER_KEY
  ? privateKeyToAccount(process.env.OWNER_KEY) : null;
const ownerWallet = ownerAccount
  ? createWalletClient({ account: ownerAccount, chain, transport: viemHttp(RPC_URL) }) : null;

const ANVIL_KEYS = new Set([
  "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
  "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d",
  "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a",
]);
if (CHAIN_ID === 44005 && (ANVIL_KEYS.has(process.env.RELAYER_KEY.toLowerCase()) || ANVIL_KEYS.has(process.env.AGENT_KEY.toLowerCase()))) {
  console.error("Refusing anvil's public keys on Aevum testnet. Generate fresh test wallets.");
  process.exit(1);
}

const PRICE = 100_000n; // 0.10 tUSD8 per API call
const SERVICES = {
  "data-feed": { address: process.env.SERVICE_DATAFEED || "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC", price: PRICE, label: "Market Data Feed" },
  "weather": { address: process.env.SERVICE_WEATHER || "0x90F79bf6EB2c4f870365E785982E1f101E93b906", price: PRICE, label: "Weather API" },
  "premium-ads": { address: process.env.SERVICE_OFFLIST || "0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65", price: PRICE, label: "Premium Ads (not allowlisted)" },
};

const read = (functionName, args = []) =>
  publicClient.readContract({ address: VAULT, abi: vaultAbi, functionName, args });

let relayCountToday = 0;
let relayDay = new Date().toISOString().slice(0, 10);
const ipHits = new Map();
function rateLimited(ip) {
  const now = Date.now();
  const hits = (ipHits.get(ip) || []).filter((t) => now - t < 60_000);
  hits.push(now);
  ipHits.set(ip, hits);
  return hits.length > 30;
}

let receiptsCache = null; // { scannedTo: number, receipts: [] } — incremental, warm-instance cache
async function getReceipts() {
  // Aevum caps eth_getLogs at 1,000 blocks: read in chunks from deploy.
  // Chunks run in parallel batches and results are cached per warm
  // instance; later calls only scan blocks newer than the last scan.
  const latest = Number(await publicClient.getBlockNumber());
  if (!receiptsCache) receiptsCache = { scannedTo: Number(DEPLOY_BLOCK) - 1, receipts: [] };
  const from0 = receiptsCache.scannedTo + 1;
  if (from0 <= latest) {
    const ranges = [];
    for (let from = from0; from <= latest; from += 1000) {
      ranges.push([from, Math.min(from + 999, latest)]);
    }
    const BATCH = 25;
    for (let i = 0; i < ranges.length; i += BATCH) {
      const batch = ranges.slice(i, i + BATCH);
      const results = await Promise.all(batch.map((range) => publicClient.getContractEvents({
        address: VAULT, abi: vaultAbi, eventName: "Receipt",
        fromBlock: BigInt(range[0]), toBlock: BigInt(range[1]),
      })));
      for (const logs of results) {
        for (const log of logs) {
          receiptsCache.receipts.push({
            orderId: log.args.orderId, agent: log.args.agent, service: log.args.service,
            amount: log.args.amount.toString(), spentTotal: log.args.spentTotal.toString(),
            spentToday: log.args.spentToday.toString(), timestamp: Number(log.args.timestamp),
            txHash: log.transactionHash, blockNumber: log.blockNumber.toString(),
          });
        }
      }
    }
    receiptsCache.scannedTo = latest;
  }
  return receiptsCache.receipts.slice().reverse();
}

async function status() {
  const [allowance, remainingTotal, remainingToday, services, balance, receipts] = await Promise.all([
    read("getAllowance", [agentAccount.address]),
    read("remainingTotal", [agentAccount.address]),
    read("remainingToday", [agentAccount.address]),
    read("servicesOf", [agentAccount.address]),
    read("vaultBalance"),
    getReceipts().catch(() => []),
  ]);
  const ser = (x) => (typeof x === "bigint" ? x.toString() : x);
  const catalog = Object.fromEntries(
    Object.entries(SERVICES).map(([k, v]) => [k, { address: v.address, price: v.price.toString(), label: v.label }]),
  );
  return {
    chainId: CHAIN_ID, vault: VAULT, token: TOKEN, explorer: EXPLORER,
    agent: agentAccount.address, vaultBalance: balance.toString(),
    allowance: Object.fromEntries(Object.entries(allowance).map(([k, v]) => [k, ser(v)])),
    remainingTotal: remainingTotal.toString(), remainingToday: remainingToday.toString(),
    services, catalog, receipts,
  };
}

async function relaySpend({ agent, service, amount, orderId, validAfter, validBefore, v, r, s }) {
  const today = new Date().toISOString().slice(0, 10);
  if (today !== relayDay) { relayDay = today; relayCountToday = 0; }
  if (relayCountToday >= 100) throw new Error("relayer daily cap reached");
  const catalog = Object.values(SERVICES).find((x) => x.address.toLowerCase() === String(service).toLowerCase());
  if (!catalog) throw new Error("relayer only pays catalog services");
  if (BigInt(amount) !== catalog.price) throw new Error("relayer only pays the catalog price");
  if (BigInt(validBefore) - BigInt(validAfter) > 3600n) throw new Error("signature window over 1 hour");
  const [paid] = await read("paymentOf", [agent, orderId]);
  if (paid) throw new Error("order already paid");
  const args = [agent, service, BigInt(amount), orderId, BigInt(validAfter), BigInt(validBefore), Number(v), r, s];
  await publicClient.simulateContract({
    address: VAULT, abi: vaultAbi, functionName: "spendWithAuthorization", args, account: relayerAccount,
  });
  const hash = await relayer.writeContract({
    address: VAULT, abi: vaultAbi, functionName: "spendWithAuthorization", args, type: "legacy",
  });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  relayCountToday += 1;
  return { hash, blockNumber: receipt.blockNumber.toString(), status: receipt.status };
}

async function agentBuy(serviceKey) {
  const svc = SERVICES[serviceKey];
  if (!svc) throw new Error(`unknown service ${serviceKey}`);
  const steps = [];
  const orderId = keccak256(toHex(`order-${serviceKey}-${Date.now()}-${Math.random()}`));
  steps.push(`Agent requests ${svc.label}; API answers HTTP 402 Payment Required ($0.10 tUSD8).`);
  const [ok, reason] = await read("canSpend", [agentAccount.address, svc.address, svc.price, orderId]);
  if (!ok) {
    steps.push(`Policy check refuses before any funds move: ${reason}.`);
    // Prove it on-chain: simulating the signed spend reverts with the policy error.
    let revert = null;
    try {
      const now = BigInt(Math.floor(Date.now() / 1000)) - 60n; // backdate: block time can lag wall clock
      const sig = await agentAccount.signTypedData({
        domain: spendDomain(CHAIN_ID, VAULT), types: spendTypes, primaryType: "Spend",
        message: { agent: agentAccount.address, service: svc.address, amount: svc.price, orderId, validAfter: now, validBefore: now + 3600n },
      });
      const { v, r, s } = parseSignature(sig);
      await publicClient.simulateContract({
        address: VAULT, abi: vaultAbi, functionName: "spendWithAuthorization",
        args: [agentAccount.address, svc.address, svc.price, orderId, now, now + 3600n, Number(v), r, s],
        account: relayerAccount,
      });
    } catch (e) { revert = String(e.shortMessage || e.message).slice(0, 300); }
    return { ok: false, reason, revert, orderId, steps };
  }
  const now = BigInt(Math.floor(Date.now() / 1000)) - 60n; // backdate: block time can lag wall clock
  const validAfter = now, validBefore = now + 3600n;
  const sig = await agentAccount.signTypedData({
    domain: spendDomain(CHAIN_ID, VAULT), types: spendTypes, primaryType: "Spend",
    message: { agent: agentAccount.address, service: svc.address, amount: svc.price, orderId, validAfter, validBefore },
  });
  steps.push("Agent signs an EIP-712 Spend authorization off-chain (no gas needed).");
  const { v, r, s } = parseSignature(sig);
  const relayed = await relaySpend({
    agent: agentAccount.address, service: svc.address, amount: svc.price.toString(),
    orderId, validAfter: validAfter.toString(), validBefore: validBefore.toString(), v: Number(v), r, s,
  });
  steps.push(`Relayer submits spendWithAuthorization; vault enforces caps + allowlist and pays the service. Tx ${relayed.hash}`);
  const [paid, paidService, paidAmount] = await read("paymentOf", [agentAccount.address, orderId]);
  const verified = paid && paidService.toLowerCase() === svc.address.toLowerCase() && paidAmount === svc.price;
  steps.push(verified
    ? "Service verifies the on-chain receipt (exact amount) and delivers the data."
    : "Receipt verification failed.");
  const data = serviceKey === "weather"
    ? { city: "Bandung", tempC: 27, condition: "partly cloudy" }
    : { pair: "USD8/USD", price: "1.0000", note: "demo data delivered after payment" };
  return { ok: verified, orderId, txHash: relayed.hash, blockNumber: relayed.blockNumber, data, steps };
}

function send(res, code, body, type = "application/json") {
  const payload = type === "application/json"
    ? JSON.stringify(body, (k, v) => (typeof v === "bigint" ? v.toString() : v))
    : body;
  if (res.headersSent) return;
  res.writeHead(code, { "Content-Type": type, "Access-Control-Allow-Origin": "*" });
  res.end(payload);
}

export async function handleRequest(req, res) {
  try {
    const url = new URL(req.url, `http://${req.headers.host}`);
    if (req.method === "GET" && (url.pathname === "/" || url.pathname === "/index.html")) {
      return send(res, 200, await readFile(path.join(webDir, "index.html"), "utf8"), "text/html");
    }
    if (req.method === "GET" && url.pathname === "/abi.mjs") {
      return send(res, 200, await readFile(path.join(webDir, "abi.mjs"), "utf8"), "text/javascript");
    }
    if (req.method === "GET" && url.pathname === "/status") return send(res, 200, await status());
    if (req.method === "GET" && url.pathname.startsWith("/api/")) {
      const key = url.pathname.slice(5);
      const svc = SERVICES[key];
      if (!svc) return send(res, 404, { error: "unknown service" });
      const orderId = req.headers["x-payment-order"];
      if (orderId) {
        const [paid, paidService, paidAmount] = await read("paymentOf", [agentAccount.address, orderId]);
        if (paid && paidService.toLowerCase() === svc.address.toLowerCase() && paidAmount === svc.price) {
          return send(res, 200, { service: key, data: "paid content", orderId });
        }
      }
      return send(res, 402, {
        error: "payment required", service: svc.address, amount: svc.price.toString(),
        amountFormatted: formatUnits(svc.price, 6), vault: VAULT, chainId: CHAIN_ID,
        hint: "Sign a Spend authorization and relay it, then retry with header x-payment-order.",
      });
    }
    if (req.method === "POST" && url.pathname === "/agent/buy") {
      if (rateLimited(req.socket.remoteAddress || "?")) return send(res, 429, { error: "rate limited" });
      const body = JSON.parse(await readBody(req) || "{}");
      return send(res, 200, await agentBuy(body.service || "data-feed"));
    }
    if (req.method === "POST" && url.pathname === "/relay") {
      if (rateLimited(req.socket.remoteAddress || "?")) return send(res, 429, { error: "rate limited" });
      const body = JSON.parse(await readBody(req) || "{}");
      return send(res, 200, await relaySpend(body));
    }
    if (req.method === "POST" && url.pathname.startsWith("/owner/")) {
      if (!ownerWallet) return send(res, 403, { error: "demo owner actions disabled (set DEMO_OWNER=1 locally; live owners use their wallet)" });
      const action = url.pathname.slice(7);
      const body = JSON.parse(await readBody(req) || "{}");
      let hash;
      if (action === "pause") hash = await ownerWallet.writeContract({ address: VAULT, abi: vaultAbi, functionName: "setPaused", args: [agentAccount.address, true], type: "legacy" });
      else if (action === "resume") hash = await ownerWallet.writeContract({ address: VAULT, abi: vaultAbi, functionName: "setPaused", args: [agentAccount.address, false], type: "legacy" });
      else if (action === "revoke") hash = await ownerWallet.writeContract({ address: VAULT, abi: vaultAbi, functionName: "revoke", args: [agentAccount.address], type: "legacy" });
      else if (action === "grant") hash = await ownerWallet.writeContract({
        address: VAULT, abi: vaultAbi, functionName: "setAllowance",
        args: [agentAccount.address, BigInt(body.totalCap || 2_000_000), BigInt(body.perTxCap || 500_000), BigInt(body.dailyCap || 1_000_000), BigInt(Math.floor(Date.now() / 1000) + 86400)], type: "legacy",
      });
      else return send(res, 404, { error: "unknown owner action" });
      await publicClient.waitForTransactionReceipt({ hash });
      return send(res, 200, { ok: true, action, txHash: hash });
    }
    return send(res, 404, { error: "not found" });
  } catch (e) {
    return send(res, 500, { error: String(e.shortMessage || e.message || e).slice(0, 500) });
  }
}

function readBody(req) {
  return new Promise((resolve) => {
    let data = "";
    req.on("data", (c) => { data += c; });
    req.on("end", () => resolve(data));
  });
}

// Listen only when run directly (npm run demo / Docker / Render). On Vercel,
// api/index.mjs imports handleRequest instead.
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  http.createServer(handleRequest).listen(PORT, () => {
    console.log(`Agent Allowance demo on http://127.0.0.1:${PORT} (chain ${CHAIN_ID}, vault ${VAULT})`);
    console.log(`Agent ${agentAccount.address} · Relayer ${relayerAccount.address}`);
  });
}
