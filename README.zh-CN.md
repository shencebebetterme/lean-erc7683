# Lean ERC-7683 Intents · ERC-7683 跨链意图

[English](README.md) · [通过的记录](examples/filled.json) · [失败反例](examples/wrong-recipient.json) · [结算证明](Intents/Settlement.lean) · [LeanFactory](https://github.com/shencebebetterme/LeanFactory/blob/main/README.zh-CN.md)

用 Lean 4 检查一种 ERC-7683 解析器配置下的订单。离线重放解析器交互、交付、付款和退款记录，核对指定收款人及每个事件后的托管账目。

[复验命令与证明](https://github.com/shencebebetterme/LeanFactory/blob/main/PROJECTS.md#lean-erc7683)

## 本地运行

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

两种代币分别计量，守恒定理只针对源链托管资产。每条记录都表示一笔订单的唯一终局历史。定理不提供跨文件的全局防重放能力。状态机存在完成路径，也无法保证真实链一定打包交易或兑现款项。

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

完成 `lake build` 后可使用 Node.js 24 和 npm 运行两组差分。首次安装锁定的 JavaScript 依赖可能需要联网。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
```
