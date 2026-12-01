/**
 * AgentMeter × CoinMarketCap — an agent that buys market quotes per request in tUSD8.
 *
 *   1. ask for a quote without a tab   -> 402 payment_required
 *   2. open a tab on-chain             -> cap escrowed
 *   3. one paid request per symbol     -> server fetches the CMC keyless API and charges the tab
 *   4. close the tab                   -> unspent cap returns to the agent
 *
 * Run:  node service/agent-market.mjs BTC ETH SOL
 */
import { createWalletClient, createPublicClient, http, parseAbi, keccak256, toHex, formatUnits } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

const RPC = process.env.RPC_URL || 'http://127.0.0.1:8546';
const CHAIN_ID = Number(process.env.CHAIN_ID || 44005);
const METER = process.env.METER || '0x0165878A594ca255338adfa4d48449f69242Eb8F';
const TOKEN = process.env.TOKEN || '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707';
const API = process.env.API || 'http://127.0.0.1:8402';
const AGENT_KEY = process.env.AGENT_KEY || '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80';
const SYMBOLS = (process.argv.slice(2).length ? process.argv.slice(2) : ['BTC', 'ETH', 'SOL']).map((s) => s.toUpperCase());

const meterAbi = parseAbi([
  'function openTab(bytes32 tabId, address provider, uint128 cap, uint128 pricePerCall, uint64 validUntil)',
  'function closeTab(bytes32 tabId)',
]);
const tokenAbi = parseAbi([
  'function balanceOf(address) view returns (uint256)',
  'function approve(address,uint256) returns (bool)',
]);

const agent = privateKeyToAccount(AGENT_KEY);
const chain = { id: CHAIN_ID, name: 'aevum-testnet', nativeCurrency: { name: 'tQDAY', symbol: 'tQDAY', decimals: 18 }, rpcUrls: { default: { http: [RPC] } } };
const pub = createPublicClient({ transport: http(RPC) });
const wallet = createWalletClient({ account: agent, transport: http(RPC) });
const log = (...a) => console.log(...a);

async function main() {
  log(`agent ${agent.address}`);

  const probe = await fetch(`${API}/api/market`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ symbol: SYMBOLS[0] }),
  });
  const probeBody = await probe.json();
  log(`1) unpaid quote -> ${probe.status} ${probeBody.error}`);
  if (probe.status !== 402) throw new Error('expected 402');
  const provider = probeBody.provider;
  const price = BigInt(probeBody.pricePerCall);

  const cap = price * BigInt(SYMBOLS.length);
  const bal = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  log(`2) tUSD8 balance ${formatUnits(bal, 6)} · opening tab with cap ${formatUnits(cap, 6)}`);
  if (bal < cap) throw new Error('agent is short on tUSD8');

  const approveHash = await wallet.writeContract({
    address: TOKEN, abi: tokenAbi, functionName: 'approve', args: [METER, cap], chain, account: agent,
  });
  await pub.waitForTransactionReceipt({ hash: approveHash });

  const tabId = keccak256(toHex(`tab:${agent.address}:${Date.now()}`));
  const validUntil = BigInt(Math.floor(Date.now() / 1000) + 3600);
  const openHash = await wallet.writeContract({
    address: METER, abi: meterAbi, functionName: 'openTab', args: [tabId, provider, cap, price, validUntil], chain, account: agent,
  });
  await pub.waitForTransactionReceipt({ hash: openHash });
  log(`   tab ${tabId.slice(0, 18)}… opened in ${openHash.slice(0, 12)}…`);

  for (const symbol of SYMBOLS) {
    const r = await fetch(`${API}/api/market`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-tab': tabId },
      body: JSON.stringify({ symbol }),
    });
    const body = await r.json();
    if (r.status === 200) {
      const q = body.result;
      log(`3) ${symbol} -> 200 $${Number(q.priceUsd).toLocaleString('en-US', { maximumFractionDigits: 2 })}`
        + ` · 24h ${q.change24h == null ? 'n/a' : q.change24h.toFixed(2) + '%'}`
        + ` · charged tx ${body.settlement.txHash.slice(0, 12)}… · remaining ${formatUnits(BigInt(body.settlement.remaining), 6)}`);
    } else {
      log(`3) ${symbol} -> ${r.status} ${body.error}`);
    }
  }

  const before = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  const closeHash = await wallet.writeContract({ address: METER, abi: meterAbi, functionName: 'closeTab', args: [tabId], chain, account: agent });
  await pub.waitForTransactionReceipt({ hash: closeHash });
  const after = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  log(`4) tab closed ${closeHash.slice(0, 12)}… · spent ${formatUnits(cap - (after - before), 6)} tUSD8 · refunded ${formatUnits(after - before, 6)} tUSD8`);
}

main().catch((e) => { console.error('agent failed:', e.message); process.exit(1); });