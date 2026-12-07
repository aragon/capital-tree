# Components

What each component does, what it checks and its caveats. The [README](../README.md#components)
covers how budgets, actions and splitters fit together.

- **Budgets**: [`StreamBudget`](#streambudget), [`BalanceBudget`](#balancebudget), [`MerkleClaimBudget`](#merkleclaimbudget)
- **Action**: [`OpenFillAction`](#openfillaction)
- **Leaves**: [`TransferAction`](#transferaction), [`TransferToBeneficiaryAction`](#transfertobeneficiaryaction), [`BurnAction`](#burnaction), [`KeepAction`](#keepaction), [`VaultDonateAction`](#vaultdonateaction)
- **Splitter**: [`WeightSplitter`](#weightsplitter)
- **All components**: [Tokens](#tokens)

## StreamBudget

Budget · [`src/budgets/StreamBudget.sol`](../src/budgets/StreamBudget.sol) · settings in
[`metadata/components/StreamBudget.json`](../metadata/components/StreamBudget.json)

A stream that doesn't jump when the DAO is funded, built for Dutch auctions where a jump in the
offer would be taken by a filler in the same block. The one exception is an
[outflow nothing recorded](#outflows-by-another-path). It pays from the DAO's own balance; its
commit restarts it from zero.

```
available = min(baseAmount + rate × (now − baseTimestamp), lastSeenBalance, daoBalance, maxBudget)
```

The amount is capped at `lastSeenBalance`, the DAO balance seen at the last checkpoint or
`sync()`, and a deposit doesn't move that until the next sync. While the DAO is short, the amount
stops growing instead of building up a backlog, and after a deposit and a `sync()` it resumes from
where it stopped.

The chart streams 10 per day from a DAO holding 30, with a deposit of 100 and a `sync()` on day 6.
The amount stops at 30 while the DAO is short and resumes from 30 after the sync.

```mermaid
xychart-beta
    title "Available amount, 10 per day, DAO holds 30 until day 6"
    x-axis "day" [0, 1, 2, 3, 4, 5, 6, 7, 8]
    y-axis "available" 0 --> 60
    line [0, 10, 20, 30, 30, 30, 30, 40, 50]
```

### Calls

| Call                                                    | Who                          | Effect                                                                                                                                  |
| ------------------------------------------------------- | ---------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `sync()`                                                | `SYNC_PERMISSION_ID`         | Carries the current amount forward and records the DAO balance. Never raises the amount.                                                |
| `writeCheckpoint()`                                     | `CHECKPOINT_PERMISSION_ID`   | Restarts from zero. The first call, in the install proposal, starts the stream. The plugin runs it through the DAO after every trigger. |
| `setRate` | `SET_RATE_PERMISSION_ID` | Syncs first and keeps accrued availability. Changes amount per epoch and epoch duration; `amountPerEpoch` ≤ `type(uint128).max`. |
| `setMaxBudget` | `SET_BUDGET_PERMISSION_ID` | Syncs first. A lower cap cuts availability at once; 0 removes the cap. |

Unless an [outflow went unrecorded](#outflows-by-another-path), a deposit does not lift the recorded
balance limit until a sync or checkpoint records it. The DAO holds `SYNC_PERMISSION_ID`, so a
proposal that brings revenue in can end with a `sync()` action, and the recipes grant it to the
manager. `setRate()` and `setMaxBudget()` also sync internally, even when called with unchanged
values; their callers do not need a separate `SYNC` grant. A checkpoint records the balance too,
but resets accrued availability to zero.

Sync isn't open to anyone: inside another flow's fill the DAO briefly holds the filler's payment,
and a sync at that moment would record a balance the DAO never keeps. Consider the setter and
checkpoint paths as well when deciding who may record that balance.

### Delegation and spending limits

`maxBudget` limits the amount available for one trigger, not spending over a day or over the
stream's lifetime. After each fill, availability starts growing again. A holder of `SET_RATE`
can raise the rate so repeated fills rapidly spend the DAO's entire balance of the streamed
token without changing `maxBudget`. Keeping `SET_BUDGET` with governance does not impose a
cumulative spending limit on the rate operator.

For an OpenFill flow, `SET_FILL` also controls the price accepted and can reset the whole stream,
as described [below](#openfillaction). Treat rate, fill, and budget setters as economically
significant powers when delegating them to an operator or bot. The separate permission IDs
control which functions can be called; they do not enforce a spending schedule, a market-price
floor, or exclusive access to syncing. The standard recipes grant all of them to the manager.

### Start

Nothing accrues until the first checkpoint, so the stream doesn't grow while the installation is
voted on. The install proposal starts it with `writeCheckpoint()` right after applying the
installation. A proposal without that action installs a flow that pays nothing until a later
checkpoint, never one with a backlog. Any holder of `CHECKPOINT_PERMISSION_ID` can write that
checkpoint. An [`OpenFillAction`](#openfillaction) holds the permission but never starts the
stream: changing its demand before the start leaves the stream unstarted.

### Pause

Pausing the plugin doesn't stop the stream's clock. On unpause, what accrued while paused is
available at once, up to the cap: in an auction, a filler takes it at the worst price. To resume
from zero, unpause and call `writeCheckpoint()` in the same DAO proposal (the DAO holds CHECKPOINT,
and can grant itself PAUSE).

### Outflows by another path

Only a sync (including one performed by a setter) or a checkpoint records a fall in the DAO
balance. If another proposal or flow moves the token out and neither follows, the curve keeps
growing behind the live balance, and when funds
come back the amount jumps to what accrued meanwhile, bounded by the balance seen at the last
checkpoint or sync and by the cap. In an auction, a filler takes that jump at the worst price; an
uncapped stream pays it at once. A sync when the funds come back doesn't undo it, so **every
proposal that moves the stream's token out of the DAO must end with a `sync()` action.**

The reverse is safe for the DAO: a sync while the balance is briefly low restarts the curve lower,
which slows the stream but never speeds it up.

## BalanceBudget

Budget · [`src/budgets/BalanceBudget.sol`](../src/budgets/BalanceBudget.sol) · settings in
[`metadata/components/BalanceBudget.json`](../metadata/components/BalanceBudget.json)

The DAO's whole balance of a token, with nothing to commit. The root receives
all of it, so the tree decides where every token goes.

## MerkleClaimBudget

Budget · [`src/budgets/MerkleClaimBudget.sol`](../src/budgets/MerkleClaimBudget.sol) · settings in
[`metadata/components/MerkleClaimBudget.json`](../metadata/components/MerkleClaimBudget.json)

Cumulative Merkle distribution. Each leaf is `(account, cumulative amount)`, in OpenZeppelin's
StandardMerkleTree format, and an account can claim `cumulative − claimed` at any time. A new root
raises the cumulative amounts for the next round.

- **Budget data**: `abi.encode(account, cumulative, proof)`. Only the account itself can claim,
  and it picks where the payout goes in the data of the
  [`TransferToBeneficiaryAction`](#transfertobeneficiaryaction) node.
- **Available**: what the account is owed, so the tree can split it, swap it or take a fee before a
  `TransferToBeneficiaryAction` pays it out.
- **Records** the claim with `recordClaim` when the budget commits, after the whole tree ran, so it
  rolls back with the flow. The budget requires `RECORD_CLAIM_PERMISSION_ID` for the DAO, which the
  setup grants.
- **Settings**: `setRoot` (`SET_BUDGET_PERMISSION_ID`). Whoever holds it can direct payouts up to the
  DAO's balance of the token.
- **One flow per instance**: a second flow on the same budget could pay a claim again from a node's
  callback before the first one records it.

One claim per trigger.

## OpenFillAction

Action · [`src/actions/OpenFillAction.sol`](../src/actions/OpenFillAction.sol) · settings in
[`metadata/components/OpenFillAction.json`](../metadata/components/OpenFillAction.json)

A take-it-or-leave-it swap priced as a Dutch auction. It offers its whole input of token A, and
the DAO demands a flat `demandPerFill` of token B for it. Fed by a stream that grows from zero, the
price obtained, `demandPerFill / offered`, worsens as the offer grows. The action has no cap of its
own: the stream's `maxBudget`, times the node's share of it, is the most it can offer, so it sets
the worst price. `script/Recipes.sol` refuses an OpenFill recipe whose stream has no cap. Whoever
finds the trade worth it first calls `trigger()` and fills it.

- **Depends on** its budget, which must be a [`StreamBudget`](#streambudget): the action restarts
  it whenever its demand changes.
- **Moves**: offers its whole input of A and outputs `demandPerFill` of B to its children.
  On a node marked `forwardSurplus`, the children get all the B the filler sent instead.
- **Placement**: anywhere. Below a branch, its input is its share of the budget (see "Grants and
  an auction" in the [README](../README.md#example-flows)); below an action, whatever that action
  passes on. Every node of the flow then waits for a fill, and changing the demand restarts the
  whole budget, not just the auction's share.
- **Checks**: the DAO received at least `demandPerFill` of B, or the whole trigger reverts.
- **Tokens**: the batch ends by approving zero of A to the filler, see [Tokens](#tokens).
- **Settings**: `setDemandPerFill` (`SET_FILL_PERMISSION_ID`) restarts a started auction, so
  the action requires `CHECKPOINT_PERMISSION_ID` on its budget, which the setup grants. The
  caller does not need its own checkpoint permission. Even setting the same demand resets the
  whole stream's accrued availability to zero and records the DAO balance; frequent updates can
  keep delaying fills and payouts to every branch sharing that budget. Funds remain in the DAO,
  and the stream's rate and cap do not change.
- **Delegation**: `SET_FILL` can lower demand to a very small positive amount, allowing the offered
  tokens to be sold for very little if the rest of the flow's checks pass. There is no enforced
  market-price floor. The stream's `setMaxBudget` also moves the worst price: raising the cap
  lowers it. A fixed cap alone therefore does not protect the exchange rate from a fill operator.
- **Leaving a flow**: `setFlow` doesn't revoke that permission. A proposal that drops the action
  and keeps its stream should revoke it, or a demand change on the dropped action still restarts
  the stream.

```mermaid
sequenceDiagram
    autonumber
    actor Filler
    participant Plugin as CapitalTreePlugin
    participant DAO
    participant TokenA as Token A
    participant Fill as OpenFillAction

    Filler->>Plugin: trigger("", [fillerData, ...])
    Plugin->>Fill: build(filler, fillerData, input)
    Fill-->>Plugin: offer X of A for D of B
    Plugin->>Fill: preconditions(filler, fillerData, input, output)
    Fill-->>Plugin: DAO's balance of B before
    Plugin->>DAO: execute
    DAO->>TokenA: approve(filler, X)
    DAO->>Filler: fillOffer(A, X, B, D, fillerData)
    Filler->>TokenA: transferFrom(DAO, filler, X)
    Filler->>DAO: send D of token B
    DAO->>TokenA: approve(filler, 0)
    Plugin->>Fill: postconditions: DAO holds ≥ balance before + D
    Note over Plugin: balance check, then the children share D (all the B that arrived, with forwardSurplus)
```

### Fillers

The filler is the contract that calls `trigger()`, and it implements `IFiller.fillOffer`. The
trigger takes empty budget data and a per-node `bytes[]`.

`GenericFillSolver` ([`src/solvers/GenericFillSolver.sol`](../src/solvers/GenericFillSolver.sol))
is a minimal filler, deployed per plugin. Its `authorized` operator calls `trigger(nodeData)`,
which triggers the plugin with empty budget data. When the DAO calls `fillOffer`, the solver runs
the batch of calls encoded as `Action[]` in its node data: typically pull the offered A from the
DAO, swap it for B through a router, send `demandPerFill` of B to the DAO, and `sweep` what's left
to the operator. Only the DAO can call `fillOffer`, and only while the solver's own `trigger`
runs, so nothing else the DAO executes can make it run a batch. Only the operator (or the solver
itself, inside a batch) can call `sweep`. It checks nothing else, and it sends no ether with its
calls; a solver that wants more guarantees implements its own.

`test/solvers/OpenFillLocal.t.sol` runs it offline against a local router
(`script/open-fill/DeployLocal.s.sol`). `just fork-tests` runs `test/solvers/OpenFillFork.t.sol`
on a mainnet fork against live aggregator quotes, with the keys listed in
`script/open-fill/vars.yaml`; `just fork-tests false` skips the live quote APIs. See
[`script/open-fill/README.md`](../script/open-fill/README.md) for the scripts.

## TransferAction

Leaf · [`src/actions/TransferAction.sol`](../src/actions/TransferAction.sol) · settings in
[`metadata/components/TransferAction.json`](../metadata/components/TransferAction.json)

Sends its whole input to a fixed recipient and outputs nothing.

- **Check**: the recipient's balance rose by the amount. This catches tokens that return `false`
  instead of reverting. Fee-on-transfer and rebasing tokens fail it by design.
- **Recipient**: set at initialization, with no setter. Changing it means a new flow (`setFlow`).

## TransferToBeneficiaryAction

Leaf · [`src/actions/TransferToBeneficiaryAction.sol`](../src/actions/TransferToBeneficiaryAction.sol) · settings in
[`metadata/components/TransferToBeneficiaryAction.json`](../metadata/components/TransferToBeneficiaryAction.json)

Sends its whole input to the address in its node data, picked by the caller, and outputs nothing.

- **Check**: the beneficiary's balance rose by the amount. This catches tokens that return `false`
  instead of reverting. Fee-on-transfer and rebasing tokens fail it by design.
- **Who picks the address**: the caller. Use it only where the caller may direct the funds: under a
  [`MerkleClaimBudget`](#merkleclaimbudget) (only the claiming account can trigger) or on a flow
  whose trigger is restricted. On a flow anyone can trigger with a stream or balance budget, anyone
  could pay themselves.

## BurnAction

Leaf · [`src/actions/BurnAction.sol`](../src/actions/BurnAction.sol) · settings in
[`metadata/components/BurnAction.json`](../metadata/components/BurnAction.json)

Calls `burn(amount)` on its input token, which must be an `ERC20Burnable`, and outputs nothing.

- **Check**: the DAO's balance dropped by the amount.

## KeepAction

Leaf · [`src/actions/KeepAction.sol`](../src/actions/KeepAction.sol) · settings in
[`metadata/components/KeepAction.json`](../metadata/components/KeepAction.json)

Does nothing: its input stays in the DAO. Every branch must end in a leaf, so keeping funds is an
explicit choice in the tree.

## VaultDonateAction

Leaf · [`src/actions/VaultDonateAction.sol`](../src/actions/VaultDonateAction.sol) · settings in
[`metadata/components/VaultDonateAction.json`](../metadata/components/VaultDonateAction.json)

Donates its whole input to a fixed vault and outputs nothing. `donate()` raises the vault's assets
without minting shares, so the vault's existing holders get the value; the DAO gets no position.

- **Check**: the input token is the vault's asset, and the vault's total assets rose by at least
  the amount.
- **Trust**: the vault is trusted, and only vaults that count a donation in their assets
  immediately are supported.
- **Tokens**: the batch ends by approving zero of the asset to the vault, see [Tokens](#tokens).
- **Timing**: the whole input lands at once, when the trigger caller chooses. An account that
  deposits just before and withdraws just after takes a share of the donation. Use a vault that
  makes this unprofitable, for example one that releases donations over time.

[`docs/avkat-buyback.md`](avkat-buyback.md) walks through a buyback that donates to avKAT.

## WeightSplitter

Splitter · [`src/splitters/WeightSplitter.sol`](../src/splitters/WeightSplitter.sol) · settings in
[`metadata/components/WeightSplitter.json`](../metadata/components/WeightSplitter.json)

Splits a branch's output by fixed weights: one weight per child, in the node's child order, each
non-zero, summing to 1,000,000.

- **Rounding**: the remainder goes to the largest weight (the first one on a tie). A child whose
  share rounds down to 0 reverts the trigger, unless it's marked `skipWhenEmpty`.
- **Child count**: `childCount()` is the number of weights, so weights for another number of
  children fail `setFlow` (`InvalidSplitter`).
- **Settings**: `setWeights` (`SET_SETTINGS_PERMISSION_ID`, which the recipes grant to the manager)
  keeps their number (`WeightCountChanged`): the children only change with `setFlow`.

## Tokens

The components are built for ERC20 tokens that revert when a call fails. Native ETH isn't
supported.

- **Approval of zero**: `OpenFillAction` and `VaultDonateAction` approve the spender for the
  amount and approve zero when they finish. A token that rejects an approval of zero (BNB on
  Ethereum) reverts every trigger of a flow that offers or donates it, until `setFlow` replaces
  the node.
- **Standing allowances**: an allowance the DAO already gave to the filler or the vault is
  overwritten and left at zero. A token that rejects a change from one non-zero allowance to
  another (USDT) reverts the trigger while that allowance stands, so the DAO clears it first.
- **Approvals that return `false`**: not supported. The allowance could stay in place after the
  node.
- **Fee-on-transfer and rebasing tokens**: the transfer leaves fail their check by design (see
  [`TransferAction`](#transferaction)).
