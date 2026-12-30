# Lean ERC-7683 Intents

Check that each payout in an ERC-7683 settlement batch has its own matching delivery under the modeled resolver.

[简体中文](README.zh-CN.md) · [Interleaved settlement](#interleaved-settlement) · [Replay a proof](https://github.com/shencebebetterme/LeanFactory/blob/main/PROJECTS.md#lean-erc7683) · [LeanFactory](https://github.com/shencebebetterme/LeanFactory)

> **Chain 1 and chain 137 each have an order numbered 42. Both payouts cite the same delivery receipt and still pass individual checks.**

A relay that looks up receipts by order number alone can select the wrong delivery. Before releasing a batch, match each payout to an earlier delivery for the same source chain, escrow and order ID.

## Same transfers, different verdicts

With [Lean 4.35.0](lean-toolchain), Lake and Python 3.9+ installed, replay the local EVM captures offline from the repository root. The verifier uses the Python standard library. No wallet or blockchain node is needed.

```sh
lake build
python3 -S scripts/check_batch.py examples/batch/interleaved.json \
  --verify examples/proofs/interleaved.lean

# Counterexample, expected exit 1
python3 -S scripts/check_batch.py examples/batch/reused.json \
  --verify examples/proofs/reused.lean
```

| Recording and proof | Order 42 on chain 1 cites | Order 42 on chain 137 cites | `distinctClaims` | Exit |
| --- | --- | --- | ---: | ---: |
| [Original](examples/batch/interleaved.json) · [proof](examples/proofs/interleaved.lean) | Call 6 | Call 8 | 3 | 0 |
| [Reused](examples/batch/reused.json) · [refusal](examples/proofs/reused.lean) | Call 6 | Call 6 | 2 | 1 |

Both batches contain three orders and report `individual` as `true`. Only `rows[5].claim` changes. The [batch checker](scripts/check_batch.py) reports `foreignDelivery` at zero-based row 5. Its `conflict.earlierPayment` points to row 4, which already cited call 6 on chain 10.

The last command exits 1 after checking the refusal proof. Exit 2 signals an input, certificate or tool error. The refusal uses the [Lean settlement rules](Intents/Batch.lean) to prove that this batch violates `Settlement`. Applying the conclusion to the run assumes complete, truthful records. Call numbers are local to each run. Cross-chain authentication needs a separate check.

## Run locally

Check orders under one ERC-7683 resolver profile in Lean 4. Replay the resolver exchange, delivery, payment and refund history offline. Lean verifies the selected recipient and checks escrow accounting after each event.

[Accepted record](examples/filled.json) · [Counterexample](examples/wrong-recipient.json) · [Settlement proofs](Intents/Settlement.lean)

With Lean 4.35.0, Lake and Python 3.9+ installed, the default suite needs no network, wallet or keys.

```sh
./scripts/check.sh
lake exe intents examples/filled.json
# {"accepted":true,"fills":1,"orderId":"42","outcome":"fulfilled","paid":"101","refunded":"9"}

lake exe intents examples/wrong-recipient.json
# {"accepted":false,"eventIndex":2,"phase":"paymentDue","reason":"invalidTransition"}

lake exe intents --resolve examples/order.json
```

The last command generates a synthetic JSON-RPC `eth_call` and its ABI result, plus the assumptions to review. It does not contact an RPC endpoint. The default mode checks an entire record. Acceptance means a valid completed history. The separate `outcome` field distinguishes fulfillment, abort and expiry. Omit the filename for one JSON object per input line. Exit codes are 0 for success, 1 for a rejected order or history, and 2 for malformed input or usage. A batch returns its highest code. Event indices start at zero.

| Record | Expected result |
| --- | --- |
| [filled](examples/filled.json) | Delivered at the inclusive upper bound, paid 101, refunded 9 |
| [aborted](examples/aborted.json) | Authorized revert, no payment, full refund |
| [expired](examples/expired.json) | Final no-fill observation after the deadline, full refund |
| [wrong recipient](examples/wrong-recipient.json) | Rejected at payment despite balanced amounts |
| [double refund](examples/double-refund.json) | Rejected after the first refund closed the order |

## Balanced amounts, wrong recipient

A solver delivers 1,000 units on chain 10. The order on chain 1 has 110 units in escrow and quotes a minimum payment of 101. The solver chooses a payment address that differs from its transaction sender.

Paying 101 to the wrong address and returning 9 to the maker still balances the books. The checker rejects that record because the payment must use the same recipient selected before delivery. It also checks the resolver exchange, call arguments, time window, token movements and refund history.

## Standard and protocol choices

The reference is the [ERC-7683 draft](https://eips.ethereum.org/EIPS/eip-7683) at [ethereum/ERCs revision 96d110f](https://github.com/ethereum/ERCs/blob/96d110fbbe7042b061064833edaf8fa2cf5db195/ERCS/erc-7683.md). Its solver-facing EVM interface is `IResolver.resolve(bytes)`. A `ResolvedOrder` contains steps, variables, payments and named assumptions. The previous draft's settler interfaces are outside this project.

| Draft concept | Concrete choice in this repository |
| --- | --- |
| Protocol-specific opaque payload | Eight static ABI words for one prefunded order, with nonzero id, quantities and addresses, ordered time bounds and a covered quote |
| Hard dependencies and consistent variable use | One `PaymentRecipient()` variable at index 0. The only hard dependency is Call 0 on this variable. A solver binds it before execution. |
| `Call` and `SpendsERC20` | Call the chain 10 gateway. Its allowance and the caller balance must each cover the spend limit. The profile requires a successful transfer of exactly the specified units to the beneficiary. |
| `TimingBounds` and `RevertPolicy` | Inclusive `block.timestamp` bounds. Only a revert matching the `Unavailable()` error prefix authorizes abort. |
| `ERC20` payment on step 0 | Successful delivery incurs a debt to variable 0. The quote is a lower bound. The escrow supplies an additional upper bound. The 60-second estimate is advisory. |
| Settlement and refunds | The profile permits one payment and refunds the exact surplus. An abort or a finalized absence of delivery strictly after expiry allows a full refund. A debt cannot expire. |

The draft leaves escrow, order admission, settlement and refund mechanisms to protocols. This profile uses a local Solidity resolver and synthetic accounts. It excludes arbitrary step graphs, auctions, partial fills, other variable roles and alternative formulas.

## Check a certificate offline

After `lake build`, use Python's standard library and Lean to verify an existing report or create a new file.

```sh
python3 scripts/verify_intent.py examples/filled.json examples/proofs/filled.lean
out="$(mktemp -d)"
python3 scripts/verify_intent.py --write examples/filled.json "$out/Report.lean"
python3 scripts/verify_intent.py examples/filled.json "$out/Report.lean"
```

The [verifier](scripts/verify_intent.py) checks the original JSON with the bounded parser and rebuilds a proof from its literal ABI words, assumption acknowledgements and events. It compares the supplied certificate byte for byte and sends only a freshly constructed file to Lean. A SHA-256 digest binds the original record outside Lean. Even one extra newline invalidates an old certificate. Exit 0 means the report agrees and passed the kernel, 1 indicates a rejected history or `certificate mismatch`, and 2 indicates a malformed record, existing output path or tool failure.

The [fulfilled](examples/proofs/filled.lean), [aborted](examples/proofs/aborted.lean) and [expired](examples/proofs/expired.lean) certificates check the resolver selector, payload, full 3,840-byte response, reviewed assumptions, actual delivery calldata when present and the normalized transfers. The CLI renders a common ABI layout as lowercase hex. The kernel compares its byte lengths and big-endian values and checks field widths. The certificate also checks the CLI result and prefix balances against independent sums of the transfer records. The [negative tests](tests/test_certificates.py) alter the request, return tuple offset, gateway selector, payment recipient and remaining escrow separately.

## What Lean proves

| Source | Representative results |
| --- | --- |
| [Order.lean](Intents/Order.lean) | `resolve_iff` characterizes accepted payload fields. `funded_quote` bounds payment and time. `dependencies` and `instantiate` pin indices and the shared recipient. |
| [Settlement.lean](Intents/Settlement.lean) | `history_iff` proves equivalence between the executable transitions and an explicit grammar of legal histories. `conservation` proves locked + paid + returned = funded on all prefixes. `at_most_once` bounds fills, payments and refunds separately. |
| [Settlement.lean](Intents/Settlement.lean) | `payment_requires_fill`, `refund_requires_cause` and `disposition` identify valid causes and both possible final outcomes. `quote_payable` constructs a completion whenever a valid order is due. |
| [Check.lean](Intents/Check.lean) | `check_iff`, `checked_accounting` and `checked_payment` lift the results to the typed record checked by the CLI. `delivery_settles` builds an accepted record from an allowed call and successful transfer. |
| [Evidence.lean](Intents/Evidence.lean) | `checked_prefixes` proves origin conservation, destination units delivered and at-most-once effects after every prefix. `checked_recipient` ties the actual transfer recipient to the prior choice and the delivery argument. |

The two tokens have separate units. Conservation applies to the origin escrow only. The single-order theorems above quantify over one finalized history. For cross-order matching, supply one complete [interleaved batch](#interleaved-settlement). Independently checked files can overlap. A possible completion in the state machine is not a guarantee of real-world inclusion or payment.

## Trust boundary

A solver must vet the resolver and validate each assumption. The record's `checkedAssumptions` must equal the complete ordered list of names and ABI data. This tests acknowledgment and binding to the order. The checker cannot establish that the external facts are true.

- `FrozenEscrowV1` binds the full payload. The escrow is authorized, uniquely keyed, fully funded and frozen. The source protocol honors the modeled debt and releases, with no concurrent history.
- `DestinationFinalityV1` binds the destination chain, gateway, token and order id. Observations of caller, balances, allowance, time, transfer, revert and finalized absence of fulfillment are genuine. An authorized abort is terminal and has no transfer.
- Both chains and ordinary exact-transfer tokens are assumed live. Contract code, gas, asset behavior, proof transport, signatures, reorgs and solver profitability are outside the model.

[ABI.lean](Intents/ABI.lean) re-encodes the request and return bytes for direct equality. [Json.lean](Intents/Json.lean) checks the RPC envelope, transaction data and normalized observations. The proofs begin at the typed record. JSON parsing, hex conversion, the certificate exporter and observation provenance are trusted. A self-consistent history does not authenticate a live transaction.

## Wire format and independent checks

The payload is ABI encoding of `(uint256 id, address maker, address beneficiary, uint256 units, uint256 minimum, uint256 cap, uint256 fromTime, uint256 untilTime)`. The gateway call is `deliver(uint256,address,uint256,address)`. Its first three arguments are framed constants, each encoded as `abi.encode("", value)`. The fourth is a reference to variable 0, substituted with the selected recipient in transaction calldata.

[ERC-7930](https://eips.ethereum.org/EIPS/eip-7930) addresses carry EIP-155 chain ids 1 and 10. Synthetic accounts repeat hex digits 1 through 5 for escrow, payment token, gateway, delivery token and resolver, respectively. [order.json](examples/order.json) and [filled.json](examples/filled.json) show all fields. Use canonical decimal strings for unsigned quantities and lowercase `0x` hex for addresses and bytes. RPC id 1 is numeric. The adapter rejects duplicate and unexpected keys and limits each record to 64 KiB, 16 entries per collection and a depth budget of 12.

- [The default suite](scripts/check.sh) builds all targets, checks [Lean examples](tests/Examples.lean), audits theorem dependencies, replays compiled declarations with `leanchecker` and runs the [Python black-box tests](tests/test_cli.py). They enumerate all 4,681 sequences up to length four over eight concrete events, compare 234 payment/refund pairs against arithmetic, mutate every ABI word and test malformed inputs.
- [The viem comparison](tests/viem.cjs) independently regenerates six fixtures in memory and compares 35 request/response pairs, including uint256 boundaries.
- [The EVM test](tests/evm.mjs) compiles [Profile.sol](tests/Profile.sol) with solc 0.8.35 and installs its runtime bytecode in two local EthereumJS EVMs with chain IDs 1 and 10. It compares 7 histories, 53 reverted calls and 10 rejected histories. Resolver returns, token logs, balance reads and allowance checks reproduce the three positive JSON records byte for byte before certificate verification. The harness supplies the clock, funding and cross-chain attestations. Public setup hooks and the minimal exact-transfer token are for testing only. The proofs do not cover bytecode correctness or bridge security.

After `lake build`, use Node.js 24 and npm for the comparisons, including the batch recapture below. Installation may require network access.

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
```

## Interleaved settlement

Both orders numbered 42 name the same recipient, deliver 1,000 units each on chain 10 and pay 101 each on their respective source chains. Each source contract sees the receipt for call 6 only once in the faulty batch. Merging the streams reveals the reuse. Even a unique set of receipts can be wrong if the relay swaps the two deliveries.

| Local EVM capture | Batch verdict | What changes |
| --- | --- | --- |
| [Interleaved](examples/batch/interleaved.json) · [proof](examples/proofs/interleaved.lean) | Accept | 3 orders, 8 rows. Pool 1 paid 165 and refunded 9. Pool 137 paid 101 and refunded 39. |
| [Alternate](examples/batch/alternate.json) | Accept | 4 orders, 11 rows. The two pools settle 207 and 101 units respectively. |
| [Reused](examples/batch/reused.json) · [refusal](examples/proofs/reused.lean) | `foreignDelivery`, row 5 | The relay used the first receipt indexed by ID. Row 4 already used that receipt on chain 1. |
| [Swapped](examples/batch/swapped.json) | `foreignDelivery`, row 4 | Both 42s cite the other domain's delivery. The set of receipts is complete and unique. |
| [Stale](examples/batch/stale.json) | `poolBalance`, row 4 | A cache reports the earlier 110 units for pool 1. The order phases imply 9. |

### A payment reaches a pool that has already closed

Pool B starts with 101, pays 101 and correctly records a zero balance. Pool A then pays 64 to B. Both orders have closed, every balance read was accurate, and **B now holds 64**. The local protocol isolates registered pools after prefunding. It rejects payment and refund transfers into any pool registered on that chain for the entire batch. An identical address on a different chain is a separate account.

| Local EVM capture | Batch verdict | What the transfer ledger shows |
| --- | --- | --- |
| [Late payment](examples/pools/late-credit.json) · [refusal](examples/proofs/late-credit.lean) | `poolCredit`, row 3 | B receives 64 after its final balance read. |
| [Stale balance](examples/pools/stale-credit.json) | `poolCredit`, row 2 | A pays first. A cached zero hides B's final 64. |
| [Accurate balance](examples/pools/actual-credit.json) | `poolCredit`, row 2 | B reports 64. The same incoming payment violates isolation. |
| [Refund](examples/pools/refund-credit.json) | `poolCredit`, row 4 | A refunds 64 to B as the order maker. |
| [Other chain](examples/pools/other-chain.json) · [proof](examples/proofs/other-chain.lean) | Accept | A pays the same address on chain 1. B is registered on chain 137 only. |

### Verify or issue a batch proof

Run after `lake build`. These commands need only Lean and Python's standard library. Row indices start at zero.

```sh
out="$(mktemp -d)"
python3 -S scripts/check_batch.py examples/batch/interleaved.json --write "$out/Good.lean"
python3 -S scripts/check_batch.py examples/batch/interleaved.json --verify "$out/Good.lean"
python3 -S scripts/check_batch.py examples/batch/alternate.json

status=0
python3 -S scripts/check_batch.py examples/batch/reused.json --write "$out/Bad.lean" || status=$?
test "$status" -eq 1
status=0
python3 -S scripts/check_batch.py examples/batch/reused.json --verify "$out/Bad.lean" || status=$?
test "$status" -eq 1
python3 -S scripts/check_batch.py examples/pools/other-chain.json --verify examples/proofs/other-chain.lean
status=0
python3 -S scripts/check_batch.py examples/pools/late-credit.json --verify examples/proofs/late-credit.lean || status=$?
test "$status" -eq 1
```

The [batch CLI](scripts/check_batch.py) prints one JSON report and checks a freshly generated Lean module with `--trust=0` in all three modes. Exit 0 means acceptance. Exit 1 means a well-formed refusal and can produce a checked refusal certificate. Exit 2 covers malformed input, an existing output, a tool error or `certificate mismatch`. Verification compares the complete supplied file before compiling only the regenerated copy. SHA-256 binds the exact JSON bytes outside Lean, including any final newline. The original single-order CLI retains its existing syntax and exit codes.

### Proof and trust boundary

[Batch.lean](Intents/Batch.lean) proves both directions between `judge t = .accepted` and `Settlement t` with `sound` and `complete`. The positive certificate applies `sound` to a closed witness. A refusal records the failing verdict and derives `¬Settlement sample` for those data. The kernel checks the individual result, counts, per-pool totals and the details of each receipt or balance conflict.

- `key_permutations` proves exactly one fill and one payment per admitted key `(source chain, escrow, order ID)`. `paid_delivery` links each payout to an earlier call in the right domain, its actual transfer, the chosen recipient and the quoted interval.
- `claims_once` derives uniqueness across pools from the order histories, receipt links and event positions. `receipt_permutation` also proves that every recorded delivery is consumed.
- `pooled_conservation` proves that, at **every prefix** of the merged stream, each pool's locked balances plus paid and refunded units equal its initial caps. `observed_reserve` identifies the measured post-transfer balance with the remaining order liabilities. `closed_pool` accounts for the entire opening balance. Each pool uses its own source-token units.
- `pool_isolation` rules out credits to any registered pool. `token_balance` independently sums transfers by chain, token and address. At every prefix, opening balance plus credits equals outstanding liabilities plus debits. `token_closed` proves zero credits and debits equal to the opening balance over the full recording.

This is a **bounded L5 path for completed successful fills**. Admission, single-fill escrow and relay rules are choices of the local protocol. The batch starts from admitted order terms and recipient selections. It reuses the existing settlement state machine and adds a six-word gateway call with source chain and pool before the four delivery arguments. Use the original profile for the full resolver exchange, aborts and expiry.

[BatchMain.lean](BatchMain.lean) reads `interleaved-v1`. Each order reports the balance of its whole pool after prefunding. Each row contains one decoded token transfer and one protocol event. The event locator is `(chainId, call, logIndex)`. The harness counts state-changing EVM calls from 1, including setup. The token log is at receipt index 0 and the protocol log at 1. Calls increase strictly within each chain. The parser checks unsigned decimal strings, lowercase addresses and the delivery selector and words. The limits are 64 KiB, 16 entries per collection and depth 12.

The top-level fields are `format`, `orders` and `rows`. An entry contains `source` (chain ID and escrow), `order`, `recipient` and `opening`. Every row has `event`, `source`, `orderId`, `site`, `emitter` and `transfer`. A fill adds `call`, a payment adds `claim` and `remaining`, and a refund adds `remaining`. The [first example](examples/batch/interleaved.json) includes each row type.

Before comparing claims and balances the checker rejects an empty book, duplicate keys, invalid funding, rows outside the book or their physical domain, calls out of order and incomplete or invalid order histories. The `individual` field reports just the per-order test after mapping each source transfer back to the single-order constants.

Pool isolation is a checked policy of this fixture. It applies to recorded transfers after opening. ERC-7683 leaves this policy to the protocol. The proof assumes a complete finalized window, authentic call ordinals and log pairing, genuine admission, timing, balances and allowances, and exact-transfer tokens. Interpreting the ledger as on-chain balances requires all balance changes to appear in the supplied transfers. It trusts parsing, viem decoding and capture provenance. The ordinals are local to each run. Independent files can reuse them. Signatures, bridge authentication, EVM bytecode correctness, chain reorganization, external deposits or withdrawals and durable protection across windows remain outside this theorem.

### Reproduce the observations

The [capture script](scripts/capture_batch.mjs) compiles [test-only contracts](tests/Interleaved.sol) and runs an EthereumJS EVM per chain. Five relay batches supply 43 pairs of token and protocol logs. Five isolation batches supply another 21 pairs. The bad relay decisions occur before the payment calls. Both stale cases select a prior balance read. These are controlled local faults with synthetic accounts, without live wallets or networks.

Use Node.js 24.15.0 and npm 11.12.1 with the [lockfile](package-lock.json). Direct dependencies are solc 0.8.35, viem 2.58.15 and EthereumJS common, evm and util 10.2.0. The capture directory must be absent or empty.

```sh
npm ci --ignore-scripts --no-audit --no-fund
out="$(mktemp -d)"
node scripts/capture_batch.mjs "$out/batch"
node scripts/capture_batch.mjs --pools "$out/pools"
for path in examples/batch/*.json examples/pools/*.json; do
  cmp "$path" "$out/${path#examples/}"
done
npm run test:batch
```

The [offline tests](tests/test_batch.py) normalize the 16 relay-case order histories back to the single-order resolver profile. All pass individually. An independent ordering oracle accepts 20 of 560 interleavings preserving per-chain order. Exactly one of 64 receipt assignments passes. The suite also rejects 146 semantic edits, 24 malformed lines and all 20 wrong file/proof pairings within each five-case group. [Receipt controls](tests/BatchControls.lean.in) hold token movements fixed. [Pool controls](tests/PoolControls.lean.in) refute settlement after the last balance read and verify the cross-chain case.
