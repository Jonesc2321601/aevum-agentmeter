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

## Live-verified behaviour

| Check | Command | Result |
| --- | --- | --- |
| Contract unit tests | `cd contracts && forge test --match-contract MeterTest` | **16 passed** |
| Real tUSD8 on testnet (fork) | `forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info` | **2 passed** |
| End-to-end, agent pays per call | `node service/agent.mjs 5` | 5 × 200, 6th call `402 tab_empty`, refund on close |
| End-to-end, agent has zero gas | `node service/agent-gasless.mjs 3` | agent with `0 wei` opens a tab via relayer, 3 paid calls |

Transcript (fork of Aevum testnet, chain 44005):

```
1) unpaid call -> 402 payment_required
2) token balance 100 · opening tab with cap 0.125
   tab 0x529cb686… opened in 0x09ee87ce…
3) call 1 -> 200 medium · charged tx 0xd1b9a4b5… · remaining 0.1
3) call 5 -> 200 medium · charged tx 0xe10e400a… · remaining 0
3) call 6 -> 402 tab_empty (tab is spent — expected on call 6)
4) tab closed 0xba780ef3… · served 5 calls · spent 0.125 tUSD8 · refunded 0 tUSD8
```

```
agent   0xabcCA7De… (gas: 0 wei)
2) agent signed authorization offline (no gas spent): 0xaa72205026fc…
   relayer 0x3C44CdDd… opened tab 0xcdad2ec4… (relayer paid the gas)
3) call 1 -> 200 low · remaining 0.05
   agent still has 0 wei of gas after 3 paid calls
4) tab closed by the agent · refunded 0 tUSD8 · spent 0.075 tUSD8
```

## Quickstart

```bash
# contracts
cd contracts
forge test                                    # 16 unit tests, no network
forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info   # against real tUSD8
forge script script/Deploy.s.sol:DeployMeter --rpc-url https://rpc-test.qday.info --private-key $PK --broadcast

# the whole loop locally, in one command (forks the testnet, deploys, runs both agents)
bash scripts/demo.sh
```

Or run the pieces by hand:

```bash
cd service && npm install
METER=0x… TOKEN=0x… RPC_URL=http://127.0.0.1:8546 node meter402.mjs   # the metered API
METER=0x… TOKEN=0x… API=http://127.0.0.1:8402 node agent.mjs 5        # an agent that pays
METER=0x… TOKEN=0x… API=http://127.0.0.1:8402 node agent-gasless.mjs  # an agent with no gas
```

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
  src/Meter.sol              the tab primitive
  src/mocks/MockUSD8.sol     6-decimal, EIP-3009 stand-in for local demos
  test/Meter.t.sol           16 unit tests
  test/fork/MeterFork.t.sol  the same flows against the real tUSD8
  script/Deploy.s.sol        deployment to chain 44005
service/
  meter402.mjs               metered HTTP API (402 + on-chain settlement)
  agent.mjs                  demo agent: 402 → open tab → paid calls → refund
  agent-gasless.mjs          demo agent: EIP-3009 signature + relayer, zero gas
scripts/demo.sh              one-command end-to-end run
```

## What is not done yet

- The API is HTTP + JSON over stdlib `node:http`; no TLS, no reverse proxy, no rate limiting beyond the tab cap.
- The demo's paywalled resource is synthetic.
- A real deployment on chain 44005 needs tQDAY from `faucet.qday.info`; the faucet is Cloudflare-Turnstile
  gated and cannot be claimed from CI, so every number above was produced against a **fork of the live
  testnet** (same token bytecode, same chain id, same tUSD8 address) instead of the public chain.
- The dashboard is `GET /api/tabs/:id`; there is no UI yet.

## License

MIT.

---

Built for the Aevum Builder Challenge #1 (QDay × DoraHacks).
## Getting the Solidity dependencies

`contracts/lib` is not vendored. On a fresh clone:

```bash
cd contracts
forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts --no-commit
forge test --match-contract MeterTest          # 16 tests
```

Pinned versions used for the numbers in this README: forge-std v1.9.4,
openzeppelin-contracts v5.0.2, solc 0.8.24, evm_version shanghai.
