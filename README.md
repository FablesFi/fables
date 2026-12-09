# Fables

Fables is a market-aware ve(3,3) decentralized exchange built on Uniswap v4, live on Robinhood Chain (chain id 4663).

This repository holds its Uniswap v4 hooks. Each hook prices swaps with a dynamic fee and holds an LP ledger: LPs deposit
through the hook, receive ERC-6909 receipts 1:1 with liquidity, and can stake them for gauge emissions. One hook serves many
pools.

## Contracts

| Build | Hook flags | What it does |
|---|---|---|
| `FablesHook` | `beforeInitialize`, `beforeSwap` (0x2080) | Fee per swap direction, set within admin bounds; optional sender discounts and continuation fee. ERC-20 pools. |
| `FablesHookETH` | 0x2080 | `FablesHook` that also serves pools whose currency0 is native ETH. |
| `FablesHookExclusive` | + `beforeAddLiquidity` (0x2880) | `FablesHook` where liquidity can only be added through the ledger. |
| `FablesHookETHExclusive` | 0x2880 | Both of the above. |
| `FablesStableHookLite` | 0x2080 | Uniswap StablePair fee around a reference price. |
| `FablesStableHookLiteExclusive` | 0x2880 | `FablesStableHookLite` where liquidity can only be added through the ledger. |

No hook uses return-delta flags, remove-liquidity or donate callbacks, or `hookData`.

`FF` in function and event names (`setFFFeeSink`, `ffFeeSink`, `distributorFF`, `FFFeeSinkSet`) refers to the FABLES token.

```
src/
  FablesHook*.sol, FablesStableHookLite*.sol  deployable builds
  base/FablesHookCore.sol                     PoolManager handle, configured-pool marker
  base/FablesFeeEngine.sol                    fee categories, pool config, pokes, discounts, continuation fee
  base/FablesFeeFull.sol                      assembly beforeSwap entry
  base/FablesStableFee.sol                    StablePair fee state and config
  base/FablesLedgerV2.sol, LedgerTypesV2.sol  LP ledger (ERC-6909 receipts, staking, fee accounting, claim fee)
  base/FablesNativeETHV2.sol                  native-ETH support
  base/FablesExclusiveLiquidityV2.sol         ledger-only liquidity gate
  libraries/PoolWordLib.sol, FeeRef.sol       packed pool word; reference fee resolution (the assembly must match it)
  libraries/DiscountLib.sol                   discount entries and Bloom pre-filter
  libraries/LedgerLibV2.sol                   ledger accounting and unlock callbacks
  libraries/StableFeeCalculation.sol          Uniswap StablePair fee math (verbatim, MIT)
  vendor/solady/                              Solady FixedPointMathLib (verbatim, MIT)
```

## Audit scope

All of `src/` except the verbatim third-party files: 2,800 lines of code (comments and blank lines removed) in 18 files.

| file | nSLOC |
|---|---:|
| `src/base/FablesLedgerV2.sol` | 619 |
| `src/base/FablesStableFee.sol` | 479 |
| `src/libraries/LedgerLibV2.sol` | 457 |
| `src/base/FablesFeeEngine.sol` | 339 |
| `src/base/FablesFeeFull.sol` (assembly `beforeSwap` entry) | 177 |
| `src/libraries/FeeRef.sol` | 163 |
| `src/libraries/PoolWordLib.sol` | 112 |
| `src/FablesStableHookLite.sol` (assembly swap entry) | 109 |
| `src/libraries/DiscountLib.sol` | 89 |
| `src/base/LedgerTypesV2.sol` | 82 |
| `src/base/FablesNativeETHV2.sol` | 65 |
| `src/FablesHookETH.sol` | 22 |
| `src/base/FablesHookCore.sol` | 21 |
| `src/FablesHookETHExclusive.sol` | 18 |
| `src/base/FablesExclusiveLiquidityV2.sol` | 17 |
| `src/FablesHookExclusive.sol` | 12 |
| `src/FablesStableHookLiteExclusive.sol` | 12 |
| `src/FablesHook.sol` | 7 |

Identity check only (verbatim copies, MIT): `src/libraries/StableFeeCalculation.sol` (91 nSLOC, Uniswap
v4-hooks-public @ e4eabe5) and `src/vendor/solady/` (Solady FixedPointMathLib v0.1.26).

Out of scope: `test/`, `lib/` (Uniswap v4 core, OpenZeppelin, forge-std), the external contracts the ledger is wired to
(the ve(3,3) distributor, ballot gate and fee sink), deployment scripts and the off-chain keeper.

## Roles

Access control is an OpenZeppelin `AccessManager`. Hooks are immutable (no proxy, no upgrade).

| Role | Can | Cannot |
|---|---|---|
| ADMIN | configure pools and fee bands, set sinks and the claim fee, grant roles | move LP principal, set a fee above 10%, un-configure a pool |
| FEE_POKER | move each side's fee within [max(floor, 50% of base rounded down to whole pips), min(pool cap, category cap)] for at most 72 h, raising at most one step per 60 s; turn the continuation fee (a surcharge of at most 25 bp, within the pool cap) on or re-anchor it, only at a tick inside the range the call gives and by its deadline, or off | leave those bounds |
| PAUSER | pause deposits, claims, stakes, transfers and revenue sweeps for up to 7 days per call; clear pokes; switch off the continuation fee; revoke discounts | pause `withdraw` or `unstake` |
| DISCOUNT_ADMIN | list senders for a discount that never raises a fee or goes below the floor | raise any fee |
| REVENUE_OPS | set the claim fee, at most 20% of LP fees | touch principal |
| SEEDER | initialize a pool the admin has configured (FablesHook builds), at the price it passes | configure pools or change existing ones |
| STABLE_KEEPER | on the stable builds: move a pool's reference by about 0.1% at most per minute (a price ratio of at least 0.999 to the current reference); set its minimum fee (at most 65,535 pips) | move funds or change any other setting |

Role-to-function bindings are AccessManager configuration set at deployment; ADMIN can change them.

## Properties

- The LP fee is never above the pool cap and never above 10% (100,000 pips) on any build.
- The fee a swap pays equals what `feeFor` quotes for the same state and router (`currentFee` quotes it without a discount).
- `withdraw` cannot be blocked by any role, pause or configuration.
- The ledger never owes more than it holds; fees earned before a deposit, stake or transfer cannot be taken by the newcomer.
- Only the hook can initialize its pools; on the Exclusive builds only the ledger can add liquidity.

## Assumptions and known behaviours

- **Trusted:** the Uniswap v4 PoolManager, which holds all funds, and its behaviour as-is (for example its per-tick liquidity
  limits); OpenZeppelin; Robinhood Chain; the chain's protocol-fee controller, which may add up to 0.1% per side on top of the LP fee.
- **Token issuers:** a withdrawal or claim pays both tokens of a pool in one transaction. While an issuer pauses a token, exits
  that move a non-zero amount of it wait until it is unpaused.
- **Unsupported tokens:** fee-on-transfer, rebasing, and tokens whose supply can exceed 2^127 units.
- **Unlocks:** every ledger function opens its own PoolManager unlock; call it directly, not from inside another unlock.
- **Role calls:** every role setter writes the values its caller signs (a fee, a duration, a reference, a minimum) and
  re-checks all of its bounds when it executes, so a signed call that executes late (for example a Safe execution that
  reverted, which keeps its nonce until the Safe executes another transaction) changes only when those values apply,
  never what they are or how far they can go. The one role call whose effect depends on the pool price, switching the
  continuation fee on (it re-anchors at the current tick; `configureCF`'s anchor, set only while it is off, is replaced
  then), therefore takes tick bounds and a deadline. Role holders that are Safes submit with `safeTxGas` above 0, so a
  failed call spends its nonce.
- **Direct liquidity** (`FablesHook`, `FablesHookETH`, `FablesStableHookLite`): anyone can also add liquidity directly through the
  PoolManager. Those positions share swap fees pro rata (including just-in-time liquidity), get no receipts, pay no claim fee and
  are not stopped by a pause.
- **Continuation fee:** a soft surcharge on swaps that extend the move since its anchor (mode 0; a trader can avoid it by
  first trading back) or that reverse it (mode 1). The rate is read from the price before the swap and applies to the
  whole swap, so a swap that starts at the anchor pays no surcharge, and in mode 1 a move back to the anchor in N swaps
  pays about `(N + 1) / 2N` of the one-swap surcharge while the surcharge is below `cfCap`. Mode 1 therefore also takes
  slopes above 1.0, up to a flat surcharge of `cfCap` from the first tick past the dead band (`kQ8 = 65535`), which a split
  does not reduce; use it with a dead band, since any move past the band then makes the next swap back pay `cfCap`. With
  either setting a swap that runs into the band or past the anchor is charged on all of it, and cutting it there avoids
  that part. The anchor follows the price with a fade time `tau`, updated at most
  once per `period`; if no swap updates it for min(255 s, 5 x tau) it snaps to the price, so on a quiet pool a fade time
  above 51 s ends abruptly at 255 s.
- **Continuation fee settings:** the anchor update reads the price at one instant and weights it with the whole time since
  the last update, so with a `period` that is long against `tau` the anchor follows single readings (63% of the weight at
  `period = tau`); keep `period <= tau / 4` (at most 22% per reading) unless that is intended. A price move smaller than
  the swap fee is not traded back by arbitrage, so with a dead band narrower than the swap fee in ticks, a price held
  inside the fee for about `tau` moves the anchor and makes one direction pay the surcharge. It costs the swap fees on
  the move, which go to LPs, and the surcharge stays within `cfCap` and the pool cap.
- **Discounts** are keyed on the PoolManager caller (the router). `currentFee` is the fee without a discount; a quoter
  gets the exact fee a router pays with `feeFor(poolId, zeroForOne, router)` (stable builds: `feeFor(key, zeroForOne,
  router)`), where `router` is the contract that calls `PoolManager.swap`.
- **Claim fee:** charged at no more than the lowest rate in force since a range's last sync. Its recipient is hook-wide:
  `setClaimFee` on any pool sets it for every pool.
- **Sinks** (distributor, FABLES fee sink, claim-fee recipient) are chosen by ADMIN. A sink change first pays the
  current sinks the booked pots of the currencies listed in `settleFirst`; everything else, including fees not yet synced
  into the ledger, is paid to the sinks set when it is swept. Native revenue is paid in WETH.
- **Rounding** favours the pool: fee splits never credit more than was collected. Holder accruals round down, the staked
  cut carries its remainder to the next collection, and the claim fee rounds down in LPs' favour; remainders under one
  base unit per collection or settle stay in the hook.
- **Stable fee** (Uniswap's StablePair design): each pool has a reference price, and swaps that move the price away from it
  pay less than swaps that move it back. Inside the pool's optimal band both pay a small fee. Outside it, swaps away pay 0 and
  swaps back pay a fee that starts high and falls every block. Once it has fully fallen, a swap back still pays at least
  the gap to the reference for gaps up to about `(1 + 100 / targetMultiplier)` times the optimal band (2x at 100, 3x at
  50), and never less than the minimum fee, so inside that zone bringing the price back does not pay for a trader
  without a discount. Our changes: the fee is capped at 10%; once the price ratio to
  the reference is below 0.9, the level the falling fee settles at is held at no less than its value at 0.9, so the fee
  is never below StablePair's (capped at 10%) and can be above it, there and while it falls after such a move; the
  reference can move by about 0.1% at most per minute (a price ratio of at least 0.999)
  (`updateReferencePrice`, which restarts the falling fee); and a pool can set a minimum fee that every swap pays
  (`setMinimumFee`, default 0 = no minimum; no discount goes below it; lowering it restarts the falling fee).
  Quote with `getFee`, `currentFee` or `feeFor`: an off-chain StablePair model must also apply that floor and the
  minimum, and treat a lowering `MinimumFeeSet` as a fee-state reset, like `FeeConfigUpdated`.
- **Stable fee where liquidity ends:** a block's fee is set from the pool price before the block's first swap (as in
  StablePair). Where no liquidity is left beyond the price on the side away from the reference, a swap with a price
  limit further out moves the price without trading anything, at no cost, and from the next block swaps back pay the fee
  of that price, up to the 10% cap, on the liquidity nearer the reference. The same kind of swap moves the price back,
  which restarts the falling fee. With `targetMultiplier` at 100 the fee then falls until swaps back pay again, unless the
  move is repeated; below 100 it settles at a level set by the parked price, so swaps back can stay unprofitable until
  the price is moved back. Liquidity beyond the price makes such a move trade against it, at a cost in proportion. No
  principal or booked fee is affected, and swaps away from the reference are priced as before.
- **LP receipts (ERC-6909):** a transfer of 0 reverts; staked receipts must be unstaked before they move (transferable =
  `balanceOf - userPosition(...).staked`); transfers stop during a pause and during any ledger call (for example inside a native-ETH refund), approvals do
  not; a transfer to `address(0)` succeeds and those shares can no longer be withdrawn.

## Build and test

Tests live in `test/` (one README per folder): `unit`, `invariant`, `differential` (assembly entry vs its Solidity twin;
stable fee vs Uniswap's StablePair), `regression`, `fullcycle`, `gas`, `fork` (Robinhood Chain), `halmos` (run with halmos), `external` (OpenZeppelin
uniswap-hooks invariants and an ERC-6909 conformance suite, adapted) and `olympix` (skeletons for Olympix unit-test
generation). The suite runs on Foundry v1.9.0 (v1.7.1 passes too).

```bash
git submodule update --init --recursive
forge build
forge test
# Robinhood Chain fork tests (skipped unless set; the pinned block needs an archive node,
# otherwise add RC_FORK_BLOCK=<recent block>):
RC_RPC_URL=<url> forge test --match-path "test/fork/**" --isolate -vv
# coverage (plain `forge coverage` turns the optimizer off, which the assembly builds cannot compile; the excluded tests
# check gas budgets or run near the block gas limit, both inflated by coverage instrumentation):
forge coverage --ir-minimum --no-match-test "test_gas_|test_fee1pip_conservationHoldsAcrossMicroCycles"
```

The coverage tool does not attribute inline assembly, so it under-reports `src/base/FablesFeeFull.sol` and
`src/FablesStableHookLite.sol` (their assembly swap entries are checked against Solidity twins by `test/differential`)
and the verbatim `StableFeeCalculation.sol` and `vendor/` files.

Compiler: solc 0.8.26, EVM cancun, optimizer 200 runs, `bytecode_hash = "none"`.

## License

BUSL-1.1 (see `LICENSE`), converting to GPL-2.0-or-later on 2028-10-24. Code derived from third-party MIT sources stays MIT:
`src/libraries/StableFeeCalculation.sol` and `src/base/FablesStableFee.sol` (Uniswap StablePair), `src/vendor/` (Solady), and test
files marked MIT (see `licenses/MIT_LICENSE`).

## Status and security

Audited by Sherlock (November to December 2026): no High or Medium severity issue, seven Low/Info, all resolved or
acknowledged. Report: [`security/audits/`](security/audits/). Report security issues privately to security@fables.fi. Automated pre-audit reports and
their resolution: [`security/pre-audits/`](security/pre-audits/).
