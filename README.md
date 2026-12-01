# AgentMeter — pay-per-call APIs for agents, settled on Aevum with tUSD8

An agent that uses a paid API currently has three bad options: a subscription it cannot
share, an API key with a credit balance that a server can overdraw, or one on-chain
transaction per request (slow, and the agent needs gas). AgentMeter adds a fourth:
**a tab**.

The agent escrows a capped amount of **tUSD8** once. A metered server reads that tab from
chain, serves the request, and settles each call with a `charge` transaction it pays for.
The agent never sends a transaction per call, cannot be billed past its cap, and gets the
unspent remainder back the moment it closes the tab. An agent that holds tUSD8 but **no
tQDAY** can still start using the API, because a relayer can open the tab from the agent's
EIP-3009 signature.

```
agent                         Meter contract                     metered API
  |  POST /api/analyze         |                                   |
  |--------------------------->|                                   |
  |  402 payment_required     |                                   |
  |<--------------------------|                                   |
  |  openTab(tabId,cap,price) |                                   |
  |-------------------------->|  cap escrowed in tUSD8            |
  |  POST /api/analyze  x-tab |                                   |
  |------------------------------------------------------------->  |  read tab, serve
  |  200 + result             |  charge(tabId, requestId) <-------|  provider pays gas
  |<-------------------------------------------------------------  |
  |  closeTab(tabId)          |  unspent remainder refunded       |
  |-------------------------->|                                   |
```

## Run it in one command

Three ways, from most portable to most faithful:

```bash
# 1. nothing but foundry + node (a local chain, a local 6-decimal tUSD8 stand-in)
bash scripts/demo-local.sh          # Windows: powershell -File scripts/demo-local.ps1

# 2. a container with the same flow inside it
docker build -t agentmeter . && docker run --rm agentmeter

# 3. against the real tUSD8, on a local fork of Aevum testnet (needs a funded key)
PK=0x… bash scripts/demo.sh         # Windows: $env:PK='0x…'; powershell -File scripts/demo.ps1
```

Every one of them prints the same three things: a `402` before payment, calls served out of
the tab, and the refund on close — plus a second agent that holds tUSD8 and **zero gas**.

## Live-verified behaviour

| Check | Command | Result |
| --- | --- | --- |
| Contract unit tests | `cd contracts && forge test --match-contract MeterTest` | **16 passed** |
| Real tUSD8 on testnet (fork) | `forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info` | **2 passed** |
| Full loop, no testnet needed | `bash scripts/demo-local.sh` | 3 paid calls → `402 tab_empty`; 2× headroom → refund; gasless agent served |
| Full loop against real tUSD8 | `PK=0x… bash scripts/demo.sh` | same flow on a fork of chain 44005 |

Transcript of `scripts/demo-local.sh` (real run, 2026-12-01, only the hash middle parts cut):

```
== 2/5 deploying the tUSD8 stand-in + Meter
   token 0x5fbdb2315678afecb367f032d93f642f64180aa3
   meter 0xe7f1725e7734ce288f8367e1bb143e90bb3f0512
== 4/5 running the agent that pays its own gas
-- tab sized to exactly the planned spend: the next call must be refused
agent 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
1) unpaid call -> 402 payment_required
2) token balance 1000 · opening tab with cap 0.075
   tab 0xddafac2c97b0… opened in 0xa3e373d64d01…
3) call 1 -> 200 medium · charged tx 0x8bd790281e… · remaining 0.05
3) call 2 -> 200 low · charged tx 0x82462a53b9… · remaining 0.025
3) call 3 -> 200 low · charged tx 0xf164310665… · remaining 0
3) call 4 -> 402 tab_empty (tab is spent — expected on call 4)
4) tab closed 0xc59c305b5d…
   served 3 calls · spent 0.075 tUSD8 · refunded 0 tUSD8

-- same agent, tab with 2x headroom: the unused escrow comes back on close
2) token balance 999.925 · opening tab with cap 0.15
3) call 1 -> 200 medium · charged tx 0xdee48aa68e… · remaining 0.125
3) call 4 -> 200 medium · charged tx 0x94c0d9a0ec… · remaining 0.05
4) tab closed 0x3203b27fe1…
   served 4 calls · spent 0.1 tUSD8 · refunded 0.05 tUSD8

== 5/5 running the agent that holds tUSD8 but zero gas
agent   0xDd48Ba2CAEEd352F361e943c0963d3763707D9e1  (gas: 0 wei)
        holds 10 tUSD8, 0 wei of gas
1) unpaid -> 402 payment_required
2) agent signed authorization offline (no gas spent): 0xdd5f16e659af…
   relayer 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC opened tab 0xc7ad439f61… in 0x600633fe92… (relayer paid the gas)
3) call 1 -> 200 low · remaining 0.05
3) call 3 -> 200 medium · remaining 0
   agent still has 0 wei of gas after 3 paid calls
4) tab closed by the agent · refunded 0 tUSD8 · spent 0.075 tUSD8
```

The fork run (`scripts/demo.sh`, `PK` = a funded testnet account) prints the same shape with
the canonical token `0x456569838f1d43009A91ebA4263147Afd7233483`.

## Quickstart by hand

```bash
cd contracts
forge test                                                                      # 16 tests, no network
forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info   # against real tUSD8
forge script script/Deploy.s.sol:DeployMeter --rpc-url https://rpc-test.qday.info --private-key $PK --broadcast

cd ../service && npm install
METER=0x… TOKEN=0x… RPC_URL=http://127.0.0.1:8546 PROVIDER_KEY=0x… node meter402.mjs  # the metered API
METER=0x… TOKEN=0x… API=http://127.0.0.1:8402 AGENT_KEY=0x… node agent.mjs 5           # an agent that pays
METER=0x… TOKEN=0x… API=http://127.0.0.1:8402 node agent-gasless.mjs 3                # an agent with no gas
```

`CAP_MULT=2` on `agent.mjs` opens a tab with headroom, so `closeTab` visibly refunds.

## Contracts

`contracts/src/Meter.sol` — the whole payment primitive, ~200 lines:

| Function | Who calls it | What it does |
| --- | --- | --- |
| `openTab(tabId, provider, cap, pricePerCall, validUntil)` | agent | escrows `cap` tUSD8; one approval, one transaction, no per-call cost |
| `openTabWithAuthorization(…, v, r, s)` | relayer | same, from the payer's EIP-3009 `ReceiveWithAuthorization` signature — the agent stays gasless |
| `charge(tabId, requestId, units)` | provider | moves `pricePerCall × units` to the provider; one charge per `requestId`, ever |
| `chargeBatch(tabId, bytes32[] ids, units)` | provider | settles a batch of served requests in one transaction |
| `closeTab(tabId)` | payer | refunds everything unspent, closes the tab |
| `remaining(tabId)` / `getTab(tabId)` / `isRequestServed(tabId, requestId)` | anyone | read-only views for servers and dashboards |

Invariants the tests pin down:

- a `requestId` can be charged **at most once per tab** — retries and duplicated webhooks cannot double-bill;
- `charged` never exceeds `cap` (fuzzed);
- only the tab's provider can charge, and only until `validUntil`;
- the payer alone can close, and the refund leaves the contract at zero balance;
- `pricePerCall <= cap` and `validUntil > now` at open time, so a tab cannot be born unusable.

`evm_version` is pinned to `shanghai` in `foundry.toml`: Aevum testnet has no `MCOPY`,
`TSTORE` or blob transactions.

## The API

`service/meter402.mjs` is a dependency-light Node server (viem only) that:

- serves `GET /health`, `GET /api/quote`, `GET /api/tabs/:id` for free;
- answers `402 payment_required` with everything the agent needs to open a tab (`meter`, `token`, `provider`, `pricePerCall`, `chainId`);
- on `POST /api/analyze` with header `x-tab: <tabId>`, checks the tab on chain (exists, belongs to this provider, not closed, not expired, `remaining ≥ price`), serves the resource, then settles with `charge` and reports `{ txHash, remaining }` in the response.

The paywalled resource is deliberately boring (a deterministic keccak-based risk score) so
that the payment layer is what gets judged, not the model.

## Repository layout

```
contracts/
  src/Meter.sol                the tab primitive
  src/mocks/MockUSD8.sol       6-decimal, EIP-3009 stand-in for offline demos
  test/Meter.t.sol             16 unit tests
  test/fork/MeterFork.t.sol    the same flows against the real tUSD8
  script/Deploy.s.sol          deployment to chain 44005 (canonical tUSD8)
  script/DeployLocal.s.sol     offline deployment: stand-in token + Meter
service/
  meter402.mjs                 metered HTTP API (402 + on-chain settlement)
  agent.mjs                    demo agent: 402 → open tab → paid calls → refund
  agent-gasless.mjs            demo agent: EIP-3009 signature + relayer, zero gas
scripts/demo-local.{sh,ps1}    one command, fully offline
scripts/demo.{sh,ps1}          one command, fork of Aevum testnet with the real tUSD8
docker/entrypoint.sh           the offline demo inside a container
```

## What is not done yet

- The API is HTTP + JSON over stdlib `node:http`; no TLS, no reverse proxy, no rate limiting beyond the tab cap.
- The demo's paywalled resource is synthetic.
- A public deployment on chain 44005 needs tQDAY from `faucet.qday.info`; that faucet is
  Cloudflare-Turnstile gated and cannot be claimed from CI, so the numbers above were produced
  on a **fork of the live testnet** (same token bytecode, same chain id, same tUSD8 address) or on
  a local chain, not on the public chain. `script/Deploy.s.sol` is the single command that finishes
  the public deployment once an address is funded.
- The dashboard is `GET /api/tabs/:id`; there is no browser UI yet.

## License

MIT.

---

Built for the Aevum Builder Challenge #1 (QDay × DoraHacks).