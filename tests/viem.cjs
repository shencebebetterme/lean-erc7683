// Independent ABI oracle. No client, provider, keys, wallet, or chain connection.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const {
  encodeAbiParameters, encodeFunctionData, encodeFunctionResult, parseAbi,
  parseAbiParameters, toFunctionSelector, concatHex, toHex,
} = require("viem");

process.chdir(path.resolve(__dirname, ".."));
const write = process.argv[2] === "--write";
const account = c => "0x" + c.repeat(40);
const [escrow, payToken, gateway, outToken, resolver] = ["1", "2", "3", "4", "5"].map(account);
const recipient = account("c");
const solver = account("d");
const base = {
  id: "42", maker: account("a"), beneficiary: account("b"),
  units: "1000", minimum: "101", cap: "110", fromTime: "1700000000", untilTime: "1700000060",
};
const types = parseAbi([
  "struct Assumption { string name; bytes data; }",
  "struct ResolvedOrder { bytes[] steps; bytes[] variables; bytes[] payments; Assumption[] assumptions; }",
  "function resolve(bytes payload) view returns (ResolvedOrder)",
]);
const delivery = "deliver(uint256,address,uint256,address)";
const abortReason = toFunctionSelector("Unavailable()");
const encode = (params, ...args) => encodeAbiParameters(parseAbiParameters(params), args);
const call = (signature, ...args) => encodeFunctionData({
  abi: parseAbi(["function " + signature]), args,
});
const constant = n => call("Constant(uint256)", BigInt(n));
const ia = (chain, who) => concatHex(["0x0001000001", toHex(chain, { size: 1 }), "0x14", who]);

function resolve(order) {
  const { id, maker, beneficiary, units, minimum, cap, fromTime, untilTime } = order;
  const payload = encode("uint256,address,address,uint256,uint256,uint256,uint256,uint256",
    BigInt(id), maker, beneficiary, BigInt(units), BigInt(minimum), BigInt(cap),
    BigInt(fromTime), BigInt(untilTime));
  const data = encodeFunctionData({ abi: types, args: [payload] });
  const args = [
    encode("string,uint256", "", BigInt(id)),
    encode("string,address", "", beneficiary),
    encode("string,uint256", "", BigInt(units)),
    encode("uint256", 0n),
  ];
  const attrs = [
    call("SpendsERC20(bytes,bytes,bytes,bytes)", ia(10, outToken), constant(units),
      ia(10, gateway), ia(10, beneficiary)),
    call("TimingBounds(string,bytes,bytes)", "block.timestamp", constant(fromTime), constant(untilTime)),
    call("RevertPolicy(string,bytes)", "abort", abortReason),
  ];
  const steps = [call("Call(bytes,bytes4,bytes[],bytes[])", ia(10, gateway),
    toFunctionSelector(delivery), args, attrs)];
  const variables = [call("PaymentRecipient()")];
  const payments = [call("ERC20(bytes,bytes,bytes,uint256,uint256,uint256)",
    ia(1, payToken), ia(1, escrow), constant(minimum), 0n, 0n, 60n)];
  const assumptions = [
    { name: "FrozenEscrowV1", data: payload },
    { name: "DestinationFinalityV1",
      data: encode("uint256,address,address,uint256", 10n, gateway, outToken, BigInt(id)) },
  ];
  const result = encodeFunctionResult({
    abi: types, result: { steps, variables, payments, assumptions },
  });
  return {
    resolverChainId: "1",
    request: { jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to: resolver, data }, "latest"] },
    response: { jsonrpc: "2.0", id: 1, result },
    assumptions,
  };
}

function fixture(name, contents) {
  const file = path.join("examples", name + ".json");
  if (write) fs.writeFileSync(file, JSON.stringify(contents, null, 2) + "\n");
  assert.deepEqual(JSON.parse(fs.readFileSync(file, "utf8")), contents, file);
}

const { assumptions, ...rpc } = resolve(base);
const trace = events => ({ order: base, ...rpc, checkedAssumptions: assumptions, events });
const choose = { event: "choose", recipient };
const deliveryCall = {
  chainId: "10", from: solver, to: gateway, timestamp: base.untilTime,
  balance: "1500", allowance: base.units,
  data: call(delivery, BigInt(base.id), base.beneficiary, BigInt(base.units), recipient),
};
const fill = {
  event: "fill", call: deliveryCall,
  transfer: { chainId: "10", token: outToken, from: solver, to: base.beneficiary, amount: base.units },
};
const release = (event, to, amount) => ({
  event, orderId: base.id, transfer: { chainId: "1", token: payToken, from: escrow, to, amount },
});
const pay = release("pay", recipient, base.minimum);
const surplus = release("refund", base.maker, String(BigInt(base.cap) - BigInt(base.minimum)));
const refund = release("refund", base.maker, base.cap);
const expire = { event: "expire", orderId: base.id, timestamp: "1700000061", noFill: true };
const abort = { event: "abort", call: deliveryCall, revertData: abortReason };

fixture("order", base);
fixture("filled", trace([choose, fill, pay, surplus]));
fixture("expired", trace([expire, refund]));
fixture("aborted", trace([choose, abort, refund]));
fixture("wrong-recipient", trace([choose, fill, release("pay", solver, base.minimum), surplus]));
fixture("double-refund", trace([expire, refund, refund]));

const max = String(2n ** 256n - 1n);
const orders = [
  base,
  { ...base, id: max, units: max, minimum: max, cap: max, untilTime: max, maker: account("f") },
  { ...base, fromTime: "0", untilTime: "0", minimum: "1", cap: "1" },
  ...Array.from({ length: 32 }, (_, i) => ({
    ...base, id: String(2n ** BigInt(8 * i)), beneficiary: toHex(i + 1, { size: 20 }),
    units: String(2n ** BigInt(i + 9) - 1n), minimum: String(i + 1), cap: String(2 * i + 1),
  })),
];
const out = execFileSync(".lake/build/bin/intents", ["--resolve"], {
  input: orders.map(o => JSON.stringify(o)).join("\n") + "\n",
  encoding: "utf8",
});
const results = out.trim().split("\n").map(line => JSON.parse(line));
assert.equal(results.length, orders.length);
orders.forEach((o, i) => assert.deepEqual(results[i], resolve(o), "order " + i));
console.log("viem matched 6 fixtures and " + orders.length + " resolver request/result pairs.");
