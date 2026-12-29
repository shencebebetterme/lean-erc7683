"""Offline replay and mutation tests for the byte-bound intent certificates."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

VERIFY = [sys.executable, "scripts/verify_intent.py"]
RECORD = Path("examples/filled.json")
PROOF = Path("examples/proofs/filled.lean")


def check(record, proof, code=0, message=None, write=False):
    args = VERIFY + (["--write"] if write else []) + [record, proof]
    p = subprocess.run(args, text=True, capture_output=True, timeout=40)
    assert p.returncode == code, (args, p.returncode, p.stdout, p.stderr[:500])
    if not code:
        return json.loads(p.stdout)
    if message:
        assert message in json.loads(p.stderr)["error"], p.stderr


for name, outcome in (("filled", "fulfilled"), ("aborted", "aborted"), ("expired", "expired")):
    report = check("examples/" + name + ".json", "examples/proofs/" + name + ".lean")
    assert report["outcome"] == outcome
    assert int(report["paid"]) + int(report["refunded"]) == 110

with TemporaryDirectory() as dirname:
    root = Path(dirname)
    fresh = root / "Fresh.lean"
    supplied = root / "Supplied.lean"
    other = root / "Changed.json"
    marker = root / "untrusted-source-ran"
    check(RECORD, fresh, write=True)
    assert fresh.read_bytes() == PROOF.read_bytes()
    assert not fresh.stat().st_mode & 0o077
    check(RECORD, fresh, 2, write=True)
    assert fresh.read_bytes() == PROOF.read_bytes()
    check("examples/expired.json", fresh, 1, "certificate mismatch")
    for case in ("wrong-recipient", "double-refund"):
        check("examples/" + case + ".json", supplied, 1, "invalidTransition", write=True)
        assert not supplied.exists()

    other.write_bytes(RECORD.read_bytes() + b"\n")
    check(other, fresh, 1, "certificate mismatch")
    # This is valid evidence for the same payout, but a different balance reading.
    other.write_text(RECORD.read_text().replace('"balance": "1500"', '"balance": "1501"'))
    check(other, fresh, 1, "certificate mismatch")
    report = check(other, root / "New.lean", write=True)
    assert report["paid"] == "101"
    other.write_text(RECORD.read_text().replace('"id": "42"', '"id":"17","id":"42"'))
    check(other, supplied, 2, "duplicate", write=True)
    assert not supplied.exists()
    other.write_bytes(RECORD.read_bytes() + b" " * 65536)
    check(other, supplied, 2, "64 KiB", write=True)
    assert not supplied.exists()
    supplied.write_text(PROOF.read_text() + f'\n#eval IO.FS.writeFile "{marker}" "unexpected"\n')
    check(RECORD, supplied, 1, "certificate mismatch")
    assert not marker.exists()

    # Only mutate fixed numeric fields in a fresh trusted template. A digest
    # or a CLI success alone must never be sufficient to pass the kernel.
    forged = root / "Forged.lean"
    source = fresh.read_text()
    mutations = [("0xe4056186", "0xe4056187"), ("000920),", "000921),"),
                 ("0x71c793ec", "0x71c793ed"), ("cc, 101⟩", "cd, 101⟩"),
                 ("⟨9, 101, 0, 1000⟩", "⟨8, 101, 0, 1000⟩")]
    for old, new in mutations:
        assert source.count(old) == 1, old
        forged.write_text(source.replace(old, new))
        p = subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", forged],
                           text=True, capture_output=True, timeout=30)
        assert p.returncode == 1 and ("decide" in p.stdout or "reduced" in p.stdout), p.stdout[:500]

print("Verified 3 concrete histories, input binding and 5 kernel failures on altered observations")
