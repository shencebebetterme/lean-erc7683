# Lean ERC-7683 Intents

[简体中文](README.zh-CN.md) · [Accepted record](examples/filled.json) · [Counterexample](examples/wrong-recipient.json) · [Settlement proofs](Intents/Settlement.lean) · [Lean Portfolio](https://github.com/shencebebetterme/lean-portfolio)

An offline Lean 4 checker for one **ERC-7683 resolver profile**. A solver delivers 1,000 units on chain 10. The order on chain 1 has 110 units in escrow and quotes a minimum payment of 101. The solver chooses a payment address that differs from its transaction sender.

Paying 101 to the wrong address and returning 9 to the maker still balances the books. The checker rejects that record because the payment must use the same recipient selected before delivery. It also checks the resolver exchange, call arguments, time window, token movements and refund history.

## Run locally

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

The draft leaves escrow, order admission, settlement and refund mechanisms to protocols. This is a fixed profile for synthetic records. It does not deploy a resolver or implement arbitrary step graphs, auctions, partial fills, other variable roles or alternative formulas.

## What Lean proves

| Source | Representative results |
| --- | --- |
| [Order.lean](Intents/Order.lean) | `resolve_iff` characterizes accepted payload fields. `funded_quote` bounds payment and time. `dependencies` and `instantiate` pin indices and the shared recipient. |
| [Settlement.lean](Intents/Settlement.lean) | `history_iff` proves equivalence between the executable transitions and an explicit grammar of legal histories. `conservation` proves locked + paid + returned = funded on all prefixes. `at_most_once` bounds fills, payments and refunds separately. |
| [Settlement.lean](Intents/Settlement.lean) | `payment_requires_fill`, `refund_requires_cause` and `disposition` identify valid causes and both possible final outcomes. `quote_payable` constructs a completion whenever a valid order is due. |
| [Check.lean](Intents/Check.lean) | `check_iff`, `checked_accounting` and `checked_payment` lift the results to the typed record checked by the CLI. `delivery_settles` builds an accepted record from an allowed call and successful transfer. |

The two tokens have separate units. Conservation applies to the origin escrow only. The theorems quantify over one finalized order history. They give no global replay protection across separate records. A possible completion in the state machine is not a guarantee of real-world inclusion or payment.

## Trust boundary

A solver must vet the resolver and validate each assumption. The record's `checkedAssumptions` must equal the complete ordered list of names and ABI data. This tests acknowledgment and binding to the order. The checker cannot establish that the external facts are true.

- `FrozenEscrowV1` binds the full payload. The escrow is authorized, uniquely keyed, fully funded and frozen. The source protocol honors the modeled debt and releases, with no concurrent history.
- `DestinationFinalityV1` binds the destination chain, gateway, token and order id. Observations of caller, balances, allowance, time, transfer, revert and finalized absence of fulfillment are genuine. An authorized abort is terminal and has no transfer.
- Both chains and ordinary exact-transfer tokens are assumed live. Contract code, gas, asset behavior, proof transport, signatures, reorgs and solver profitability are outside the model.

[ABI.lean](Intents/ABI.lean) re-encodes the canonical request and return bytes for direct equality. [Json.lean](Intents/Json.lean) parses the RPC envelope, transaction data and normalized observations. The proofs begin at the typed record. The byte codec and JSON adapter are tested separately.

## Wire format and independent checks

The payload is ABI encoding of `(uint256 id, address maker, address beneficiary, uint256 units, uint256 minimum, uint256 cap, uint256 fromTime, uint256 untilTime)`. The gateway call is `deliver(uint256,address,uint256,address)`. Its first three arguments are framed constants, each encoded as `abi.encode("", value)`. The fourth is a reference to variable 0, substituted with the selected recipient in transaction calldata.

[ERC-7930](https://eips.ethereum.org/EIPS/eip-7930) addresses carry EIP-155 chain ids 1 and 10. Synthetic accounts repeat hex digits 1 through 5 for escrow, payment token, gateway, delivery token and resolver, respectively. [order.json](examples/order.json) and [filled.json](examples/filled.json) show all fields. Use canonical decimal strings for unsigned quantities and lowercase `0x` hex for addresses and bytes. RPC id 1 is numeric. The adapter rejects duplicate and unexpected keys and limits each record to 64 KiB, 16 entries per collection and a depth budget of 12.

- [The default suite](scripts/check.sh) builds all targets, checks [Lean examples](tests/Examples.lean), audits theorem dependencies, replays compiled declarations with `leanchecker` and runs the [Python black-box tests](tests/test_cli.py). They enumerate all 4,681 sequences up to length four over eight concrete events, compare 234 payment/refund pairs against arithmetic, mutate every ABI word and test malformed inputs.
- [The optional viem comparison](tests/viem.cjs) independently regenerates six fixtures in memory and compares 35 request/response pairs, including uint256 boundaries. It uses the locked JavaScript dependencies. After `lake build`, run the commands below with Node.js 22+ and npm. Installation may require network access.

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
```
