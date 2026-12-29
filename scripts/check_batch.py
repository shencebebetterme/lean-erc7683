#!/usr/bin/env python3
"""Check an interleaved batch. Bind the original bytes and replay only regenerated Lean."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CHECKER = ROOT / ".lake/build/bin/intentsBatch"


def run(args):
    with args.input.open("rb") as src:
        raw = src.read(65537)
    if len(raw) > 65536:
        raise ValueError("record exceeds 64 KiB")
    # Lean and Python must see the same file, including non-ASCII and whitespace.
    raw.decode("utf-8")
    with tempfile.TemporaryDirectory(prefix="erc7683-batch-") as directory:
        folder = Path(directory)
        source = folder / "Observed.json"
        source.write_bytes(raw)
        proc = subprocess.run([CHECKER, "--source", source], cwd=ROOT, capture_output=True,
                              timeout=30)
        if proc.returncode not in (0, 1, 2):
            raise ValueError("batch adapter failed")
        result = json.loads(proc.stdout)
        if proc.returncode == 2:
            raise ValueError(result["error"])
        report = result["report"]
        if report["accepted"] is not (proc.returncode == 0):
            raise ValueError("inconsistent checker result")
        digest = hashlib.sha256(raw).hexdigest()
        proof = (f"-- Input SHA-256 {digest} (checked outside Lean)\n" + result["source"]).encode()
        if args.verify:
            with args.verify.open("rb") as candidate:
                if candidate.read(len(proof) + 1) != proof:
                    raise ValueError("certificate mismatch with original bytes or regenerated proof")
        # Never supply the received file or any of its contents to the compiler.
        generated = folder / "Observed.lean"
        generated.write_bytes(proof)
        kernel = subprocess.run(["lake", "env", "lean", "--trust=0", "-s64000",
                                 "-DwarningAsError=true", generated],
                                cwd=ROOT, capture_output=True, timeout=120)
        if kernel.returncode:
            detail = (kernel.stdout + kernel.stderr)[-2000:].decode(errors="replace")
            raise ValueError("kernel check failed " + detail)
        if args.write:
            with open(args.write, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as f:
                f.write(proof)
    print(json.dumps(report, sort_keys=True))
    return proc.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("input", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--write", type=Path, help="create a new kernel-checked proof, including refusals")
    mode.add_argument("--verify", type=Path, help="check exact bytes and repeat kernel verification")
    try:
        return run(parser.parse_args())
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as exc:
        print(json.dumps({"error": str(exc)}))
        return 2


if __name__ == "__main__":
    sys.exit(main())
