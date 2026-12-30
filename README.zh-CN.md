# Lean ERC-7683 Intents · ERC-7683 跨链意图

在给定的 ERC-7683 解析规则下，逐笔核对批量结算中的付款与交付，检查同一份交付凭据是否被重复使用。

[English](README.md) · [多订单交错结算](#多订单交错结算) · [复验命令与证明](https://github.com/shencebebetterme/LeanFactory/blob/main/PROJECTS.md#lean-erc7683) · [LeanFactory](https://github.com/shencebebetterme/LeanFactory/blob/main/README.zh-CN.md)

> **链 1 和链 137 各有一笔 42 号订单。两笔付款共用了一份交付凭据，逐单检查却都通过了。**

中继按订单号查找交付记录时，可能把另一条链上的同号订单认作本单。批量放款前，用源链、托管合约和订单号一起定位订单，再核对凭据是否指向这笔订单先前的交付。

## 同一批转账，两种结算结果

安装 [Lean 4.35.0](lean-toolchain)、Lake 和 Python 3.9+ 后，在仓库根目录离线复验两份本地 EVM 记录。只需 Python 标准库，无需钱包或节点。

```sh
lake build
python3 -S scripts/check_batch.py examples/batch/interleaved.json \
  --verify examples/proofs/interleaved.lean

# 反例，预期退出码 1
python3 -S scripts/check_batch.py examples/batch/reused.json \
  --verify examples/proofs/reused.lean
```

| 记录与证明 | 链 1 的 42 号订单引用 | 链 137 的 42 号订单引用 | `distinctClaims` | 退出码 |
| --- | --- | --- | ---: | ---: |
| [原始批次](examples/batch/interleaved.json) · [证明](examples/proofs/interleaved.lean) | 调用 6 | 调用 8 | 3 | 0 |
| [重复引用](examples/batch/reused.json) · [拒绝证明](examples/proofs/reused.lean) | 调用 6 | 调用 6 | 2 | 1 |

两批各有三笔订单，`individual` 均为 `true`。唯一的差异是 `rows[5].claim`。[批量核验器](scripts/check_batch.py)在从零起算的第 5 行报 `foreignDelivery`，并用 `conflict.earlierPayment` 指出第 4 行已经引用了链 10 的调用 6。

最后一条命令退出 1，表示已核验拒绝证明。退出 2 表示输入、证书或工具有问题。拒绝证书依据 [Lean 结算规则](Intents/Batch.lean)证明该批次违反 `Settlement`。将结论用于实际执行时，须假设记录完整、可信。调用编号只在本地实验内有效，跨链认证另需核验。

## 本地运行

用 Lean 4 检查一种 ERC-7683 解析器配置下的订单。离线重放解析器交互、交付、付款和退款记录，核对指定收款人及每个事件后的托管账目。

[通过的记录](examples/filled.json) · [失败反例](examples/wrong-recipient.json) · [结算证明](Intents/Settlement.lean)

安装 Lean 4.35.0、Lake 和 Python 3.9+ 后，默认测试可离线运行，无需钱包或密钥。

```sh
./scripts/check.sh
lake exe intents examples/filled.json
# {"accepted":true,"fills":1,"orderId":"42","outcome":"fulfilled","paid":"101","refunded":"9"}

lake exe intents examples/wrong-recipient.json
# {"accepted":false,"eventIndex":2,"phase":"paymentDue","reason":"invalidTransition"}

lake exe intents --resolve examples/order.json
```

最后一条命令生成合成的 JSON-RPC `eth_call`、ABI 返回值和待核验的假设清单，全程不访问 RPC 节点。默认模式检查完整记录。通过表示这段结算历史合法且完整，`outcome` 字段另行区分履约、中止和过期。省略文件名时，从标准输入逐行读取 JSON 对象。退出码 0 表示通过，1 表示订单或历史被拒，2 表示格式或用法有误。批量输入返回其中最大的退出码。事件下标从零开始。

| 记录 | 预期结果 |
| --- | --- |
| [完成履约](examples/filled.json) | 在时间上界成交，支付 101，退款 9 |
| [允许的中止](examples/aborted.json) | 回滚原因命中策略，无付款，全额退款 |
| [订单过期](examples/expired.json) | 截止后确认未履约，全额退款 |
| [收款人被换](examples/wrong-recipient.json) | 金额守恒，付款步骤依然被拒 |
| [重复退款](examples/double-refund.json) | 第一次退款已经关单，第二次被拒 |

## 账目平衡但收款人错误

求解器在链 10 交付 1,000 个最小单位，链 1 上的订单托管了 110 个单位，承诺至少支付 101。求解器指定的收款地址可以与发起交付交易的地址不同。

如果系统把 101 付给错误的地址，再将 9 退给下单人，账面依然守恒。检查器会拒绝这条记录，因为付款必须沿用交付前选定的收款地址。它还检查 resolver 的请求与返回值、调用参数、时间窗口、代币转移和退款依据。

## 标准与协议各自规定什么

项目依据 [ERC-7683 草案](https://eips.ethereum.org/EIPS/eip-7683)，锁定 [ethereum/ERCs 的 96d110f 版本](https://github.com/ethereum/ERCs/blob/96d110fbbe7042b061064833edaf8fa2cf5db195/ERCS/erc-7683.md)。当前面向求解器的 EVM 接口是 `IResolver.resolve(bytes)`，`ResolvedOrder` 包含步骤、变量、支付和具名假设。本项目不使用上一版草案的 settler 接口。

| 草案中的机制 | 本项目选定的具体规则 |
| --- | --- |
| 协议自行定义的订单载荷 | 八个静态 ABI 字，表示一笔预先托管的订单。标识、数量和地址非零，时间上下界有序，托管足够覆盖报价。 |
| 硬依赖和变量一致性 | 只有一个变量 `PaymentRecipient()`，下标为 0。唯一的硬依赖是调用 0 依赖该变量。求解器先选定收款地址。 |
| `Call` 与 `SpendsERC20` | 调用链 10 的网关。调用方余额与授权额度均须覆盖支出上限。此协议要求成功时向受益人精确交付指定数量。 |
| `TimingBounds` 与 `RevertPolicy` | `block.timestamp` 采用闭区间。仅回滚数据匹配 `Unavailable()` 错误前缀时允许中止。 |
| 第 0 步触发的 `ERC20` 支付 | 成功交付后就欠变量 0 所指账户一笔款项。报价给出下界，协议另选托管额为上界。60 秒是预计延迟。 |
| 结算与退款 | 允许一次付款，余款精确退回。中止或截止后最终确认未履约时全额退款。已产生的付款义务不能通过过期取消。 |

草案把托管、接单、结算与退款机制留给协议设计者。本项目使用本地 Solidity resolver 和合成账户，未覆盖任意步骤图、拍卖、部分履约、其他变量角色或其他公式。

## 离线核验证书

完成 `lake build` 后，只需 Python 标准库和 Lean 就能核验已有报告或生成新证书。

```sh
python3 scripts/verify_intent.py examples/filled.json examples/proofs/filled.lean
out="$(mktemp -d)"
python3 scripts/verify_intent.py --write examples/filled.json "$out/Report.lean"
python3 scripts/verify_intent.py examples/filled.json "$out/Report.lean"
```

[核验器](scripts/verify_intent.py)先用带长度和深度限制的解析器检查原始 JSON，再根据记录中的 ABI 字、假设确认和事件重建证明。它逐字节比对给定证书，只让 Lean 运行自己重新生成的副本。原始记录的 SHA-256 摘要由工具在内核外检查，即使只多一个换行，也需要新证书。退出 0 表示核验通过，1 表示历史被拒或证书不匹配（`certificate mismatch`），2 表示输入有误、目标文件已存在或工具失败。

[履约](examples/proofs/filled.lean)、[中止](examples/proofs/aborted.lean)和[过期](examples/proofs/expired.lean)三份证书分别核验 resolver 的选择器、载荷、完整 3,840 字节响应、确认的假设、发生交付调用时的实际 calldata 和归一化转账。CLI 将共同的 ABI 布局渲染为小写十六进制，内核检查字段宽度、字节长度和大端整数值。证书还核对 CLI 结果，并与独立按转账记录累计得到的逐步余额比较。[反例测试](tests/test_certificates.py)分别篡改请求、返回元组偏移、网关选择器、付款地址和托管余额。

## Lean 证明了什么

| 源文件 | 代表性定理 |
| --- | --- |
| [Order.lean](Intents/Order.lean) | `resolve_iff` 刻画可解析订单。`funded_quote` 给出金额和时间界限。`dependencies`、`instantiate` 验证下标和收款变量的一致使用。 |
| [Settlement.lean](Intents/Settlement.lean) | `history_iff` 证明可执行状态转移与合法历史的声明式描述等价。`conservation` 证明每个合法前缀都满足剩余托管额 + 已付款 + 已退款 = 初始托管额。`at_most_once` 分别限制履约、付款、退款次数。 |
| [Settlement.lean](Intents/Settlement.lean) | `payment_requires_fill`、`refund_requires_cause` 和 `disposition` 刻画付款、退款依据和两类最终结果。`quote_payable` 为有效订单的待付款状态构造可完成的后续步骤。 |
| [Check.lean](Intents/Check.lean) | `check_iff`、`checked_accounting` 与 `checked_payment` 把性质连接到 CLI 检查的类型化记录。`delivery_settles` 从允许的调用与成功转账构造通过检查的记录。 |
| [Evidence.lean](Intents/Evidence.lean) | `checked_prefixes` 逐前缀证明源链资金守恒、目标链交付量和至多一次的计数约束。`checked_recipient` 把实际付款收款方关联到之前选定的收款人和交付调用实参。 |

两种代币分别计量，守恒定理只针对源链托管资产。上表中的单笔定理针对一笔订单的终局历史。跨订单核验需要提供一份完整的[交错结算记录](#多订单交错结算)。独立核验的文件可以彼此重叠。状态机存在完成路径，也无法保证真实链一定打包交易或兑现款项。

## 信任边界

求解器需要审查 resolver 并逐项验证假设。记录里的 `checkedAssumptions` 必须与返回的假设名称和 ABI 数据逐项对应。检查器能验证这份确认记录与订单的绑定，无法独立验证外部事实。

- `FrozenEscrowV1` 绑定完整载荷。托管已获授权、以唯一订单标识记账、足额冻结。源链协议会兑现模型中的债务和资金释放，且不存在并发的另一条历史。
- `DestinationFinalityV1` 绑定目标链、网关、代币和订单标识。调用方、余额、授权、时间、转账、回滚及最终未履约的观察均可信。允许的中止是终局事件，未发生转账。
- 假设两条链和按面值精确转账的代币可用。合约代码、gas、资产实际行为、证明传递、签名、链重组和求解器利润都在模型之外。

[ABI.lean](Intents/ABI.lean) 重新编码请求与返回值并逐字节比较。[Json.lean](Intents/Json.lean) 检查 RPC 外层、交易数据和归一化观察。证明从类型化记录开始，信任 JSON 解析、十六进制转换、证书导出和观测来源。记录内部自洽不能证明链上交易的真实性。

## 数据格式和独立对照

订单载荷为 `(uint256 id, address maker, address beneficiary, uint256 units, uint256 minimum, uint256 cap, uint256 fromTime, uint256 untilTime)` 的 ABI 编码。网关调用为 `deliver(uint256,address,uint256,address)`。前三个参数为按 `abi.encode("", value)` 封装的常量。第四个参数引用变量 0，在实际交易数据中替换为选定的收款地址。

[ERC-7930](https://eips.ethereum.org/EIPS/eip-7930) 地址携带 EIP-155 链标识 1 和 10。托管、支付代币、网关、交付代币及 resolver 使用分别由十六进制数字 1 到 5 重复组成的合成地址。[order.json](examples/order.json) 和 [filled.json](examples/filled.json) 展示全部字段。无符号整数采用规范十进制字符串，地址和字节串使用小写 `0x` 十六进制，RPC id 为数字 1。适配层拒绝重复和额外字段，每条记录最多 64 KiB，每个集合最多 16 项，解析深度预算为 12。

- [默认脚本](scripts/check.sh) 构建所有目标，检查 [Lean 示例](tests/Examples.lean)，审计定理依赖，用 `leanchecker` 重放编译后的声明，并运行 [Python 黑盒测试](tests/test_cli.py)。测试枚举 8 种具体事件组成的全部 4,681 条长度不超过 4 的序列，对照 234 种付款退款组合，逐个改动 ABI 字并检查格式错误。
- [viem 对照](tests/viem.cjs) 独立在内存里重建 6 份样例，并比较 35 组请求和响应，包括 uint256 边界。
- [EVM 测试](tests/evm.mjs)使用 solc 0.8.35 编译 [Profile.sol](tests/Profile.sol)，把运行时代码装入两个本地 EthereumJS EVM，链 ID 分别为 1 和 10。测试覆盖 7 条成交或退款历史、53 次回滚以及 10 条拒绝历史。它通过 resolver 返回值、代币日志、余额和授权额度查询逐字节复现三份正例 JSON，再核验证书。测试程序提供时钟、初始资金和跨链见证。公开的初始化接口与简化代币仅供测试，未证明字节码正确性或跨链桥安全性。

完成 `lake build` 后可使用 Node.js 24 和 npm 运行差分测试，其中包含下文的多订单复采。首次安装锁定的 JavaScript 依赖可能需要联网。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
```

## 多订单交错结算

两笔 42 号订单指定了同一收款人，在链 10 各交付 1,000 个单位，再从各自的源链支付 101 个单位。在故障批次里，每个源链合约都只见过调用 6 的凭据一次。合并两条链的记录才能发现同一份凭据被重复引用。即使凭据没有重复，交换两笔订单的凭据也会出错。

| 本地 EVM 记录 | 核验结果 | 关键差异 |
| --- | --- | --- |
| [交错结算](examples/batch/interleaved.json) · [证明](examples/proofs/interleaved.lean) | 通过 | 3 笔订单，8 行。链 1 托管池付款 165、退款 9，链 137 托管池付款 101、退款 39。 |
| [另一组订单](examples/batch/alternate.json) | 通过 | 4 笔订单，11 行。两个池分别结清 207 和 101 个单位。 |
| [重复引用](examples/batch/reused.json) · [拒绝证明](examples/proofs/reused.lean) | 第 5 行报 `foreignDelivery` | 中继按订单号取到第一份凭据。链 1 的第 4 行付款已用过它。 |
| [互换凭据](examples/batch/swapped.json) | 第 4 行报 `foreignDelivery` | 两笔 42 号订单互相引用对方的交付。凭据既无缺失也无重复。 |
| [过期余额](examples/batch/stale.json) | 第 4 行报 `poolBalance` | 链 1 的缓存仍显示上次读取的 110。逐单推算剩余托管额为 9。 |

### 托管池结清后又收到款项

B 池期初有 101，付出 101 后读到的余额确实为零。随后 A 池向 B 池支付 64。两笔订单都已结清，每次余额读取都准确，**B 池却还持有 64**。本地协议在预存完成后实行登记池隔离。整个批次中，付款与退款均不得转入同链的任何登记池。另一条链上的同地址属于独立账户。

| 本地 EVM 记录 | 核验结果 | 代币转账账本 |
| --- | --- | --- |
| [结清后入款](examples/pools/late-credit.json) · [拒绝证明](examples/proofs/late-credit.lean) | 第 3 行报 `poolCredit` | B 池最后一次读取余额后又收到 64。 |
| [过期读数](examples/pools/stale-credit.json) | 第 2 行报 `poolCredit` | A 池先付款。缓存中的零掩盖了 B 池最终持有的 64。 |
| [真实读数](examples/pools/actual-credit.json) | 第 2 行报 `poolCredit` | B 池如实报告 64，转入该池的付款仍违反隔离规则。 |
| [退款入池](examples/pools/refund-credit.json) | 第 4 行报 `poolCredit` | B 池是订单发起人，收到 A 池退回的 64。 |
| [跨链同地址](examples/pools/other-chain.json) · [证明](examples/proofs/other-chain.lean) | 通过 | A 池向链 1 的同一地址付款。B 池只在链 137 登记。 |

### 签发与复验证书

完成 `lake build` 后，只需 Lean 和 Python 标准库即可执行以下命令。行号从零起算。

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

[批量核验器](scripts/check_batch.py)的三种模式都输出一份 JSON，并用 `--trust=0` 让 Lean 检查当场生成的模块。退出 0 表示接受，1 表示记录格式正确但结算被拒，可签发和核验拒绝证明。退出 2 表示格式有误、输出文件已存在、工具失败或 `certificate mismatch`。复验先逐字节比对证书，再仅编译核验器重建的副本。内核外的 SHA-256 绑定原始 JSON 字节，末尾换行也计入。原有单笔核验命令和退出码保持不变。

### 证明范围与可信输入

[Batch.lean](Intents/Batch.lean) 中的 `sound` 和 `complete` 双向证明 `judge t = .accepted` 与 `Settlement t` 等价。正例证书把封闭见证传给 `sound`，反例证书给出具体拒绝原因并推出该份记录的 `¬Settlement sample`。内核还核验逐单结果、各类计数、逐池金额以及凭据或余额冲突的细节。

- `key_permutations` 证明每组“源链、托管合约、订单号”恰有一次交付和一次付款。`paid_delivery` 把付款绑定到对应来源域里在先的交付调用、实际转账、指定收款人和报价区间。
- `claims_once` 从逐单历史、交付引用与事件位置推导出跨池凭据唯一性。`receipt_permutation` 还保证每份已记录的交付凭据都被使用。
- `pooled_conservation` 证明合并事件流的**任意前缀**上，每个池的剩余托管额、付款和退款之和等于初始托管额。`observed_reserve` 证明每次转出后读取的余额等于池内各订单仍需保留的金额之和。`closed_pool` 证明期初余额全部结清。不同池的代币各自计量。
- `pool_isolation` 证明批次中的转账不会记入任何登记池。`token_balance` 按链、代币和地址独立汇总转账，证明每个前缀上，期初余额加转入额等于未结订单金额加转出额。`token_closed` 证明整个批次中各池转入为零、转出恰好等于期初余额。

这条**有界 L5 路径**只覆盖成功履约并结清的批次。订单准入、单次履约托管及中继规则由本地协议选定。批次以已接纳的订单条款和收款人选择为起点，复用原有结算状态机，网关调用在原有四个参数之前加入源链和托管池两个 ABI 字。完整的 resolver 交互、中止及过期仍由原有单笔路径处理。

[BatchMain.lean](BatchMain.lean) 解析 `interleaved-v1` 格式。每笔订单记录全部预存完成后的整池期初余额。每行含一条已解码的代币转账和一条协议事件。事件按 `(chainId, call, logIndex)` 定位。本地测试程序从 1 开始计入每条链上的写调用，包含初始化调用。收据内第 0 条日志为代币转账，第 1 条为协议事件。同一链上的调用序号严格递增。检查器核对无符号十进制字符串、小写地址、交付选择器和参数字。每份记录最多 64 KiB，每个集合最多 16 项，解析深度预算为 12。

顶层字段为 `format`、`orders` 和 `rows`。每笔订单包含 `source`（链 ID 与托管合约）、`order`、`recipient` 和 `opening`。每行共有 `event`、`source`、`orderId`、`site`、`emitter`、`transfer` 六个字段。交付行另有 `call`，付款行另有 `claim` 和 `remaining`，退款行另有 `remaining`。[第一份实测样例](examples/batch/interleaved.json)包括全部三种行。

核对交付引用和余额前，检查器先拒绝空账本、重复订单键、无效预存、未登记或来源不符的记录、链内乱序及不完整或非法的逐单历史。`individual` 字段仅表示将各池转账映射回原单笔配置的常量后，逐单检查是否通过。

登记池隔离是本地协议选择并由检查器核验的规则，适用于期初预存之后的记录。ERC-7683 把这一选择交给协议。假设终局窗口完整，调用编号、日志配对、接单、时间、余额和授权记录真实，代币按面值精确转账。将账本结果解释为链上余额，需要所有余额变化都反映在所提供的转账里。信任解析、viem 解码和采集来源。调用编号只在本次本地执行中有效，独立文件可能复用编号。签名、跨链认证、字节码正确性、链重组、外部存取款以及跨窗口持久防重放均在证明范围之外。

### 复现本地实测

[采集脚本](scripts/capture_batch.mjs)编译[测试合约](tests/Interleaved.sol)，每条链运行一个 EthereumJS EVM。五批中继记录合计解码 43 对代币与协议日志，五批隔离记录另有 21 对。错误中继在付款调用之前选错凭据，两组缓存错误都取用了先前读到的余额。实验使用合成账户，在本地注入故障，无需真实钱包或外部链。

实测使用 Node.js 24.15.0、npm 11.12.1 和[依赖锁](package-lock.json)。直接依赖为 solc 0.8.35、viem 2.58.15，以及 EthereumJS common、evm 和 util 10.2.0。采集目录可不存在或为空。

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

[离线测试](tests/test_batch.py)将中继案例的 16 笔订单投影回单笔 resolver 配置，逐笔检查全部通过。独立顺序模型对照了保持各自链内顺序的 560 种交错，20 种合法。64 种凭据分配中仅 1 种通过。测试还拒绝了 146 种语义改动、24 条格式错误输入，以及两组案例中各自的全部 20 种文件与证明错配。[凭据对照](tests/BatchControls.lean.in)保持代币转账不变。[隔离对照](tests/PoolControls.lean.in)证明最后一次读取余额后入款会破坏结算性质，并核验跨链正例。
