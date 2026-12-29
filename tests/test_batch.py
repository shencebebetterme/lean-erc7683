"""Offline checks over the local-EVM recordings, their projections and independent edits."""

from copy import deepcopy
from hashlib import sha256
from itertools import combinations, permutations, product
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[1]
BATCH = ROOT / ".lake/build/bin/intentsBatch"
SINGLE = ROOT / ".lake/build/bin/intents"
CLI = [sys.executable, "-S", "scripts/check_batch.py"]
SAMPLES = ROOT / "examples/batch"
POSITIVE = ("interleaved", "alternate")
NEGATIVE = ("reused", "swapped", "stale")
NAMES = POSITIVE + NEGATIVE
MAX = str(2**256 - 1)


def path(name):
    return SAMPLES / (name + ".json")


def load(name):
    return json.loads(path(name).read_bytes())


BASE = load("interleaved")
ROWS = BASE["rows"]
ESCROW = BASE["orders"][0]["source"]["escrow"]


def edit(route, value):
    record = deepcopy(BASE)
    node = record
    for key in route[:-1]:
        node = node[key]
    node[route[-1]] = value
    return record


def rewrite_word(data, index, value):
    off = 10 + index * 64
    return data[:off] + format(value, "064x") + data[off + 64:]


def run_lines(records, status, program=(BATCH,)):
    lines = [r if isinstance(r, str) else json.dumps(r, separators=(",", ":")) for r in records]
    reply = subprocess.run(program, cwd=ROOT, text=True, capture_output=True,
                           input="\n".join(lines) + "\n", timeout=60)
    if reply.returncode != status:
        raise AssertionError((program, reply.returncode, reply.stderr, reply.stdout[:500]))
    items = [json.loads(line) for line in reply.stdout.splitlines()]
    if len(items) != len(lines):
        raise AssertionError((len(items), len(lines)))
    return items


def project_single(book, entry, envelope):
    # Drop the joined receipt and pool data, normalize chain and sender to the
    # original profile, and select the final four original delivery words.
    o = entry["order"]
    events = [{"event": "choose", "recipient": entry["recipient"]}]
    for r in book["rows"]:
        if r["source"] != entry["source"] or r["orderId"] != o["id"]:
            continue
        if r["event"] == "fill":
            call = r["call"] | {"data": "0x71c793ec" + r["call"]["data"][10 + 2*64:]}
            events.append(dict(event="fill", call=call, transfer=r["transfer"]))
        else:
            transfer = r["transfer"] | {"chainId": "1", "from": ESCROW}
            events.append(dict(event=r["event"], orderId=o["id"], transfer=transfer))
    return dict(order=o, resolverChainId="1", request=envelope["request"],
                response=envelope["response"], checkedAssumptions=envelope["assumptions"], events=events)


def cli(file, code, *options, env=None):
    run = subprocess.run(CLI + [file, *options], cwd=ROOT, capture_output=True, text=True,
                         timeout=120, env=env)
    if run.returncode != code:
        raise AssertionError((file, options, code, run.returncode, run.stdout, run.stderr))
    return json.loads(run.stdout)


class BatchTests(unittest.TestCase):
    def check_controls(self, root, sources, template):
        # Compile only fresh trusted certificates with the local typed controls.
        chunks = ["import Intents.Batch"]
        for label, source in sources.items():
            name = label.replace("-", "_")
            body = source.decode().split("import Intents.Batch\n", 1)[1]
            chunks.append(f"namespace {name}\n{body}\nend {name}")
        chunks.append((ROOT / "tests" / template).read_text())
        controls = root / "Controls.lean"
        controls.write_text("\n\n".join(chunks))
        lean = subprocess.run(["lake", "env", "lean", "--trust=0", "-s64000", "-DwarningAsError=true",
                               f"--root={root}", "-o", root / "Controls.olean", controls],
                              cwd=ROOT, text=True, capture_output=True, timeout=120)
        self.assertEqual(lean.returncode, 0, lean.stdout + lean.stderr)
        paths = subprocess.check_output(["lake", "env", "printenv", "LEAN_PATH"],
                                        cwd=ROOT, text=True).strip()
        subprocess.run(["lake", "env", "env", "LEAN_PATH=" + str(root) + os.pathsep + paths,
                        "leanchecker", "Controls"], cwd=ROOT, check=True, timeout=120)

    def test_pool_credits_and_cross_chain_control(self):
        cases = {"stale-credit": 2, "actual-credit": 2, "late-credit": 3,
                 "refund-credit": 4, "other-chain": None}
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            sources, files = {}, {}
            for name, index in cases.items():
                files[name] = ROOT / "examples/pools" / (name + ".json")
                trace = json.loads(files[name].read_bytes())
                target = root / (name + ".lean")
                code = int(index is not None)
                report = cli(files[name], code, "--write", target)
                self.assertEqual(report, cli(files[name], code, "--verify", target))
                sources[name] = target.read_bytes()
                if name in ("late-credit", "other-chain"):
                    self.assertEqual(sources[name], (ROOT / "examples/proofs" / target.name).read_bytes())
                self.assertTrue(report["individual"])
                self.assertEqual(report["reason"], "poolCredit" if code else "accepted")
                self.assertEqual(report["eventIndex"], index)
                if code:
                    self.assertEqual(report["conflict"], dict(
                        source=dict(chainId="1", escrow=ESCROW, orderId="7"),
                        chainId="1", escrow="0x" + "e"*40, amount="64"))
                    self.assertIn(b"theorem conflict : Intents.Batch.creditAt", sources[name])
                # Independently account for every physical source-token transfer,
                # including receipts after a pool's last outbound transfer.
                balances = {(m["source"]["chainId"], m["source"]["escrow"]): int(m["opening"])
                            for m in trace["orders"]}
                discrepancies = []
                for i, row in enumerate(trace["rows"]):
                    transfer = row["transfer"]
                    if transfer["token"] != "0x" + "2"*40:
                        continue
                    sender = (transfer["chainId"], transfer["from"])
                    receiver = (transfer["chainId"], transfer["to"])
                    amount = int(transfer["amount"])
                    balances[sender] -= amount
                    if receiver in balances:
                        balances[receiver] += amount
                    if balances[sender] != int(row["remaining"]):
                        discrepancies.append((i, balances[sender], int(row["remaining"])))
                self.assertEqual(discrepancies, [(3, 64, 0)] if name == "stale-credit" else [])
                self.assertEqual(sorted(balances.values()), [0, 64] if code else [0, 0])
            # The same verdict and conflict cannot authorize a proof swap.
            for a, b in permutations(cases, 2):
                err = cli(files[a], 2, "--verify", root / (b + ".lean"))
                self.assertIn("certificate mismatch", err["error"])
            self.check_controls(root, sources, "PoolControls.lean.in")

    def test_all_five_captures_and_sixteen_single_projections(self):
        docs = [load(n) for n in NAMES]
        summaries = run_lines(docs, 1)
        self.assertEqual([r["reason"] for r in summaries],
                         ["accepted", "accepted", "foreignDelivery", "foreignDelivery", "poolBalance"])
        self.assertEqual([r["eventIndex"] for r in summaries], [None, None, 5, 4, 4])
        self.assertEqual([r["distinctClaims"] for r in summaries], [3, 4, 2, 3, 3])
        self.assertEqual(summaries[2]["conflict"], {
            "pay": dict(chainId="137", escrow=ESCROW, orderId="42"),
            "delivery": dict(chainId="1", escrow=ESCROW, orderId="42"),
            "claim": dict(chainId="10", call="6", logIndex="1"), "earlierPayment": 4})
        self.assertEqual(summaries[4]["conflict"],
                         dict(chainId="1", escrow=ESCROW, expected="9", observed="110"))
        for doc, note in zip(docs, summaries):
            self.assertTrue(note["individual"])
            self.assertEqual(len(doc["orders"]), note["orders"])
            self.assertEqual(len(doc["rows"]), note["rows"])
            self.assertEqual(note["fills"], note["orders"])
            self.assertEqual(note["payments"], note["orders"])
            sources = {p["source"]["chainId"] for p in doc["orders"]}
            self.assertEqual(len(sources), len(note["pools"]))
            for pool in note["pools"]:
                d = dict(chainId=pool["chainId"], escrow=pool["escrow"])
                caps = sum(int(m["order"]["cap"]) for m in doc["orders"] if m["source"] == d)
                self.assertEqual(str(caps), pool["funded"])
                for event, field in (("pay", "paid"), ("refund", "refunded")):
                    value = sum(int(r["transfer"]["amount"]) for r in doc["rows"]
                                if r["source"] == d and r["event"] == event)
                    self.assertEqual(str(value), pool[field])
        for doc, note in zip(docs[2:], summaries[2:]):
            self.assertEqual(note["pools"], summaries[0]["pools"])
            self.assertEqual([r["transfer"] for r in doc["rows"]], [r["transfer"] for r in ROWS])
        orders = [(doc, m) for doc in docs for m in doc["orders"]]
        envelopes = run_lines([m["order"] for _, m in orders], 0, (SINGLE, "--resolve"))
        records = [project_single(doc, m, e) for (doc, m), e in zip(orders, envelopes)]
        replies = run_lines(records, 0, (SINGLE,))
        self.assertEqual(len(replies), 16)
        self.assertTrue(all(r["accepted"] and r["outcome"] == "fulfilled" for r in replies))

    def test_every_per_chain_order_preserving_merge(self):
        # Lane 10 emits A42, A7, B42. Pool A pays 7 and then 42. Pool B pays 42.
        # Independent oracle: delivery must precede its payment in the merge.
        cases, expected = [], []
        for dst in combinations(range(8), 3):
            for a in combinations(sorted(set(range(8)) - set(dst)), 3):
                b = sorted(set(range(8)) - set(dst) - set(a))
                merged = [None] * 8
                for slot, index in zip((*dst, *a, *b), (0, 1, 3, 2, 4, 7, 5, 6)):
                    merged[slot] = ROWS[index]
                cases.append(BASE | {"rows": merged})
                expected.append(dst[1] < a[0] and dst[0] < a[1] and dst[2] < b[0])
        self.assertEqual((len(cases), sum(expected)), (560, 20))
        self.assertEqual([r["accepted"] for r in run_lines(cases, 1)], expected)

    def test_all_claim_allocations_including_unknown_slot(self):
        refs = [ROWS[i]["site"] for i in (1, 0, 3)] + [ROWS[0]["site"] | {"call": "99"}]
        cases = []
        for assignment in product(refs, repeat=3):
            rows = list(ROWS)
            for i, ref in zip((2, 4, 5), assignment):
                rows[i] = rows[i] | {"claim": ref}
            cases.append(BASE | {"rows": rows})
        reports = run_lines(cases, 1)
        self.assertEqual(len(reports), 64)
        self.assertTrue(all(r["individual"] for r in reports))
        self.assertEqual([doc for doc, r in zip(cases, reports) if r["accepted"]], [BASE])
        self.assertTrue(all(r["accepted"] or r["reason"] == "foreignDelivery" for r in reports))

    def test_keys_use_pool_as_well_as_chain(self):
        # Both 42s now originate on chain 1 in different pools.
        doc = deepcopy(BASE)
        other = dict(chainId="1", escrow="0x" + "6" * 40)
        doc["orders"][1]["source"] = other
        rows = doc["rows"]
        for i in (3, 5, 6):
            rows[i]["source"] = other
        call = rows[3]["call"]
        call["data"] = rewrite_word(rewrite_word(call["data"], 0, 1), 1, int(other["escrow"], 16))
        for i in (5, 6):
            rows[i]["site"].update(chainId="1", call=str(i+2))
            rows[i]["emitter"] = other["escrow"]
            rows[i]["transfer"].update({"chainId": "1", "from": other["escrow"]})
        rows[7]["site"]["call"] = "9"
        good, wrong = run_lines([doc, edit(("orders", 1, "source"), BASE["orders"][0]["source"])], 1)
        self.assertTrue(good["accepted"])
        self.assertEqual(len(good["pools"]), 2)
        self.assertEqual(wrong["reason"], "duplicateOrder")

    def test_reject_mutations(self):
        cases = [(BASE | {"orders": []}, "emptyBook"),
                 (BASE | {"orders": BASE["orders"] * 2}, "duplicateOrder"),
                 (BASE | {"rows": []}, "badHistory"),
                 (BASE | {"rows": ROWS + [ROWS[-1]]}, "outOfOrder"),
                 (edit(("rows", 1, "site"), ROWS[0]["site"]), "outOfOrder"),
                 (edit(("rows", 1, "site", "call"), "5"), "outOfOrder"),
                 (edit(("orders", 0, "opening"), MAX), "badFunding"),
                 (edit(("orders", 0, "source", "chainId"), "10"), "badFunding"),
                 (edit(("orders", 0, "recipient"), ROWS[2]["transfer"]["to"]), "badHistory")]
        miss = "0x" + "f" * 40
        for i, r in enumerate(ROWS):
            cases.append((BASE | {"rows": ROWS[:i] + ROWS[i+1:]}, "badHistory"))
            for fields, value, reason in (
                (("orderId",), "91", "unboundRow"), (("source", "escrow"), miss, "unboundRow"),
                (("site", "logIndex"), "0", "unboundRow"), (("site", "call"), "0", "unboundRow"),
                (("site", "chainId"), "11", "unboundRow"), (("emitter",), miss, "unboundRow"),
                (("transfer", "chainId"), "11", "unboundRow"), (("transfer", "to"), miss, "badHistory"),
                (("transfer", "token"), miss, "badHistory"), (("transfer", "amount"), "1", "badHistory"),
                (("transfer", "from"), miss, "badHistory" if r["event"] == "fill" else "unboundRow")
            ):
                cases.append((edit(("rows", i, *fields), value), reason))
            if r["event"] == "fill":
                for word in range(6):
                    data = rewrite_word(r["call"]["data"], word, 0)
                    cases.append((edit(("rows", i, "call", "data"), data),
                                  "unboundRow" if word < 2 else "badHistory"))
                for key in ("balance", "allowance", "timestamp"):
                    cases.append((edit(("rows", i, "call", key), "0"), "badHistory"))
            else:
                cases.append((edit(("rows", i, "remaining"), MAX), "poolBalance"))
            if r["event"] == "pay":
                for key in ("chainId", "call", "logIndex"):
                    cases.append((edit(("rows", i, "claim", key), "0"), "foreignDelivery"))
        results = run_lines([v for v, _ in cases], 1)
        for n, ((_, expected), actual) in enumerate(zip(cases, results)):
            self.assertFalse(actual["accepted"], n)
            self.assertEqual(expected, actual["reason"], n)
        self.assertEqual(len(results), 146)

    def test_malformed(self):
        raw = json.dumps(BASE)
        data = ROWS[0]["call"]["data"]
        cases = [
            raw + " junk", raw + (" " * 65536), "[" * 20 + "]" * 20,
            raw.replace('"id": "42"', r'"id":"1","\u0069d":"42"', 1),
            raw.replace('"rows":', '"rows":[],"rows":', 1),
            BASE | {"format": "interleaved-v0"}, BASE | {"rows": ROWS * 3}, BASE | {"ignored": True},
            edit(("rows", 2, "event"), "cancel"), edit(("orders", 0, "recipient"), "0xBAD"),
            edit(("rows", 4, "claim"), ROWS[0]["site"] | {"extra": "1"}),
            edit(("rows", 0, "call", "data"), "0xdeadbeef" + data[10:]),
            edit(("rows", 0, "call", "data"), data[:-2]),
            edit(("rows", 0, "call", "data"), data + "00"),
            edit(("rows", 0, "call", "data"), data[:-1] + "Z"),
        ]
        for v in ("", "00", "-1", "1.5", "0xff", str(2**256), 1, False, "0\n#eval 1"):
            cases.append(edit(("rows", 0, "site", "call"), v))
        self.assertEqual(len(cases), 24)
        for report in run_lines(cases, 2):
            self.assertIn("error", report)

    def test_proofs_and_wrong_pairs(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            proofs, sources = {}, {}
            artifact = root / "Unexpected.lean"
            for n in NAMES:
                code = int(n in NEGATIVE)
                proofs[n] = root / (n + ".lean")
                report = cli(path(n), code, "--write", proofs[n])
                self.assertEqual(report, cli(path(n), code, "--verify", proofs[n]))
                self.assertEqual(report, cli(path(n), code))
                self.assertIs(report["accepted"], not code)
                sources[n] = proofs[n].read_bytes()
                if n in ("interleaved", "reused"):
                    self.assertEqual(sources[n], (ROOT / "examples/proofs" / (n + ".lean")).read_bytes())
                self.assertIn(sha256(path(n).read_bytes()).hexdigest().encode(), sources[n])
                self.assertFalse(proofs[n].stat().st_mode & 0o077)
                self.assertIn(b"theorem violates" if code else b"theorem result", sources[n])
                changed = root / (n + ".json")
                changed.write_bytes(path(n).read_bytes() + b"\n")
                self.assertIn("certificate mismatch", cli(changed, 2, "--verify", proofs[n])["error"])
                fresh = root / ("New" + n + ".lean")
                self.assertEqual(report, cli(changed, code, "--write", fresh))
                self.assertNotEqual(fresh.read_bytes(), sources[n])
                self.assertEqual(fresh.read_bytes().splitlines()[1:], sources[n].splitlines()[1:])
            # All 20 distinct pairings, including proof exchanges between refusals.
            for a, b in permutations(NAMES, 2):
                err = cli(path(a), 2, "--verify", proofs[b])
                self.assertIn("certificate mismatch", err["error"])
                self.assertEqual(proofs[b].read_bytes(), sources[b])
            marker = root / "marker"
            for n in ("interleaved", "reused"):
                for changed in [sources[n][:-1], sources[n] + f'#eval IO.FS.writeFile "{marker}" "ran"\n'.encode()]:
                    artifact.write_bytes(changed)
                    self.assertIn("certificate mismatch", cli(path(n), 2, "--verify", artifact)["error"])
                    self.assertFalse(marker.exists())
            cli(path("interleaved"), 2, "--write", proofs["interleaved"])
            self.assertEqual(proofs["interleaved"].read_bytes(), sources["interleaved"])
            malformed = root / "Bad.json"
            for raw in (b"\xff", b"{" + b" " * 65536, b"[]", b'{"orders":[],"orders":[]}'):
                malformed.write_bytes(raw)
                candidate = root / "Invalid.lean"
                self.assertIn("error", cli(malformed, 2, "--write", candidate))
                self.assertFalse(candidate.exists())

            self.check_controls(root, sources, "BatchControls.lean.in")

    def test_maximum_uint256_payout(self):
        m = deepcopy(BASE["orders"][0])
        m["order"].update(cap=MAX, minimum=MAX)
        m["opening"] = MAX
        paid = deepcopy(ROWS[4])
        paid["transfer"]["amount"] = MAX
        paid["remaining"] = "0"
        with TemporaryDirectory() as d:
            p = Path(d) / "Full.json"
            p.write_text(json.dumps(BASE | {"orders": [m], "rows": [ROWS[0], paid]}))
            proof = Path(d) / "Full.lean"
            answer = cli(p, 0, "--write", proof)
            self.assertEqual(answer["pools"][0]["paid"], MAX)
            self.assertEqual(answer, cli(p, 0, "--verify", proof))


if __name__ == "__main__":
    unittest.main(verbosity=2)
