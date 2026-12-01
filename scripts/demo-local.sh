#!/usr/bin/env bash
# AgentMeter - offline one-command demo (bash; see scripts/demo-local.ps1 for Windows).
#
#   bash scripts/demo-local.sh
#
# Starts a plain anvil chain (id 44005, Shanghai EVM, nothing to fork, no faucet),
# deploys a 6-decimal tUSD8 stand-in plus Meter, starts the metered API, then runs
# two agents: one that pays its own gas and one that holds tUSD8 but zero gas.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RPC="http://127.0.0.1:8546"
PORT="${PORT:-8402}"

DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
PROVIDER_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
RELAYER_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a

cleanup() {
  [[ -n "${API_PID:-}" ]] && kill "$API_PID" 2>/dev/null || true
  [[ -n "${ANVIL_PID:-}" ]] && kill "$ANVIL_PID" 2>/dev/null || true
  pkill -f 'anvil .*--port 8546' 2>/dev/null || true
  echo
  echo 'done - anvil and the API have been stopped.'
}
trap cleanup EXIT

echo '== 1/5 starting anvil (local chain 44005, Shanghai EVM)'
anvil --chain-id 44005 --hardfork shanghai --port 8546 --silent >/dev/null 2>&1 &
ANVIL_PID=$!
sleep 3

echo '== 2/5 deploying the tUSD8 stand-in + Meter'
cd "$ROOT/contracts"
forge script script/DeployLocal.s.sol:DeployLocal \
  --rpc-url "$RPC" --private-key "$DEPLOYER_KEY" --broadcast >/dev/null
TOKEN=$(python3 -c "import json;print(json.load(open('broadcast/DeployLocal.s.sol/44005/run-latest.json'))['transactions'][0]['contractAddress'])")
METER=$(python3 -c "import json;print(json.load(open('broadcast/DeployLocal.s.sol/44005/run-latest.json'))['transactions'][1]['contractAddress'])")
echo "   token $TOKEN"
echo "   meter $METER"

echo "== 3/5 starting the metered API on :$PORT"
cd "$ROOT/service"
[[ -d node_modules ]] || npm install --no-audit --no-fund >/dev/null
export RPC_URL="$RPC" CHAIN_ID=44005 METER="$METER" TOKEN="$TOKEN" PORT="$PORT" PROVIDER_KEY="$PROVIDER_KEY"
node meter402.mjs >/tmp/agentmeter-api.log 2>&1 &
API_PID=$!
sleep 4

export API="http://127.0.0.1:$PORT"
export AGENT_KEY="$DEPLOYER_KEY"

echo '== 4/5 running the agent that pays its own gas'
echo '-- tab sized to exactly the planned spend: the next call must be refused'
CAP_MULT=1 node agent.mjs 3
echo
echo '-- same agent, tab with 2x headroom: the unused escrow comes back on close'
CAP_MULT=2 node agent.mjs 3
echo

echo '== 5/5 running the agent that holds tUSD8 but zero gas'
export RELAYER_KEY="$RELAYER_KEY"
node agent-gasless.mjs 3