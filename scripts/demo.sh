#!/usr/bin/env bash
# AgentMeter — one-command local demo.
#
#   bash scripts/demo.sh
#
# It forks Aevum testnet locally (real tUSD8 code, no faucet needed), deploys a mock
# 6-decimal token + Meter, starts the metered API, then runs two agents:
#   * a normal agent that opens/closes its own tab
#   * a gasless agent that signs an EIP-3009 authorization and lets a relayer pay the gas
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RPC="http://127.0.0.1:8546"
PORT="${PORT:-8402}"
ANVIL_PID=""

cleanup() {
  [[ -n "${ANVIL_PID}" ]] && kill "${ANVIL_PID}" 2>/dev/null || true
  [[ -n "${API_PID:-}" ]] && kill "${API_PID}" 2>/dev/null || true
}
trap cleanup EXIT

echo "== 1/5 starting anvil (fork of Aevum testnet, chain 44005)"
anvil --fork-url https://rpc-test.qday.info --chain-id 44005 --hardfork shanghai --port 8546 --silent &
ANVIL_PID=$!
sleep 6

DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

echo "== 2/5 deploying mock tUSD8 + Meter"
cd "${ROOT}/contracts"
TOKEN=$(forge create src/mocks/MockUSD8.sol:MockUSD8 --rpc-url "${RPC}" --private-key "${DEPLOYER_KEY}" --broadcast \
  | awk '/Deployed to:/ {print $3}')
METER=$(forge create src/Meter.sol:Meter --rpc-url "${RPC}" --private-key "${DEPLOYER_KEY}" --broadcast \
  --constructor-args "${TOKEN}" | awk '/Deployed to:/ {print $3}')
echo "   token ${TOKEN}"
echo "   meter ${METER}"

echo "== 3/5 funding the demo agents"
cast send "${TOKEN}" "mint(address,uint256)" 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 100000000 \
  --rpc-url "${RPC}" --private-key "${DEPLOYER_KEY}" >/dev/null

echo "== 4/5 starting the metered API on :${PORT}"
cd "${ROOT}/service"
[[ -d node_modules ]] || npm install --no-audit --no-fund
RPC_URL="${RPC}" METER="${METER}" TOKEN="${TOKEN}" PORT="${PORT}" node meter402.mjs &
API_PID=$!
sleep 3

echo "== 5/5 running the agents"
curl -s "http://127.0.0.1:${PORT}/health"; echo
RPC_URL="${RPC}" METER="${METER}" TOKEN="${TOKEN}" API="http://127.0.0.1:${PORT}" node agent.mjs 5
echo
RPC_URL="${RPC}" METER="${METER}" TOKEN="${TOKEN}" API="http://127.0.0.1:${PORT}" node agent-gasless.mjs 3

echo
echo "done — anvil and the API will shut down with this script."