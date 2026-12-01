#!/usr/bin/env bash
# AgentMeter - one-command demo against the REAL tUSD8 (bash; see scripts/demo.ps1 for Windows).
#
#   PK=0x<private key funded with tQDAY and tUSD8 on Aevum testnet> bash scripts/demo.sh
#
# Runs a local anvil fork of Aevum testnet (same chain id, same tUSD8 bytecode), deploys
# Meter against the canonical token, starts the metered API and pays it from a tab.
# No funded account? Use scripts/demo-local.sh - it needs nothing but foundry and node.
set -euo pipefail

if [[ -z "${PK:-}" ]]; then
  echo 'Set PK to a private key funded with tQDAY and tUSD8 on Aevum testnet.'
  echo 'No funded key? Run scripts/demo-local.sh - it needs nothing but foundry and node.'
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RPC="http://127.0.0.1:8546"
PORT="${PORT:-8402}"
TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483

cleanup() {
  [[ -n "${API_PID:-}" ]] && kill "$API_PID" 2>/dev/null || true
  [[ -n "${ANVIL_PID:-}" ]] && kill "$ANVIL_PID" 2>/dev/null || true
  echo
  echo 'done - anvil and the API have been stopped.'
}
trap cleanup EXIT

echo '== 1/5 starting anvil (fork of Aevum testnet, chain 44005)'
anvil --fork-url https://rpc-test.qday.info --chain-id 44005 --hardfork shanghai --port 8546 --silent >/dev/null 2>&1 &
ANVIL_PID=$!
sleep 8

echo '== 2/5 deploying Meter against the canonical tUSD8'
cd "$ROOT/contracts"
forge script script/Deploy.s.sol:DeployMeter --rpc-url "$RPC" --private-key "$PK" --broadcast >/dev/null
METER=$(python3 -c "import json;print(json.load(open('broadcast/Deploy.s.sol/44005/run-latest.json'))['transactions'][0]['contractAddress'])")
echo "   token $TUSD8"
echo "   meter $METER"

echo "== 3/5 starting the metered API on :$PORT"
cd "$ROOT/service"
[[ -d node_modules ]] || npm install --no-audit --no-fund >/dev/null
export RPC_URL="$RPC" CHAIN_ID=44005 METER="$METER" TOKEN="$TUSD8" PORT="$PORT" PROVIDER_KEY="$PK"
node meter402.mjs >/tmp/agentmeter-api.log 2>&1 &
API_PID=$!
sleep 4

echo '== 4/5 paying for calls out of a tab'
export API="http://127.0.0.1:$PORT" AGENT_KEY="$PK"
echo '-- tab sized to exactly the planned spend: the next call must be refused'
CAP_MULT=1 node agent.mjs 3
echo
echo '-- same agent, tab with 2x headroom: the unused escrow comes back on close'
CAP_MULT=2 node agent.mjs 3
echo

echo '== 5/5 done - the gasless path needs an unfunded agent plus a relayer, see agent-gasless.mjs'