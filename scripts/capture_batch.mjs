// Deterministic local EVM calls. There is no RPC, wallet, signing or external chain.
import assert from "node:assert/strict";
import {spawnSync} from "node:child_process";
import {mkdirSync, readdirSync, readFileSync, writeFileSync} from "node:fs";
import {join} from "node:path";
import {createCustomCommon, Mainnet} from "@ethereumjs/common";
import {createEVM} from "@ethereumjs/evm";
import {createAddressFromString, createZeroAddress} from "@ethereumjs/util";
import {decodeEventLog, decodeFunctionResult, encodeFunctionData, hexToBytes, bytesToHex} from "viem";
import solc from "solc";

const output = process.argv[2], check = output === "--check";
assert(process.argv.length === 3, "usage: node scripts/capture_batch.mjs NEW_DIRECTORY | --check");
if (!check) {
  mkdirSync(output, {recursive:true});
  assert.deepEqual(readdirSync(output), [], "capture directory must be empty");
}
const sources = Object.fromEntries(["Profile.sol","Interleaved.sol"].map(name =>
  [name,{content:readFileSync("tests/" + name,"utf8")}]));
const compiled = JSON.parse(solc.compile(JSON.stringify({
  language:"Solidity", sources, settings:{optimizer:{enabled:true}, evmVersion:"prague",
    outputSelection:{"*":{"*":["abi","evm.deployedBytecode.object"]}}}
})));
assert.deepEqual((compiled.errors ?? []).filter(e => e.severity === "error"), []);
const contracts = {...compiled.contracts["Interleaved.sol"], Token:compiled.contracts["Profile.sol"].Token};
const account = c => "0x" + c.repeat(40);
const [pool, pay, gateway, out, maker, beneficiary, recipient, solver] =
  ["1","2","3","4","a","b","c","d"].map(account);
const start = 1700000000n;

async function chain(chainId, deployment) {
  const common = createCustomCommon({chainId}, Mainnet, {hardfork:"prague"});
  assert.equal(common.chainId(), BigInt(chainId));
  const evm = await createEVM({common});
  for (const [address, name] of Object.entries(deployment)) {
    const code = hexToBytes("0x" + contracts[name].evm.deployedBytecode.object);
    await evm.stateManager.putCode(createAddressFromString(address), code);
  }
  // One-based call ordinals include setup. Read-only queries do not consume a slot.
  let ordinal = 0;
  return async function call(to, functionName, args = []) {
    const {abi} = contracts[deployment[to]];
    const isStatic = abi.some(x => x.name === functionName && x.stateMutability === "view");
    if (!isStatic) ordinal++;
    const timestamp = start + BigInt(ordinal);
    const data = encodeFunctionData({abi, functionName, args});
    const block = {header:{number:1n, timestamp, coinbase:createZeroAddress(), difficulty:0n,
      prevRandao:new Uint8Array(32), gasLimit:30000000n, getBlobGasPrice:() => undefined}};
    try {
      const {execResult:r} = await evm.runCall({block, caller:createAddressFromString(solver),
        to:createAddressFromString(to), gasLimit:10000000n, data:hexToBytes(data), isStatic});
      const bytes = bytesToHex(r.returnValue);
      assert.equal(r.exceptionError, undefined, functionName + " failed " + bytes);
      const result = decodeFunctionResult({abi, functionName, data:bytes});
      return {logs:r.logs ?? [], result, ordinal, chainId:String(chainId), to, data, timestamp};
    } finally {
      evm.stateManager.originalStorageCache.clear();
      await evm.journal.cleanup();
    }
  };
}

function decoded([emitter, topics, bytes], name) {
  const {eventName, args} = decodeEventLog({abi:contracts[name].abi, strict:true,
    topics:topics.map(t => bytesToHex(t)), data:bytesToHex(bytes)});
  return {emitter:bytesToHex(emitter), eventName, args};
}

function observe(tx, event) {
  const filling = event === "fill";
  assert.equal(tx.logs.length, 2);
  const token = decoded(tx.logs[0], "Token");
  const log = decoded(tx.logs[1], filling ? "BatchGateway" : "BatchPool");
  assert.equal(log.eventName, {fill:"Delivered", pay:"Paid", refund:"Refunded"}[event]);
  assert.equal(log.emitter, tx.to);
  assert.equal(token.eventName, "Transfer");
  assert.equal(token.emitter, filling ? out : pay);
  const transfer = {chainId:tx.chainId, token:token.emitter, from:token.args.from.toLowerCase(),
    to:token.args.to.toLowerCase(), amount:String(token.args.amount)};
  const source = filling ? {chainId:String(log.args.chainId), escrow:log.args.pool.toLowerCase()}
    : {chainId:tx.chainId, escrow:log.emitter};
  const site = {chainId:tx.chainId, call:String(tx.ordinal), logIndex:"1"};
  const row = {event, source, orderId:String(log.args.id), site, emitter:log.emitter, transfer};
  if (event === "pay") {
    row.claim = {chainId:String(log.args.chainId), call:String(log.args.receipt),
      logIndex:String(log.args.logIndex)};
  }
  return row;
}

function terms(chain, id, units, minimum, cap, payout, who = recipient) {
  const order = {id:String(id), maker, beneficiary, units:String(units), minimum:String(minimum),
    cap:String(cap), fromTime:String(start), untilTime:String(start + 60n)};
  return {source:{chainId:String(chain), escrow:pool}, order, recipient:who, payout:BigInt(payout)};
}

const standard = [
  terms(1,42,1000,101,110,101),
  terms(137,42,1000,101,140,101),
  terms(1,7,850,60,64,64,account("e"))
];
const alternate = [
  terms(1,9,1200,120,130,126),
  terms(137,9,1200,75,90,90),
  terms(1,21,640,58,77,62,account("e")),
  terms(137,37,330,8,11,9)
];

async function record(mode) {
  const alt = mode === "alternate";
  const plan = alt ? alternate : standard;
  const origin = new Map();
  const target = await chain(10, {[gateway]:"BatchGateway", [out]:"Token"});
  const sourceFor = x => origin.get(x.source.chainId);
  const balance = async (call, token, who) => (await call(token,"balanceOf",[who])).result;
  const totalUnits = plan.reduce((n, x) => n + BigInt(x.order.units), 0n);
  await target(out, "mint", [solver,totalUnits]);
  await target(out, "approve", [gateway,totalUnits]);
  for (const x of plan) {
    const {chainId, escrow} = x.source;
    if (!origin.has(chainId)) origin.set(chainId, await chain(Number(chainId), {[escrow]:"BatchPool", [pay]:"Token"}));
    const source = sourceFor(x);
    await source(pay,"mint",[escrow,x.order.cap]);
    await source(escrow,"open",[x.order]);
    await target(gateway,"configure",[chainId,escrow,x.order]);
  }
  const orders = [];
  for (const x of plan) {
    const opening = await balance(sourceFor(x),pay,pool);
    assert.equal(opening, (await sourceFor(x)(pool,"reserved")).result);
    orders.push({source:x.source, order:x.order, recipient:x.recipient, opening:String(opening)});
  }

  // The bug happens before the call. All three EVMs run normally, including
  // the local per-pool replay protection. The exported log is never patched.
  const relay = new Map(), rows = [];
  function relayKey(x) {
    return mode === "reused" ? x.order.id : [x.source.chainId, x.source.escrow, x.order.id].join("/");
  }
  async function deliver(i) {
    const x = plan[i], o = x.order;
    const before = await balance(target,out,solver);
    const allowance = (await target(out,"allowance",[solver,gateway])).result;
    const args = [x.source.chainId,pool,o.id,o.beneficiary,o.units,x.recipient];
    const tx = await target(gateway,"deliver",args);
    const row = observe(tx,"fill");
    row.call = {chainId:tx.chainId, to:tx.to, from:solver, data:tx.data, timestamp:String(tx.timestamp),
      balance:String(before), allowance:String(allowance)};
    assert.deepEqual(row.source, x.source);
    assert.equal(row.transfer.amount, o.units);
    assert.equal(await balance(target,out,solver), before - BigInt(o.units));
    assert.equal((await target(out,"allowance",[solver,gateway])).result, allowance - BigInt(o.units));
    if (!relay.has(relayKey(x))) relay.set(relayKey(x), row.site);
    rows.push(row);
  }

  const snapshots = new Map();
  async function release(i, event) {
    const x = plan[i], originCall = sourceFor(x);
    const before = await balance(originCall,pay,pool);
    const args = [x.order.id];
    if (event === "pay") {
      const peer = mode === "swapped" && i < 2 ? plan[1-i] : x;
      const ref = relay.get(relayKey(peer));
      args.push(x.recipient, x.payout, ref.chainId, ref.call, ref.logIndex);
    }
    const tx = await originCall(pool,event,args);
    const row = observe(tx,event);
    const after = await balance(originCall,pay,pool);
    assert.equal(after, (await originCall(pool,"reserved")).result);
    assert.equal(before - after, BigInt(row.transfer.amount));
    assert.deepEqual(row.source, x.source);
    assert.equal(row.transfer.to, event === "pay" ? x.recipient : x.order.maker);
    const cache = snapshots.get(x.source.chainId);
    row.remaining = String(mode === "stale" && i === 0 && event === "pay" ? cache : after);
    snapshots.set(x.source.chainId, after);
    rows.push(row);
  }
  const settle = i => release(i,"pay"), refund = i => release(i,"refund");
  if (alt) {
    await deliver(1); await deliver(2); await deliver(0); await settle(1); await settle(0);
    await deliver(3); await settle(3); await refund(0); await settle(2); await refund(3); await refund(2);
  } else {
    await deliver(0); await deliver(2); await settle(2); await deliver(1);
    await settle(0); await settle(1); await refund(1); await refund(0);
  }
  assert.equal(await balance(target,out,solver), 0n);
  assert.equal(await balance(target,out,beneficiary), totalUnits);
  for (const [chainId, source] of origin) {
    assert.equal(await balance(source,pay,pool), 0n);
    const expected = new Map();
    for (const x of plan.filter(e => e.source.chainId === chainId)) {
      expected.set(x.recipient, (expected.get(x.recipient) ?? 0n) + x.payout);
      expected.set(maker, (expected.get(maker) ?? 0n) + BigInt(x.order.cap) - x.payout);
    }
    for (const [who, n] of expected) assert.equal(await balance(source,pay,who), n);
  }
  return {format:"interleaved-v1", orders, rows};
}

const cases = [
  ["interleaved","accepted"],["alternate","accepted"],["reused","foreignDelivery"],
  ["swapped","foreignDelivery"],["stale","poolBalance"]
];
const observations = {};
for (const [mode, reason] of cases) {
  const note = observations[mode] = await record(mode);
  const file = mode + ".json", bytes = JSON.stringify(note, null, 2) + "\n";
  if (check) {
    assert.equal(readFileSync(join("examples/batch",file),"utf8"), bytes);
    const answer = spawnSync(".lake/build/bin/intentsBatch", [], {input:JSON.stringify(note), encoding:"utf8"});
    assert.equal(answer.status, reason === "accepted" ? 0 : 1, answer.stdout);
    const report = JSON.parse(answer.stdout);
    assert.equal(report.reason, reason);
    assert.equal(report.individual, true);
  } else {
    writeFileSync(join(output,file), bytes, {flag:"wx"});
  }
}
// Independent comparisons of recordings. Exactly the acknowledgements or
// cache readings differ. Every actual token movement remains identical.
const {interleaved, reused, swapped, stale} = observations;
assert.deepEqual(reused.rows[5].claim, interleaved.rows[4].claim);
assert.deepEqual(swapped.rows[4].claim, interleaved.rows[5].claim);
assert.deepEqual(swapped.rows[5].claim, interleaved.rows[4].claim);
assert.equal(stale.rows[4].remaining, interleaved.rows[2].remaining);
for (const note of [reused, swapped, stale]) {
  assert.deepEqual(note.orders, interleaved.orders);
  assert.deepEqual(note.rows.map(x => x.transfer), interleaved.rows.map(x => x.transfer));
}
console.log("solc " + solc.version() + " + viem, five batches on local EVMs 1 / 137 / 10, " +
  Object.values(observations).reduce((n,t) => n + t.rows.length, 0) + " pairs of Transfer and protocol logs");
