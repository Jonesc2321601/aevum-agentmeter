/**
 * AgentMeter gasless demo — an agent that holds tUSD8 but NO tQDAY still pays for API calls.
 *
 *   1. agent signs an EIP-3009 TransferWithAuthorization (offline, no gas, no tx)
 *   2. relayer submits openTabWithAuthorization and pays the gas
 *   3. agent calls the API over HTTP (no chain tx at all per call — the server settles)
 *   4. relayer drops a little gas later so the agent can close its own tab and get the refund
 *
 * Run:  node service/agent-gasless.mjs
 */
import {
  createWalletClient, createPublicClient, http, parseAbi, keccak256, toHex, formatUnits,
} from 'viem';
import { privateKeyToAccount, generatePrivateKey } from 'viem/accounts';

const RPC = process.env.RPC_URL || 'http://127.0.0.1:8546';
const CHAIN_ID = Number(process.env.CHAIN_ID || 44005);
const METER = process.env.METER || '0x0165878A594ca255338adfa4d48449f69242Eb8F';
const TOKEN = process.env.TOKEN || '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707';
const API = process.env.API || 'http://127.0.0.1:8402';
const FUNDER_KEY = process.env.AGENT_KEY || '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'; // holds tUSD8
const RELAYER_KEY = process.env.RELAYER_KEY || '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a'; // pays gas
const CALLS = Number(process.argv[2] || 3);

const meterAbi = parseAbi([
  'function openTabWithAuthorization(bytes32 tabId, address payer, address provider, uint128 cap, uint128 pricePerCall, uint64 validUntil, uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)',
  'function closeTab(bytes32 tabId)',
  'function remaining(bytes32) view returns (uint256)',
]);
const tokenAbi = parseAbi([
  'function balanceOf(address) view returns (uint256)',
  'function transfer(address,uint256) returns (bool)',
  'function mint(address,uint256)',
]);

const chain = { id: CHAIN_ID, name: 'aevum-testnet', nativeCurrency: { name: 'tQDAY', symbol: 'tQDAY', decimals: 18 }, rpcUrls: { default: { http: [RPC] } } };
const pub = createPublicClient({ transport: http(RPC) });

const funder = privateKeyToAccount(FUNDER_KEY);
const relayer = privateKeyToAccount(RELAYER_KEY);
const agent = privateKeyToAccount(generatePrivateKey()); // brand new agent, zero ETH, zero history

const funderWallet = createWalletClient({ account: funder, transport: http(RPC) });
const relayerWallet = createWalletClient({ account: relayer, transport: http(RPC) });
const agentWallet = createWalletClient({ account: agent, transport: http(RPC) });

const log = (...a) => console.log(...a);
const splitSig = (sig) => ({ v: parseInt(sig.slice(-2), 16), r: '0x' + sig.slice(2, 66), s: '0x' + sig.slice(66, 130) });

async function main() {
  log(`agent   ${agent.address}  (gas: ${await pub.getBalance({ address: agent.address })} wei)`);

  // fund the agent with tUSD8 only — no native token
  const cap = 25_000n * BigInt(CALLS);
  const mhash = await funderWallet.writeContract({ address: TOKEN, abi: tokenAbi, functionName: 'mint', args: [agent.address, 10_000_000n], chain, account: funder });
  await pub.waitForTransactionReceipt({ hash: mhash });
  const tbal = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  log(`        holds ${formatUnits(tbal, 6)} tUSD8, ${await pub.getBalance({ address: agent.address })} wei of gas`);

  // 1. unpaid probe -> 402
  const probe = await fetch(`${API}/api/analyze`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ input: 'probe' }) });
  const info = await probe.json();
  log(`1) unpaid -> ${probe.status} ${info.error}`);

  // 2. offline signature, no tx, no gas
  const validAfter = BigInt(Math.floor(Date.now() / 1000) - 60);
  const validBefore = BigInt(Math.floor(Date.now() / 1000) + 3600);
  const nonce = keccak256(toHex(`auth:${agent.address}:${Date.now()}`));
  const signature = await agentWallet.signTypedData({
    account: agent,
    domain: { name: 'tUSD8', version: '2', chainId: CHAIN_ID, verifyingContract: TOKEN },
    types: { ReceiveWithAuthorization: [
      { name: 'from', type: 'address' }, { name: 'to', type: 'address' }, { name: 'value', type: 'uint256' },
      { name: 'validAfter', type: 'uint256' }, { name: 'validBefore', type: 'uint256' }, { name: 'nonce', type: 'bytes32' },
    ] },
    primaryType: 'ReceiveWithAuthorization',
    message: { from: agent.address, to: METER, value: cap, validAfter, validBefore, nonce },
  });
  const { v, r, s } = splitSig(signature);
  log(`2) agent signed authorization offline (no gas spent): ${signature.slice(0, 14)}…`);

  const tabId = keccak256(toHex(`gasless:${agent.address}:${Date.now()}`));
  const validUntil = BigInt(Math.floor(Date.now() / 1000) + 3600);
  const openHash = await relayerWallet.writeContract({
    address: METER, abi: meterAbi, functionName: 'openTabWithAuthorization',
    args: [tabId, agent.address, info.provider, cap, 25_000n, validUntil, validAfter, validBefore, nonce, v, r, s],
    chain, account: relayer,
  });
  await pub.waitForTransactionReceipt({ hash: openHash });
  log(`   relayer ${relayer.address} opened tab ${tabId.slice(0, 12)}… in ${openHash.slice(0, 12)}… (relayer paid the gas)`);

  // 3. paid calls, no gas from the agent
  let served = 0;
  for (let i = 1; i <= CALLS; i++) {
    const r = await fetch(`${API}/api/analyze`, { method: 'POST', headers: { 'content-type': 'application/json', 'x-tab': tabId }, body: JSON.stringify({ input: `gasless ${i}` }) });
    const body = await r.json();
    if (r.status === 200) { served++; log(`3) call ${i} -> 200 ${body.result.verdict} · remaining ${formatUnits(BigInt(body.settlement.remaining), 6)}`); }
    else log(`3) call ${i} -> ${r.status} ${body.error}`);
  }
  log(`   agent still has ${await pub.getBalance({ address: agent.address })} wei of gas after ${served} paid calls`);

  // 4. gas drop so the agent can close its own tab
  const drop = await relayerWallet.sendTransaction({ to: agent.address, value: 2_000_000_000_000_000n, chain, account: relayer });
  await pub.waitForTransactionReceipt({ hash: drop });
  const before = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  const closeHash = await agentWallet.writeContract({ address: METER, abi: meterAbi, functionName: 'closeTab', args: [tabId], chain, account: agent });
  await pub.waitForTransactionReceipt({ hash: closeHash });
  const after = await pub.readContract({ address: TOKEN, abi: tokenAbi, functionName: 'balanceOf', args: [agent.address] });
  log(`4) tab closed by the agent · refunded ${formatUnits(after - before, 6)} tUSD8 · spent ${formatUnits(cap - (after - before), 6)} tUSD8`);
}

main().catch((e) => { console.error('gasless agent failed:', e.shortMessage || e.message); process.exit(1); });