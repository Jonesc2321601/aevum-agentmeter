# AgentMeter — DoraHacks submission pack (Aevum Builder Challenge #1)

## Submitted

| Field | Value |
| --- | --- |
| Hackathon | Aevum Builder Challenge #1 (QDay), `dorahacks.io/hackathon/qday` |
| Build page | https://dorahacks.io/build/52802 |
| Submission id | 58574 (published to hackathon 2442) |
| Repo | https://github.com/Jonesc2321601/aevum-agentmeter |
| Demo video | https://jonesc2321601.github.io/media/agentmeter-demo.mp4 |
| Status | submitted; judging 12–14 Dec, demo day 15 Dec |

Deployment note: the Aevum testnet faucet is gated by a Cloudflare Turnstile challenge that cannot be
solved from an automated browser, so the live deployment to chain id 44005 is the one step that still
needs a human hand. Everything else in this pack was measured locally on an anvil chain with the same
chain id, the same tUSD8 address and the same contract bytecode, and the fork tests run against the real
tUSD8 token on the public testnet RPC.

## One-liner

**AgentMeter lets an AI agent pay for API calls out of a capped tUSD8 tab instead of one
transaction per request — and it can start paying with zero tQDAY.**

## What problem it solves

Today an agent that wants to buy an API call has three bad choices:

1. **a subscription / prepaid credit balance** — the server holds the money and can overdraw it, the agent has no on-chain proof of what it spent;
2. **an API key with an off-chain invoice** — settlement is monthly, the agent cannot budget per call, and nothing is verifiable;
3. **one on-chain transaction per call** — correct but unusable: the agent needs gas for every single request, and 100 calls = 100 transactions.

AgentMeter replaces all three with a **tab**: the agent escrows a capped amount of tUSD8
once, the metered server charges per request, and the agent can close the tab at any time
to get the unspent remainder back. Billing is bounded by the contract, not by the server's
honesty.

## How it works (30 seconds)

```
agent  ──POST /api/analyze──────────────▶ server        (no payment → 402)
agent  ──openTab(tabId, cap, price)─────▶ Meter         (cap escrowed in tUSD8)
agent  ──POST /api/analyze  x-tab: id───▶ server
                                            └─charge(tabId, requestId)──▶ Meter
agent  ──closeTab(tabId)────────────────▶ Meter         (refund of unspent cap)
```

- **One approval, one open, one close.** Per-call cost is zero transactions for the agent: the provider settles each served request on chain and pays that gas itself.
- **Bounded spend.** `charge` reverts once `charged + price × units > cap`. The server physically cannot bill past the cap.
- **No double billing.** Each `(tabId, requestId)` can be charged once, ever — retries, duplicated webhooks and replayed responses are free.
- **Gasless start.** The tab can be opened by a relayer from the payer's EIP-3009 `ReceiveWithAuthorization` signature, so a fresh agent holding only tUSD8 (no tQDAY) can be paying for calls seconds after it exists.
- **Refunds.** `closeTab` returns everything unspent; the contract's balance goes back to zero.

## What is verified, and how

| Check | Command | Result |
| --- | --- | --- |
| Unit tests | `forge test --match-contract MeterTest` | **16 passed** |
| Against the real tUSD8 | `forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info` | **2 passed** |
| Full loop, agent pays | `node service/agent.mjs 5` | 5×200 OK, 6th → `402 tab_empty`, refund on close |
| Full loop, agent has zero gas | `node service/agent-gasless.mjs 3` | agent at `0 wei` opens a tab via relayer, 3 paid calls |
| Everything at once | `bash scripts/demo.sh` (or `scripts/demo.ps1` on Windows) | forks the testnet, deploys, runs both agents |

Real transcript from the last full run (fork of Aevum testnet, chain 44005, real tUSD8 bytecode):

```
1) unpaid call -> 402 payment_required
2) token balance 100 · opening tab with cap 0.125
   tab 0x8f5f6a8c… opened in 0x321d0c01…
3) call 1 -> 200 medium · charged tx 0x0b71ec53… · remaining 0.1
3) call 5 -> 200 medium · charged tx 0x52f71aea… · remaining 0
3) call 6 -> 402 tab_empty
4) tab closed 0xf20d5ea8… · spent 0.125 tUSD8

agent   0x26b831De… (gas: 0 wei)
2) agent signed authorization offline (no gas spent): 0x3fe5b1af…
   relayer 0x3C44CdDd… opened tab 0xee3fe659… (relayer paid the gas)
3) call 1 -> 200 low · remaining 0.05
   agent still has 0 wei of gas after 3 paid calls
4) tab closed by the agent · spent 0.075 tUSD8
```

## Repo / video / live links

- Repository: `https://github.com/Jonesc2321601/aevum-agentmeter`
- Demo video: `media/agentmeter-demo.mp4` in the repo (a recording of the run above)
- Contract: `contracts/src/Meter.sol`; deploy script: `contracts/script/Deploy.s.sol`
- Service: `service/meter402.mjs`; agents: `service/agent.mjs`, `service/agent-gasless.mjs`

## Tech stack

Solidity 0.8.24 (Shanghai EVM — Aevum has no MCOPY/TSTORE/blob), Foundry 1.10.1 for tests and
deployment, OpenZeppelin `SafeERC20`, tUSD8 (EIP-3009 / EIP-712 domain `tUSD8` v`2`), Node 24 +
viem 2 for the metered server and the demo agents. No other dependencies.

## Honest limitations

- The public testnet deployment needs tQDAY from `faucet.qday.info`, which is behind a
  Cloudflare Turnstile that cannot be solved from CI, so every number above comes from a
  **fork of the live testnet** (same chain id, same tUSD8 address, same bytecode) rather than
  the public chain. `contracts/script/Deploy.s.sol` is the one command that finishes the job
  once an address is funded.
- The paywalled resource is deliberately synthetic (a deterministic risk score); the product
  being demonstrated is the payment layer.
- No TLS, no rate limiting beyond the tab cap, no dashboard UI yet (`GET /api/tabs/:id` is the
  read model).

## Why this matters for the challenge

The brief asks for a stablecoin payment flow on Aevum. AgentMeter is a payment flow built for
the customers that actually need one in 2026 — agents that buy many small things per minute —
and it uses two stablecoin-native ideas rather than a wrapped checkout: capped escrow instead
of trust in the server, and EIP-3009 signatures instead of gas for the payer.