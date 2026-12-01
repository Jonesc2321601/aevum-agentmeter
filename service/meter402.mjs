/**
 * AgentMeter — a pay-per-call HTTP API metered by on-chain tabs on Aevum Testnet.
 *
 * Flow (x402-style, but tab-based so the agent pays ONE approval, not one tx per call):
 *   1. agent calls /api/analyze without a tab      -> 402 { meter, chainId, provider, pricePerCall, how }
 *   2. agent opens a tab on the Meter contract     -> funds are escrowed (cap), no per-call tx
 *   3. agent retries with header x-tab: <tabId>    -> server serves the resource and charges the tab
 *   4. agent calls /api/tabs/<id> to see what is left, or closes the tab for a refund
 */
import { createServer } from 'node:http';
import { createWalletClient, createPublicClient, http, keccak256, toHex, parseAbi, formatUnits } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

const RPC = process.env.RPC_URL || 'http://127.0.0.1:8546';
const CHAIN_ID = Number(process.env.CHAIN_ID || 44005);
const METER = process.env.METER || '0x0165878A594ca255338adfa4d48449f69242Eb8F';
const TOKEN = process.env.TOKEN || '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707';
const PROVIDER_KEY = process.env.PROVIDER_KEY || '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d';
const PORT = Number(process.env.PORT || 8402);
const PRICE_PER_CALL = BigInt(process.env.PRICE_PER_CALL || 25000); // 0.025 tUSD8 (6 decimals)

const meterAbi = parseAbi([
  'function getTab(bytes32) view returns (address payer, address provider, uint128 cap, uint128 pricePerCall, uint128 charged, uint64 validUntil, bool closed)',
  'function remaining(bytes32) view returns (uint256)',
  'function isRequestServed(bytes32,bytes32) view returns (bool)',
  'function charge(bytes32 tabId, bytes32 requestId, uint128 units)',
  'function closeTab(bytes32 tabId)',
]);
const tokenAbi = parseAbi([
  'function balanceOf(address) view returns (uint256)',
  'function decimals() view returns (uint8)',
]);

const provider = privateKeyToAccount(PROVIDER_KEY);
const pub = createPublicClient({ transport: http(RPC) });
const wallet = createWalletClient({ account: provider, transport: http(RPC) });

const chain = { id: CHAIN_ID, name: 'aevum-testnet', nativeCurrency: { name: 'tQDAY', symbol: 'tQDAY', decimals: 18 }, rpcUrls: { default: { http: [RPC] } } };

const json = (res, code, body, extraHeaders = {}) => {
  const payload = JSON.stringify(body, (k, v) => (typeof v === 'bigint' ? v.toString() : v), 2);
  res.writeHead(code, { 'content-type': 'application/json', ...extraHeaders });
  res.end(payload);
};

async function readTab(tabId) {
  try {
    const [payer, tabProvider, cap, price, charged, validUntil, closed] =
      await pub.readContract({ address: METER, abi: meterAbi, functionName: 'getTab', args: [tabId] });
    if (payer === '0x0000000000000000000000000000000000000000') return null;
    return { payer, provider: tabProvider, cap, pricePerCall: price, charged, validUntil, closed };
  } catch (e) {
    return null;
  }
}

/** Deterministic, cheap "work" so the demo has a real product behind the paywall. */
function analyze(input) {
  const h = keccak256(toHex(input));
  const score = parseInt(h.slice(2, 10), 16) % 100;
  return {
    input,
    digest: h,
    riskScore: score,
    verdict: score < 30 ? 'low' : score < 70 ? 'medium' : 'high',
    checks: ['digest repeats deterministically', 'no network egress', 'priced per call, not per token'],
    generatedAt: new Date().toISOString(),
  };
}

/** Validate a tab for a paid call; returns { error } or the tab plus its remaining balance. */
async function checkTab(tabId) {
  const tab = await readTab(tabId);
  if (!tab) return { error: 'unknown_tab', tabId };
  if (tab.closed) return { error: 'tab_closed', tabId };
  if (tab.provider.toLowerCase() !== provider.address.toLowerCase())
    return { error: 'tab_payee_mismatch', tabProvider: tab.provider, provider: provider.address };
  if (BigInt(Math.floor(Date.now() / 1000)) > Number(tab.validUntil))
    return { error: 'tab_expired', validUntil: tab.validUntil };
  const left = await pub.readContract({ address: METER, abi: meterAbi, functionName: 'remaining', args: [tabId] });
  if (left < tab.pricePerCall) return { error: 'tab_empty', remaining: left.toString() };
  return { tab, left };
}

/**
 * CoinMarketCap keyless market data (no API key, no signup — CMC's public data-api).
 * This is the metered product for the CMC hackathon track: an agent pays per quote in tUSD8.
 */
const CMC_LISTING = 'https://api.coinmarketcap.com/data-api/v3/cryptocurrency/listing'
  + '?start=1&limit=500&sortBy=market_cap&sortType=desc&convert=USD';
let cmcCache = { at: 0, rows: [] };

async function cmcRows() {
  if (Date.now() - cmcCache.at < 60_000 && cmcCache.rows.length) return cmcCache.rows;
  const r = await fetch(CMC_LISTING, { headers: { 'user-agent': 'agentmeter/1.0' } });
  if (!r.ok) throw new Error(`cmc_listing_${r.status}`);
  const j = await r.json();
  const rows = (j?.data?.cryptoCurrencyList || []).map((c) => ({
    id: c.id,
    symbol: c.symbol,
    name: c.name,
    slug: c.slug,
    priceUsd: c.quotes?.[0]?.price ?? null,
    change1h: c.quotes?.[0]?.percentChange1h ?? null,
    change24h: c.quotes?.[0]?.percentChange24h ?? null,
    change7d: c.quotes?.[0]?.percentChange7d ?? null,
    marketCapUsd: c.quotes?.[0]?.marketCap ?? null,
    volume24hUsd: c.quotes?.[0]?.volume24h ?? null,
    rank: c.cmcRank ?? null,
  }));
  cmcCache = { at: Date.now(), rows };
  return rows;
}

async function marketQuote(symbol) {
  const want = String(symbol || 'BTC').trim().toUpperCase();
  const rows = await cmcRows();
  const row = rows.find((x) => x.symbol === want);
  if (!row) {
    const err = new Error('symbol_not_found');
    err.status = 404;
    throw err;
  }
  return { ...row, source: 'coinmarketcap keyless data-api', fetchedAt: new Date().toISOString() };
}

const server = createServer(async (req, res) => {
  const url = new URL(req.url, `http://127.0.0.1:${PORT}`);
  const route = url.pathname;
  const tabId = req.headers['x-tab'];

  if (route === '/health') {
    return json(res, 200, { ok: true, chainId: CHAIN_ID, meter: METER, token: TOKEN, provider: provider.address, pricePerCall: PRICE_PER_CALL.toString() });
  }

  if (route === '/api/quote') {
    return json(res, 200, { chainId: CHAIN_ID, meter: METER, token: TOKEN, provider: provider.address, pricePerCall: PRICE_PER_CALL.toString(), decimals: 6, unit: 'tUSD8' });
  }

  if (route.startsWith('/api/tabs/') && req.method === 'GET') {
    const id = route.split('/').pop();
    const tab = await readTab(id);
    if (!tab) return json(res, 404, { error: 'unknown tab', tabId: id });
    const left = await pub.readContract({ address: METER, abi: meterAbi, functionName: 'remaining', args: [id] });
    return json(res, 200, { tabId: id, ...tab, remaining: left, callsLeft: Number(left / tab.pricePerCall) });
  }

  if (route === '/api/analyze' && req.method === 'POST') {
    let body = '';
    for await (const chunk of req) body += chunk;
    let parsed;
    try { parsed = JSON.parse(body || '{}'); } catch { return json(res, 400, { error: 'bad json' }); }
    const input = String(parsed.input || '').slice(0, 512);

    if (!tabId) {
      return json(res, 402, {
        error: 'payment_required',
        how: 'open a tab on the Meter contract, then retry with header x-tab: <tabId>',
        chainId: CHAIN_ID, meter: METER, token: TOKEN, provider: provider.address,
        pricePerCall: PRICE_PER_CALL.toString(), decimals: 6,
      });
    }

    const tab = await readTab(tabId);
    if (!tab) return json(res, 402, { error: 'unknown_tab', tabId });
    if (tab.closed) return json(res, 402, { error: 'tab_closed', tabId });
    if (tab.provider.toLowerCase() !== provider.address.toLowerCase())
      return json(res, 402, { error: 'tab_payee_mismatch', tabProvider: tab.provider, provider: provider.address });
    if (BigInt(Math.floor(Date.now() / 1000)) > Number(tab.validUntil))
      return json(res, 402, { error: 'tab_expired', validUntil: tab.validUntil });
    const left = await pub.readContract({ address: METER, abi: meterAbi, functionName: 'remaining', args: [tabId] });
    if (left < tab.pricePerCall) return json(res, 402, { error: 'tab_empty', remaining: left.toString() });

    // serve the resource, then settle on-chain
    const requestId = keccak256(toHex(`${tabId}:${Date.now()}:${Math.random()}`));
    const result = analyze(input);
    let txHash = null;
    let settleError = null;
    try {
      txHash = await wallet.writeContract({
        address: METER, abi: meterAbi, functionName: 'charge', args: [tabId, requestId, 1n], chain, account: provider,
      });
      await pub.waitForTransactionReceipt({ hash: txHash });
    } catch (e) {
      settleError = String(e?.shortMessage || e?.message || e).slice(0, 200);
    }
    const after = await pub.readContract({ address: METER, abi: meterAbi, functionName: 'remaining', args: [tabId] });
    return json(res, 200, { result, settlement: { requestId, txHash, settled: !!txHash && !settleError, error: settleError, remaining: after.toString() } });
  }

  if (route === '/api/market' && req.method === 'POST') {
    let body = '';
    for await (const chunk of req) body += chunk;
    let parsed;
    try { parsed = JSON.parse(body || '{}'); } catch { return json(res, 400, { error: 'bad json' }); }
    const symbol = String(parsed.symbol || 'BTC').slice(0, 12);

    if (!tabId) {
      return json(res, 402, {
        error: 'payment_required',
        how: 'open a tab on the Meter contract, then retry with header x-tab: <tabId>',
        chainId: CHAIN_ID, meter: METER, token: TOKEN, provider: provider.address,
        pricePerCall: PRICE_PER_CALL.toString(), decimals: 6,
      });
    }
    const gate = await checkTab(tabId);
    if (gate.error) return json(res, 402, gate);

    const requestId = keccak256(toHex(`${tabId}:${Date.now()}:${Math.random()}`));
    let result;
    try {
      result = await marketQuote(symbol);
    } catch (e) {
      return json(res, e.status || 502, { error: String(e.message || e), charged: false });
    }
    let txHash = null;
    let settleError = null;
    try {
      txHash = await wallet.writeContract({
        address: METER, abi: meterAbi, functionName: 'charge', args: [tabId, requestId, 1n], chain, account: provider,
      });
      await pub.waitForTransactionReceipt({ hash: txHash });
    } catch (e) {
      settleError = String(e?.shortMessage || e?.message || e).slice(0, 200);
    }
    const after = await pub.readContract({ address: METER, abi: meterAbi, functionName: 'remaining', args: [tabId] });
    return json(res, 200, { result, settlement: { requestId, txHash, settled: !!txHash && !settleError, error: settleError, remaining: after.toString() } });
  }

  json(res, 404, { error: 'not_found', route });
});

server.listen(PORT, () => {
  console.log(`agentmeter up on http://127.0.0.1:${PORT}`);
  console.log(`  chainId ${CHAIN_ID} · meter ${METER} · token ${TOKEN}`);
  console.log(`  provider ${provider.address} · price/call ${formatUnits(PRICE_PER_CALL, 6)} tUSD8`);
});