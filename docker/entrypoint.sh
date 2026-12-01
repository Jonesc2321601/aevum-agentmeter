#!/usr/bin/env bash
# Container entrypoint: run the offline end-to-end demo exactly like scripts/demo-local.sh,
# but tolerant of a container filesystem (no pkill needed, everything is a child process).
set -uo pipefail

cd /app
export RPC_URL="${RPC_URL:-http://127.0.0.1:8546}"
export CHAIN_ID=44005
export PORT="${PORT:-8402}"

DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
PROVIDER_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
RELAYER_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a

cleanup() {
  [[ -n "${API_PID:-}" ]] && kill "$API_PID" 2>/dev/null || true
  [[ -n "${ANVIL_PID:-}" ]] && kill "$ANVIL_PID" 2>/dev/null || true
}
trap cleanup EXIT

echo '== 1/5 starting anvil (local chain 44005, Shanghai EVM)'
anvil --chain-id 44005 --hardfork shanghai --port 8546 --host 0.0.0.0 --silent >/dev/null 2>&1 &
ANVIL_PID=$!
sleep 3

echo '== 2/5 deploying the tUSD8 stand-in + Meter'
cd /app/contracts
forge script script/DeployLocal.s.sol:DeployLocal \
  --rpc-url "$RPC_URL" --private-key "$DEPLOYER_KEY" --broadcast >/dev/null || {
    echo 'deploy failed'; exit 1; }
TOKEN=$(python3 -c "import json;print(json.load(open('broadcast/DeployLocal.s.sol/44005/run-latest.json'))['transactions'][0]['contractAddress'])")
METER=$(python3 -c "import json;print(json.load(open('broadcast/DeployLocal.s.sol/44005/run-latest.json'))['transactions'][1]['contractAddress'])")
echo "   token $TOKEN"
echo "   meter $METER"
export TOKEN METER

echo "== 3/5 starting the metered API on :$PORT"
cd /app/service
PROVIDER_KEY="$PROVIDER_KEY" node meter402.mjs >/tmp/api.log 2>&1 &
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
RELAYER_KEY="$RELAYER_KEY" node agent-gasless.mjs 3
echo
echo 'done.'