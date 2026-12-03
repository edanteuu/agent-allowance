#!/usr/bin/env bash
# Local end-to-end rehearsal: anvil (Shanghai) -> deploy -> demo server ->
# three agent purchases (two succeed, one is refused off-allowlist) ->
# owner pause refusal -> resume. Writes PROOF-LOCAL.log.
set -u
cd "$(dirname "$0")"
export PATH="$HOME/.foundry/bin:$PATH"
LOG=PROOF-LOCAL.log
: > "$LOG"
log() { echo "$@" | tee -a "$LOG"; }

OWNER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
AGENT_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
RELAYER_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a

anvil --hardfork shanghai --port 8555 --silent > /tmp/aevum-anvil.log 2>&1 &
ANVIL_PID=$!
sleep 2
cleanup() { kill $ANVIL_PID 2>/dev/null; kill ${SERVER_PID:-} 2>/dev/null; }
trap cleanup EXIT

log "== Deploy local (MockTUSD8 + AgentAllowance, Shanghai) =="
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8555 --private-key $OWNER_KEY --broadcast 2>&1 | tee -a "$LOG" | grep -E "MockTUSD8:|AgentAllowance:|Owner:|Agent:|service:" || true
TOKEN=$(grep -oE "MockTUSD8: 0x[0-9a-fA-F]{40}" "$LOG" | tail -1 | awk '{print $2}')
VAULT=$(grep -oE "AgentAllowance: 0x[0-9a-fA-F]{40}" "$LOG" | tail -1 | awk '{print $2}')
log "TOKEN=$TOKEN VAULT=$VAULT"
if [ -z "$VAULT" ]; then log "DEPLOY FAILED"; exit 1; fi

log "== Start demo server =="
RPC_URL=http://127.0.0.1:8555 CHAIN_ID=31337 VAULT=$VAULT TOKEN=$TOKEN \
AGENT_KEY=$AGENT_KEY RELAYER_KEY=$RELAYER_KEY DEMO_OWNER=1 OWNER_KEY=$OWNER_KEY \
node agent/server.mjs > /tmp/aevum-server.log 2>&1 &
SERVER_PID=$!
for i in $(seq 1 30); do
  CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8787/ 2>/dev/null || echo 000)
  if [ "$CODE" = "200" ]; then break; fi
  sleep 1
done
curl -s -o /dev/null -w "GET / -> HTTP %{http_code}\n" http://127.0.0.1:8787/ | tee -a "$LOG"
curl -s http://127.0.0.1:8787/status | python3 -m json.tool | head -n 40 | tee -a "$LOG"

log "== Buy 1: data-feed (expect success) =="
curl -s -X POST http://127.0.0.1:8787/agent/buy -H 'Content-Type: application/json' -d '{"service":"data-feed"}' | python3 -m json.tool | tee -a "$LOG"
log "== Buy 2: weather (expect success) =="
curl -s -X POST http://127.0.0.1:8787/agent/buy -H 'Content-Type: application/json' -d '{"service":"weather"}' | python3 -m json.tool | tee -a "$LOG"
log "== Buy 3: premium-ads off-allowlist (expect refusal, no funds move) =="
curl -s -X POST http://127.0.0.1:8787/agent/buy -H 'Content-Type: application/json' -d '{"service":"premium-ads"}' | python3 -m json.tool | tee -a "$LOG"
log "== CLI agent: data-feed =="
AGENT_KEY=$AGENT_KEY node agent/agent.mjs data-feed 2>&1 | tee -a "$LOG"
log "== Owner pause -> buy refused -> resume =="
curl -s -X POST http://127.0.0.1:8787/owner/pause -H 'Content-Type: application/json' -d '{}' | tee -a "$LOG"; echo | tee -a "$LOG"
curl -s -X POST http://127.0.0.1:8787/agent/buy -H 'Content-Type: application/json' -d '{"service":"data-feed"}' | python3 -c "import json,sys; d=json.load(sys.stdin); print('ok:',d.get('ok'),'reason:',d.get('reason'))" | tee -a "$LOG"
curl -s -X POST http://127.0.0.1:8787/owner/resume -H 'Content-Type: application/json' -d '{}' | tee -a "$LOG"; echo | tee -a "$LOG"
log "== Final status (receipts) =="
curl -s http://127.0.0.1:8787/status | python3 -c "
import json,sys
d=json.load(sys.stdin)
print('vaultBalance:', d['vaultBalance'], 'remainingTotal:', d['remainingTotal'], 'remainingToday:', d['remainingToday'])
for r in d['receipts']: print('RECEIPT', r['txHash'], 'amount', r['amount'], 'service', r['service'], 'block', r['blockNumber'])
" | tee -a "$LOG"
log "== On-chain receipt check via cast =="
cast call $VAULT "vaultBalance()(uint256)" --rpc-url http://127.0.0.1:8555 | tee -a "$LOG"
log "LOCAL DEMO DONE"
