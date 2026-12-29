#!/usr/bin/env python3
"""Verify an ERC-7683 record and its exact Lean certificate without executing supplied source."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


class Rejected(Exception):
    """A semantically invalid history or a certificate mismatch."""


def inspect(data, folder):
    if len(data) > 65536:
        raise ValueError("record exceeds 64 KiB")
    source = folder / "Input.json"
    source.write_bytes(data)
    # Feed the exact bytes to the schema checker first. Its bounded parser
    # checks the RPC envelope and rejects duplicate and unknown fields.
    p = subprocess.run([ROOT / ".lake/build/bin/intents", source], cwd=ROOT,
                       capture_output=True, text=True)
    if p.returncode == 1:
        raise Rejected("record rejected " + p.stdout.strip())
    if p.returncode:
        raise ValueError("intents failed " + (p.stdout or p.stderr).strip())
    report = json.loads(p.stdout)
    if report.get("accepted") is not True:
        raise ValueError("unexpected intents report")
    return json.loads(data.decode("utf8")), report


def nat(x):
    if not isinstance(x, str) or not re.fullmatch(r"0|[1-9][0-9]{0,77}", x):
        raise ValueError("expected a canonical uint256 literal")
    return x


def address(x):
    if not isinstance(x, str) or not re.fullmatch("0x[0-9a-f]{40}", x):
        raise ValueError("expected a lowercase address")
    return x


def raw(x):
    if not isinstance(x, str) or not re.fullmatch(r"0x(?:[0-9a-f]{2})*", x):
        raise ValueError("malformed ABI bytes")
    return x[2:]


def packed(x):
    """A possible selector followed by all observed 32-byte words, in order."""
    digits = raw(x)
    start = len(digits) % 64
    if start not in (0, 8):
        raise ValueError("unaligned ABI words")
    parts = [f"(4, 0x{digits[:8]})"] if start else []
    for i in range(start, len(digits), 64):
        parts.append(f"(32, 0x{digits[i:i+64]})")
    return "ABI.pack [\n    " + ",\n    ".join(parts) + "]"


def order(o):
    fields = [nat(o["id"]), address(o["maker"]), address(o["beneficiary"])]
    fields.extend(nat(o[k]) for k in ("units", "minimum", "cap", "fromTime", "untilTime"))
    return "⟨" + ", ".join(fields) + "⟩"


def transfer(t):
    fields = [nat(t["chainId"]), address(t["token"]), address(t["from"]), address(t["to"]), nat(t["amount"])]
    return "⟨" + ", ".join(fields) + "⟩"


def attempt(a):
    data = raw(a["data"])
    if len(data) != 264:
        raise ValueError("expected four delivery arguments")
    args = ", ".join("0x" + data[i:i+64] for i in range(8, len(data), 64))
    fields = [nat(a["chainId"]), address(a["to"]), address(a["from"]), "[" + args + "]"]
    fields.extend(nat(a[k]) for k in ("timestamp", "balance", "allowance"))
    return "⟨" + ", ".join(fields) + "⟩"


def event(e):
    kind = e["event"]
    if kind == "choose":
        return ".choose " + address(e["recipient"])
    if kind == "fill":
        return f'.fill {attempt(e["call"])} {transfer(e["transfer"])}'
    if kind == "abort":
        return f'.abort {attempt(e["call"])} "0x{raw(e["revertData"])}"'
    if kind == "expire" and e["noFill"] is True:
        return f'.expire {nat(e["orderId"])} {nat(e["timestamp"])} true'
    if kind in ("pay", "refund"):
        return f'.{kind} {nat(e["orderId"])} {transfer(e["transfer"])}'
    raise ValueError("unexpected event")


def assumption(a):
    if a["name"] not in ("FrozenEscrowV1", "DestinationFinalityV1"):
        raise ValueError("unsupported assumption")
    return f'("{a["name"]}", {packed(a["data"])})'


def totals(record):
    # Derive each position from observed token transfers independently of
    # the Lean step function. A destination fill never debits source escrow.
    locked = int(nat(record["order"]["cap"]))
    paid = refunded = delivered = 0
    rows = [f"some ⟨{locked}, 0, 0, 0⟩"]
    for e in record["events"]:
        if "transfer" in e:
            value = int(nat(e["transfer"]["amount"]))
            if e["event"] == "fill":
                delivered += value
            elif e["event"] == "pay":
                paid += value
                locked -= value
            elif e["event"] == "refund":
                refunded += value
                locked -= value
        if locked < 0:
            raise ValueError("negative escrow")
        rows.append(f"some ⟨{locked}, {paid}, {refunded}, {delivered}⟩")
    return ",\n  ".join(rows)

def certificate(data, doc, report):
    # No arbitrary user strings, identifiers, file names or Lean expressions
    # enter the template. All transaction bytes are observed input literals.
    tx = doc["request"]["params"][0]
    reviews = ",\n    ".join(assumption(a) for a in doc["checkedAssumptions"])
    events = ",\n    ".join(event(e) for e in doc["events"])
    calls = ",\n    ".join(packed(e["call"]["data"]) for e in doc["events"] if "call" in e)
    outcome = report["outcome"]
    if outcome not in ("fulfilled", "aborted", "expired") or report["fills"] not in (0, 1):
        raise ValueError("invalid settlement outcome")
    proof = f"""import Intents.Evidence

-- scripts/verify_intent.py checks the original byte digest outside Lean.
-- Record SHA-256 {hashlib.sha256(data).hexdigest()}
open Intents
namespace ConcreteIntent
set_option maxRecDepth 8192
set_option maxHeartbeats 4000000

def observed : Evidence := {{
  order := {order(doc["order"])}
  request := {packed(tx["data"])}
  response := {packed(doc["response"]["result"])}
  reviewed := [
    {reviews}]
  events := [
    {events}]
}}

-- Bind the original call bytes, including the selector, to the typed attempts.
theorem calldata :
    {nat(doc["resolverChainId"])} = origin ∧ {address(tx["to"])} = resolver ∧
    observed.events.filterMap Event.calldata = [
    {calls}] := by decide +kernel

theorem layout :
    ABI.wellSized (ABI.requestData observed.order) = true ∧
    ABI.wellSized (ABI.responseData (instructions observed.order)) = true := by decide +kernel

theorem accepted : checkWith ABI.pack observed = .accepted := by decide +kernel

theorem every_prefix : PrefixAccounting observed.order observed.events :=
  checked_prefixes accepted

theorem recipients {{before after : List Event}} {{id : Nat}} {{p : Transfer}}
    (h : observed.events = before ++ .pay id p :: after) :
    ∃ a, before = [.choose p.recipient, .fill a (spend observed.order a.caller)] ∧
      a.arguments = delivery observed.order p.recipient ∧
      p = release p.recipient p.amount ∧
      observed.order.minimum ≤ p.amount ∧ p.amount ≤ observed.order.cap :=
  checked_recipient accepted h

-- Independent transfer sums, in order: locked, paid, refunded, delivered.
theorem positions_match :
    positions observed.order observed.events = [
  {totals(doc)}] := by decide +kernel

theorem result :
    observed.order.id = {nat(report["orderId"])} ∧
    outcome observed.events = some .{outcome} ∧
    total Event.fills observed.events = {nat(str(report["fills"]))} ∧
    total Event.paid observed.events = {nat(report["paid"])} ∧
    total Event.returned observed.events = {nat(report["refunded"])} := by decide +kernel

#print axioms calldata
#print axioms layout
#print axioms accepted
#print axioms every_prefix
#print axioms recipients
#print axioms positions_match
#print axioms result
end ConcreteIntent
"""
    return proof.encode("utf8")


def verify(args):
    with args.record.open("rb") as source:
        data = source.read(65537)
    with tempfile.TemporaryDirectory(prefix="intent-proof-") as directory:
        folder = Path(directory)
        doc, report = inspect(data, folder)
        proof = certificate(data, doc, report)
        if not args.write:
            with args.proof.open("rb") as candidate:
                if candidate.read(len(proof) + 1) != proof:
                    raise Rejected("certificate mismatch with original record bytes")
        generated = folder / "Intent.lean"
        generated.write_bytes(proof)
        result = subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", generated],
                                cwd=ROOT, capture_output=True, text=True)
        if result.returncode:
            raise ValueError("kernel check failed " + (result.stdout or result.stderr).strip())
        if args.write:
            with open(args.proof, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as target:
                target.write(proof)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("record", type=Path)
    parser.add_argument("proof", type=Path)
    parser.add_argument("--write", action="store_true", help="create a new checked certificate")
    try:
        print(json.dumps(verify(parser.parse_args())))
        return 0
    except Rejected as err:
        print(json.dumps({"error": str(err)}), file=sys.stderr)
        return 1
    except (OSError, ValueError, RecursionError, KeyError, TypeError) as err:
        print(json.dumps({"error": str(err)}), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
