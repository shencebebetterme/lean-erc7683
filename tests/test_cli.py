"""Offline black-box tests against the binary. Uses only Python's standard library."""

import copy
import itertools
import json
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / ".lake/build/bin/intents"
MAX = 2**256 - 1


def example(name):
    return json.loads((ROOT / "examples" / (name + ".json")).read_text())


def change(obj, path, value):
    result = copy.deepcopy(obj)
    cursor = result
    for key in path[:-1]:
        cursor = cursor[key]
    cursor[path[-1]] = value
    return result


def flip(data, index):
    return data[:index] + ("1" if data[index] == "0" else "0") + data[index + 1:]


FILLED = example("filled")
EXPIRED = example("expired")
ABORTED = example("aborted")
ORDER = example("order")
CHOOSE, FILL, PAY, SURPLUS = FILLED["events"]
EXPIRE, REFUND = EXPIRED["events"]
ABORT = ABORTED["events"][1]
FULL = change(PAY, ["transfer", "amount"], ORDER["cap"])


def result(amount=0, reason="expired"):
    return {"accepted": True, "orderId": "42", "fills": int(amount != 0),
            "outcome": "fulfilled" if amount else reason,
            "paid": str(amount), "refunded": str(110 - amount)}


class Checker(unittest.TestCase):
    def run_lines(self, rows, code=0, resolve=False):
        lines = [r if isinstance(r, str) else json.dumps(r) for r in rows]
        proc = subprocess.run([BIN] + (["--resolve"] if resolve else []),
                              input="\n".join(lines) + "\n", text=True, capture_output=True,
                              timeout=60)
        self.assertEqual(proc.returncode, code, proc.stderr or proc.stdout[:300])
        outputs = [json.loads(line) for line in proc.stdout.splitlines()]
        self.assertEqual(len(outputs), len(lines))
        return outputs

    def rejected(self, cases, reason=None):
        for index, record in enumerate(self.run_lines(cases, code=1)):
            self.assertIs(record["accepted"], False, index)
            if reason:
                self.assertEqual(record["reason"], reason, index)

    def malformed(self, cases, resolve=False):
        for index, record in enumerate(self.run_lines(cases, code=2, resolve=resolve)):
            self.assertIn("error", record, index)

    def test_published_fixtures(self):
        for name, expected in [("filled", result(101)), ("expired", result()), ("aborted", result(reason="aborted")),
                               ("wrong-recipient", "paymentDue"), ("double-refund", "closed")]:
            proc = subprocess.run([BIN, ROOT / "examples" / (name + ".json")],
                                  capture_output=True, text=True, timeout=10)
            if isinstance(expected, dict):
                self.assertEqual(proc.returncode, 0)
                self.assertEqual(json.loads(proc.stdout), expected)
            else:
                self.assertEqual(proc.returncode, 1)
                self.assertEqual(json.loads(proc.stdout), {
                    "accepted": False, "reason": "invalidTransition", "eventIndex": 2,
                    "phase": expected,
                })
        [preview] = self.run_lines([ORDER], resolve=True)
        self.assertEqual(preview, {k: FILLED[k] for k in ("request", "response", "resolverChainId")}
                         | {"assumptions": FILLED["checkedAssumptions"]})

    def test_order_constraints(self):
        bad = [ORDER | {k: v} for k, v in [
            ("id", "0"), ("units", "0"), ("minimum", "0"), ("minimum", "111"),
            ("cap", "100"), ("untilTime", "1699999999"), ("maker", "0x" + "0" * 40),
            ("maker", "0x" + "1" * 40), ("beneficiary", "0x" + "3" * 40),
            ("beneficiary", "0x" + "0" * 40),
        ]]
        for output in self.run_lines(bad, code=1, resolve=True):
            self.assertEqual(output, {"accepted": False, "reason": "invalidOrder"})
        self.malformed([ORDER | {"id": v} for v in
                        ["", "01", "1.0", "0x1", "-1", 1, True, str(MAX + 1)]], resolve=True)
        exact = ORDER | {"fromTime": "0", "untilTime": "0", "minimum": str(MAX),
                         "cap": str(MAX), "units": str(MAX), "id": str(MAX)}
        [preview] = self.run_lines([exact], resolve=True)
        self.assertIn("f" * 64, preview["response"]["result"])

    def test_rpc_and_schema(self):
        self.malformed([
            change(FILLED, ["resolverChainId"], "10"),
            change(FILLED, ["request", "method"], "eth_sendTransaction"),
            change(FILLED, ["request", "params", 0, "to"], ORDER["maker"]),
            change(FILLED, ["request", "params", 1], "pending"),
            change(FILLED, ["response", "id"], "1"),
            change(FILLED, ["response", "jsonrpc"], "1.0"),
            change(FILLED, ["events", 1, "call", "data"], "0x1234"),
            change(FILLED, ["events", 1, "call", "data"], flip(FILL["call"]["data"], 2)),
            change(FILLED, ["events", 1, "call", "data"], FILL["call"]["data"] + "00"),
            change(FILLED, ["events", 0, "recipient"], "0x" + "A" * 40),
            change(FILLED, ["events", 0, "recipient"], "0x1234"),
            change(FILLED, ["events", 1, "call", "allowance"], str(MAX + 1)),
            change(FILLED, ["events", 0, "event"], "other"),
            change(ABORTED, ["events", 1, "revertData"], "0xa3b8915fgf"),
            change(ABORTED, ["events", 1, "revertData"], "0xa3b8915ff"),
            FILLED | {"extra": "unexpected"},
            {"result": "0x00"},
            json.dumps(FILLED).replace('"id": "42"', '"id":"7","id":"42"'),
            json.dumps(FILLED).replace('"id": "42"', r'"\u0069d":"7","id":"42"'),
            json.dumps(FILLED) + " false",
            "[" * 20 + "]" * 20, " " * 65537,
        ])

    def test_checks_every_abi_word(self):
        data = FILLED["request"]["params"][0]["data"]
        result_bytes = FILLED["response"]["result"]
        self.rejected([change(FILLED, ["request", "params", 0, "data"], flip(data, i))
                       for i in [2, *range(10, len(data), 64)]], "wrongRequest")
        self.rejected([change(FILLED, ["response", "result"], flip(result_bytes, i))
                       for i in range(2, len(result_bytes), 64)], "wrongResponse")
        self.rejected([change(FILLED, ["response", "result"], result_bytes + "00"),
                       change(FILLED, ["response", "result"], result_bytes[:-2])], "wrongResponse")
        self.rejected([change(FILLED, ["order", "id"], "43")], "wrongRequest")
        reviews = FILLED["checkedAssumptions"]
        self.rejected([FILLED | {"checkedAssumptions": v} for v in
                       [[], reviews[:1], reviews[::-1], reviews + reviews[:1],
                        change(reviews, [0, "name"], "Unknown"),
                        change(reviews, [1, "data"], "0x")]], "missingReview")

    def test_call_and_transfer_fields(self):
        args = FILL["call"]["data"]
        invalid = [change(FILLED, ["events", 1, "call", k], v) for k, v in [
            ("timestamp", "1699999999"), ("timestamp", "1700000061"), ("chainId", "1"),
            ("balance", "999"), ("allowance", "999"), ("from", CHOOSE["recipient"]),
            ("to", ORDER["maker"]), *[("data", flip(args, i)) for i in range(73, 266, 64)],
        ]]
        invalid.extend(change(FILLED, ["events", i, "transfer", k], v)
                       for i in [1, 2, 3] for k, v in [
                           ("to", "0x" + "f" * 40), ("from", ORDER["maker"]),
                           ("token", ORDER["maker"]), ("amount", "1"), ("chainId", "11"),
                       ])
        invalid.extend([
            change(FILLED, ["events", 0, "recipient"], ORDER["maker"]),
            change(FILLED, ["events", 2, "orderId"], "41"),
            change(FILLED, ["events", 3, "orderId"], "41"),
            change(ABORTED, ["events", 1, "revertData"], "0x00000000"),
            change(EXPIRED, ["events", 0, "timestamp"], ORDER["untilTime"]),
            change(EXPIRED, ["events", 0, "orderId"], "43"),
            change(EXPIRED, ["events", 0, "noFill"], False),
        ])
        self.rejected(invalid, "invalidTransition")
        self.assertEqual(self.run_lines([
            change(FILLED, ["events", 1, "call", "timestamp"], ORDER["fromTime"]),
            change(ABORTED, ["events", 1, "revertData"], ABORT["revertData"] + "deadbeef"),
        ]), [result(101), result(reason="aborted")])

    def test_independent_numeric_model(self):
        # A valid completed transfer satisfies a simple interval and a balance equation.
        amounts = list(range(98, 114)) + [0, MAX]
        cases, expected = [], []
        for amount, refund in itertools.product(amounts, range(13)):
            pay = change(PAY, ["transfer", "amount"], str(amount))
            events = [CHOOSE, FILL, pay]
            if refund:
                events.append(change(SURPLUS, ["transfer", "amount"], str(refund)))
            cases.append(FILLED | {"events": events})
            expected.append(result(amount) if 101 <= amount <= 110 and amount + refund == 110 else None)
        for actual, expect in zip(self.run_lines(cases, code=1), expected):
            self.assertEqual(actual if actual["accepted"] else None, expect)

    def test_exhaustive_short_sequences(self):
        # Direct grammar over eight concrete event kinds, independent of Lean's step function.
        alphabet = dict(C=CHOOSE, F=FILL, A=ABORT, X=EXPIRE, P=PAY, M=FULL, S=SURPLUS, R=REFUND)
        allowed = {"CFPS": result(101), "CFM": result(110), "CAR": result(reason="aborted"),
                   "CXR": result(), "XR": result()}
        words = ["".join(es) for n in range(5) for es in itertools.product(alphabet, repeat=n)]
        self.assertEqual(len(words), 4681)
        for start in range(0, len(words), 128):
            batch = words[start:start + 128]
            records = [FILLED | {"events": [alphabet[e] for e in word]} for word in batch]
            for word, actual in zip(batch, self.run_lines(records, code=1)):
                self.assertEqual(actual if actual["accepted"] else None, allowed.get(word), word)


if __name__ == "__main__":
    unittest.main(verbosity=2)
