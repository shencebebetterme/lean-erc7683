// Local Solidity differential test. No RPC endpoint, wallet or signing keys.
import assert from "node:assert/strict";
import {execFileSync, spawnSync} from "node:child_process";
import {readFileSync} from "node:fs";
import {createCustomCommon, Mainnet} from "@ethereumjs/common";
import {createEVM} from "@ethereumjs/evm";
import {createAddressFromString, createZeroAddress} from "@ethereumjs/util";
import {decodeEventLog, decodeFunctionResult, encodeAbiParameters, encodeFunctionData,
  hexToBytes, bytesToHex, parseAbiParameters, toFunctionSelector} from "viem";
import solc from "solc";

const compiled = JSON.parse(solc.compile(JSON.stringify({
  language:"Solidity", sources:{"Profile.sol":{content:readFileSync("tests/Profile.sol","utf8")}},
  settings:{optimizer:{enabled:true}, evmVersion:"prague",
    outputSelection:{"*":{"*":["abi","evm.deployedBytecode.object"]}}}
})));
assert.deepEqual((compiled.errors ?? []).filter(e => e.severity === "error"), []);
const contracts = compiled.contracts["Profile.sol"];
const read = name => JSON.parse(readFileSync("examples/" + name + ".json","utf8"));
const base = read("order");
const account = c => "0x" + c.repeat(40);
const [escrow, pay, gateway, out, resolver, solver, recipient, zero] =
  ["1","2","3","4","5","d","c","0"].map(account);
const cli = ".lake/build/bin/intents";
const max = (1n << 256n) - 1n;
let reverted = 0, invalid = 0, histories = 0;

async function chain(chainId, mapping) {
  const common = createCustomCommon({chainId}, Mainnet, {hardfork:"prague"});
  const evm = await createEVM({common});
  assert.equal(common.chainId(), BigInt(chainId));
  for (const [address, name] of Object.entries(mapping)) {
    const code = hexToBytes("0x"+contracts[name].evm.deployedBytecode.object);
    await evm.stateManager.putCode(createAddressFromString(address), code);
  }
  return async function call(to, functionName, args = [], timestamp = 0n, reject = false) {
    const {abi} = contracts[mapping[to]];
    const data = encodeFunctionData({abi, functionName, args});
    const block = {header:{number:1n, timestamp, coinbase:createZeroAddress(), difficulty:0n,
      prevRandao:new Uint8Array(32), gasLimit:30000000n, getBlobGasPrice:() => undefined}};
    try {
      const {execResult:r} = await evm.runCall({block, caller:createAddressFromString(solver),
        to:createAddressFromString(to), gasLimit:10000000n, data:hexToBytes(data),
        isStatic:abi.some(x => x.name === functionName && x.stateMutability === "view")});
      const bytes = bytesToHex(r.returnValue);
      const logs = r.logs ?? [];
      if (reject) {
        assert.equal(r.exceptionError?.error, "revert", functionName);
        assert.equal(logs.length, 0);
        reverted++;
        return {data, bytes};
      }
      assert.equal(r.exceptionError, undefined, functionName + " failed " + bytes);
      const result = decodeFunctionResult({abi, functionName, data:bytes});
      return {data, bytes, logs, result};
    } finally {
      evm.stateManager.originalStorageCache.clear();
      await evm.journal.cleanup();
    }
  };
}

function transfer(chainId, tx) {
  assert.equal(tx.logs.length, 1);
  const [[emitter, topics, bytes]] = tx.logs;
  const event = decodeEventLog({abi:contracts.Token.abi, topics:topics.map(t => bytesToHex(t)),
    data:bytesToHex(bytes), strict:true});
  assert.equal(event.eventName, "Transfer");
  return {chainId:String(chainId), token:bytesToHex(emitter), from:event.args.from.toLowerCase(),
    to:event.args.to.toLowerCase(), amount:String(event.args.amount)};
}

function rejectHistory(record) {
  const rejected = spawnSync(cli, [], {encoding:"utf8", input:JSON.stringify(record)});
  assert.equal(rejected.status, 1, rejected.stdout);
  assert.equal(JSON.parse(rejected.stdout).reason, "invalidTransition");
  invalid++;
}

async function replay(order, branch, amount = 0n, fixture = false) {
  const source = await chain(1, {[resolver]:"Resolver", [escrow]:"Escrow", [pay]:"Token"});
  const target = await chain(10, {[gateway]:"Gateway", [out]:"Token"});
  const id = BigInt(order.id), cap = BigInt(order.cap), units = BigInt(order.units);
  const minimum = BigInt(order.minimum), deadline = BigInt(order.untilTime);
  const start = BigInt(order.fromTime);
  const payload = encodeAbiParameters(
    parseAbiParameters("uint256,address,address,uint256,uint256,uint256,uint256,uint256"),
    [id, order.maker, order.beneficiary, units, minimum, cap, start, deadline]);
  const resolution = await source(resolver, "resolve", [payload]);
  const events = [];
  const record = {
    order, resolverChainId:"1",
    request:{jsonrpc:"2.0", id:1, method:"eth_call", params:[{to:resolver,data:resolution.data},"latest"]},
    response:{jsonrpc:"2.0", id:1, result:resolution.bytes},
    checkedAssumptions:resolution.result.assumptions, events
  };
  const initial = units > max - 500n ? units : units + 500n;
  await source(pay,"mint",[escrow,cap]);
  await source(escrow,"setup",[order]);
  await target(out,"mint",[solver,initial]);
  await target(out,"approve",[gateway,units]);
  await target(gateway,"setup",[order,branch === "aborted"]);
  const balance = async (call, token, who) => (await call(token, "balanceOf", [who])).result;
  const allowance = async () => (await target(out,"allowance",[solver,gateway])).result;
  const chosen = async () => (await target(gateway,"chosen")).result.toLowerCase();
  const src = who => balance(source, pay, who);
  const dst = who => balance(target, out, who);
  assert.equal(await src(escrow), cap);

  // The absence/terminal result is supplied by the test harness. Cross-chain
  // finality and authorization of the test hooks are outside this fixture.
  if (branch === "expired") {
    events.push({event:"expire",orderId:order.id,timestamp:String(deadline + 1n),noFill:true});
    assert.equal(await chosen(), zero);
  } else {
    events.push({event:"choose",recipient});
    const call = {chainId:"10",from:solver,to:gateway,timestamp:String(deadline),
      balance:String(await dst(solver)),allowance:String(await allowance())};
    const args = [id, order.beneficiary, units, recipient];
    if (start > 0n) await target(gateway,"deliver",args,start - 1n,true);
    if (deadline < max) await target(gateway,"deliver",args,deadline + 1n,true);
    assert.equal(await chosen(), zero);
    assert.equal(await allowance(), units);
    const tx = await target(gateway,"deliver",args,deadline,branch === "aborted");
    call.data = tx.data;
    if (branch === "aborted") {
      assert.equal(tx.bytes, toFunctionSelector("Unavailable()"));
      events.push({event:"abort",call,revertData:tx.bytes});
    } else {
      events.push({event:"fill", call, transfer:transfer(10,tx)});
      assert.equal(await chosen(), recipient);
      await target(gateway,"deliver",args,deadline,true);
      if (start > 0n) {
        const early = {...call,timestamp:String(start - 1n)};
        rejectHistory({...record,events:[events[0],{...events[1],call:early}]});
      }
    }
  }
  const fulfilled = branch === "filled";
  assert.equal(await dst(solver), initial - (fulfilled ? units : 0n));
  assert.equal(await dst(order.beneficiary), fulfilled ? units : 0n);
  assert.equal(await allowance(), fulfilled ? 0n : units);
  assert.equal(await chosen(), fulfilled ? recipient : zero);
  await source(escrow,"attest",[await chosen()]);
  const release = (event, qty, to) => source(escrow,event,[id,to,qty]);
  const denied = (event, qty, to) => source(escrow,event,[id,to,qty],0n,true);
  if (fulfilled) {
    await denied("pay",amount,solver);
    await denied("pay",minimum - 1n,recipient);
    if (cap < max) await denied("pay",cap + 1n,recipient);
    await denied("refund",cap,order.maker);
    assert.equal(await src(escrow), cap);
    const tx = await release("pay",amount,recipient);
    events.push({event:"pay", orderId:order.id, transfer:transfer(1,tx)});
    await denied("pay",amount,recipient);
    if (fixture) rejectHistory(read("wrong-recipient"));
  } else {
    await denied("pay",minimum,recipient);
  }
  const refund = cap - amount;
  assert.equal(await src(escrow), refund);
  if (refund > 0n) {
    await denied("refund",refund - 1n,order.maker);
    const tx = await release("refund",refund,order.maker);
    events.push({event:"refund", orderId:order.id, transfer:transfer(1,tx)});
    await denied("refund",refund,order.maker);
    rejectHistory({...record,events:[...events, events.at(-1)]});
  }
  assert.equal(await src(escrow), 0n);
  assert.equal(await src(recipient), amount);
  assert.equal(await src(order.maker), refund);
  assert.equal(await src(solver), 0n);
  if (fixture) {
    const file = "examples/" + branch + ".json";
    assert.equal(JSON.stringify(record, null, 2) + "\n", readFileSync(file,"utf8"));
    execFileSync("python3", ["scripts/verify_intent.py",file,"examples/proofs/" + branch + ".lean"]);
  }
  const report = JSON.parse(execFileSync(cli,[],{input:JSON.stringify(record),encoding:"utf8"}));
  assert.deepEqual(report,{accepted:true,orderId:order.id,outcome:fulfilled ? "fulfilled" : branch,
    fills:fulfilled ? 1 : 0,paid:String(await src(recipient)),refunded:String(await src(order.maker))});
  histories++;
}

await replay(base,"filled",101n,true);
await replay(base,"aborted",0n,true);
await replay(base,"expired",0n,true);
await replay(base,"filled",110n);
await replay(base,"filled",109n);
await replay({...base,id:"7",minimum:"1",cap:"1",fromTime:"0",untilTime:"0"},"filled",1n);
await replay({...base,id:String(max),units:String(max),minimum:String(max-1n),cap:String(max)},"filled",max-1n);
console.log("solc " + solc.version() + " + viem, two local EVM chains: " +
  histories + " matched histories, " + reverted + " reverts, " + invalid + " rejected histories");
