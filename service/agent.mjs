/**
 * AgentMeter demo agent — proves the full pay-per-call loop with no human in it:
 *
 *   1. ask the API        -> 402 payment_required
 *   2. open a tab on-chain (funds escrowed against a cap)
 *   3. call the API with x-tab until the tab is spent
 *   4. close the tab      -> unused funds come back to the agent
 *
 * Run:  node service/agent.mjs [calls]
 */
import { createWalletClient, createPublicClient, http, parseAbi, keccak256, toHex, formatUnits } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

const RPC = process.env.RPC_URL || 'http://127.0.0.1:8546';
const CHAIN_ID = Number(process.env.CHAIN_ID || 44005);
const METER = process.env.METER || '0x0165878A594ca255338adfa4d48449f69242Eb8F';
const TOKEN = process.env.TOKEN || '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707';
const API = process.env.API || 'http://127.0.0.1:8402';
const AGENT_KEY = process.env.AGENT_KEY || '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80';
const CALLS = Number(process.argv[2] || 5);

const meterAbi = parseAbi([
  'function openTab(bytes32 tabId, address provider, uint128 cap, uint128 pricePerCall, uint64 validUntil)',
  'function closeTab(bytes32 tabId)',
  'function remaining(bytes32) view returns (uint256)',
]);
const tokenAbi = parseAbi([
  'function balanceOf(address) view returns (uint256)',
  'function approve(address,uint256) returns (bool)',
  'function allowance(address,address) view returns (uint256)',
  'function decimals() view returns (uint8)',
]);

const agent = privateKeyToAccount(AGENT_KEY);
const chain = { id: CHAIN_ID, name: 'aevum-testnet', nativeCurrency: { name: 'tQDAY', symbol: 'tQDAY', decimals: 18 }, rpcUrls: { default: { http: [RPC] } } };
const pub = createPublicClient({ transport: http(RPC) });
const wallet = createWalletClient({ account: agent, transport: http(RPC) });

const log = (...a) => console.log(...a);

async function main() {
  log(`agent ${agent.address}`);

  // ---- 1. resource without payment -> 402
  const probe = await fetch(`${API}/api/analyze`, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ input: 'first probe' }),
  });
  const probeBody = await probe.json();
  log(`1) unpaid call -> ${probe.status} ${probeBody.error}`);
  if (probe.status !== 402) throw new Error('expected 402');
  const provider = probeBody.provider;
  const price = BigInt(probeBody.pricePerCall);

  // ---- 2. open a tab covering CALLS calls
  // CAP_MULT adds headroom to the escrow so the demo can show a real refund:
// CAP_MULT=2 with 3 calls leaves half the tab unspent, which closeTab returns.
const CAP_MULT = Number(process.env.CAP_MULT || 1);
const cap = price * BigInt(CALLS) * BigInt(CAP_MULT);
  const bal = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  log(`2) token balance ${formatUnits(bal, 6)} · opening tab with cap ${formatUnits(cap, 6)}`);
  if (bal < cap) throw new Error('agent is short on tUSD8');

  const approveHash = await wallet.writeContract({
    address: TOKEN, abi: tokenAbi, functionName: 'approve', args: [METER, cap], chain, account: agent,
  });
  await pub.waitForTransactionReceipt({ hash: approveHash });

  const tabId = keccak256(toHex(`tab:${agent.address}:${Date.now()}`));
  const validUntil = BigInt(Math.floor(Date.now() / 1000) + 3600);
  const openHash = await wallet.writeContract({
    address: METER, abi: meterAbi, functionName: 'openTab',
    args: [tabId, provider, cap, price, validUntil], chain, account: agent,
  });
  await pub.waitForTransactionReceipt({ hash: openHash });
  log(`   tab ${tabId} opened in ${openHash}`);

  // ---- 3. paid calls
  let served = 0;
  for (let i = 1; i <= CALLS + 1; i++) {
    const r = await fetch(`${API}/api/analyze`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-tab': tabId },
      body: JSON.stringify({ input: `request ${i}` }),
    });
    const body = await r.json();
    if (r.status === 200) {
      served++;
      log(`3) call ${i} -> 200 ${body.result.verdict} · charged tx ${body.settlement.txHash.slice(0, 12)}… · remaining ${formatUnits(BigInt(body.settlement.remaining), 6)}`);
    } else {
      log(`3) call ${i} -> ${r.status} ${body.error} (tab is spent — expected on call ${CALLS + 1})`);
    }
  }

  // ---- 4. close and refund
  const before = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  const closeHash = await wallet.writeContract({ address: METER, abi: meterAbi, functionName: 'closeTab', args: [tabId], chain, account: agent });
  await pub.waitForTransactionReceipt({ hash: closeHash });
  const after = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  const spent = cap - (after - before);

  log(`4) tab closed ${closeHash.slice(0, 12)}…`);
  log(`   served ${served} calls · spent ${formatUnits(spent, 6)} tUSD8 · refunded ${formatUnits(after - before, 6)} tUSD8`);
}

main().catch((e) => { console.error('agent failed:', e.message); process.exit(1); });