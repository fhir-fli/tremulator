#!/usr/bin/env python3
"""E2, the Dart part: each check in tremulator_keys' vector test must go red
when the thing it checks is broken (lab/e2/RESULTS.md lists six). Written
2026-12-08 because the 2026-11-20 "each check was seen red" kept no log.

For each mutation: a fresh copy of packages/tremulator_keys in a scratch
folder, one exact text replacement (refused unless the text occurs exactly
once), then `dart test test/mls_vectors_test.dart`. The unmutated copy runs
first and must pass. One JSON line per run to stdout, flushed.

    python3 lab/e2/dart_mutations.py > lab/e2/results/dart_mutations.jsonl
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PKG = os.path.join(HERE, "..", "..", "packages", "tremulator_keys")

MUTATIONS = [
    ("none", None, None, None),
    ("a damaged length", "lib/src/mls_message.dart",
     "n = (n << 8) | b[at + i];", "n = (n << 8) | (b[at + i] ^ 1);"),
    ("a GroupInfo with a byte added", "test/mls_vectors_test.dart",
     "final m = _hex(c['mls_group_info']! as String);",
     "final m = Uint8List.fromList([..._hex(c['mls_group_info']! as String), 0]);"),
    ("a welcome relabelled as a key package", "lib/src/mls_message.dart",
     "if (kind != wireFormat) {",
     "if (kind != wireFormat && !(kind == 3 && wireFormat == _keyPackage)) {"),
    ("unwrap dropping a byte", "lib/src/mls_message.dart",
     "return Uint8List.sublistView(message, r.at);",
     "return Uint8List.sublistView(message, r.at + 1);"),
    ("a proposal reported as a commit", "lib/src/peek.dart",
     "case 'proposal':\n      return BlobKind.proposal;",
     "case 'proposal':\n      return BlobKind.commit;"),
    ("the epoch off by one", "lib/src/peek.dart",
     "return mlsMessageExtractEpoch(messageBytes: blob);",
     "return mlsMessageExtractEpoch(messageBytes: blob) + BigInt.one;"),
]

scratch = tempfile.mkdtemp(prefix="dartmut-", dir=os.environ.get("TMPDIR"))
code = 0
try:
    for name, path, old, new in MUTATIONS:
        d = os.path.join(scratch, re.sub(r"\W+", "_", name))
        shutil.copytree(PKG, d, ignore=shutil.ignore_patterns(".dart_tool", "build"))
        if path:
            p = os.path.join(d, path)
            s = open(p).read()
            if s.count(old) != 1:
                sys.exit(f"{name}: text occurs {s.count(old)} times in {path}")
            open(p, "w").write(s.replace(old, new))
        subprocess.run(["dart", "pub", "get", "--offline"], cwd=d, capture_output=True, check=True)
        t = subprocess.run(["dart", "test", "--reporter", "expanded", "test/mls_vectors_test.dart"],
                           cwd=d, capture_output=True, text=True)
        failed = sorted(set(re.findall(r"\[E\]\s*$|\s(\S[^\n]*?) \[E\]", t.stdout)) - {""})
        m = re.findall(r"\+(\d+)(?: -(\d+))?: (?:Some tests failed|All tests passed)", t.stdout)
        passed, red = (int(m[-1][0]), int(m[-1][1] or 0)) if m else (None, None)
        row = {"mutation": name, "file": path, "exit": t.returncode, "passed": passed, "failed": red,
               "failed_tests": failed}
        print(json.dumps(row), flush=True)
        if (name == "none") != (t.returncode == 0):
            code = 1
finally:
    shutil.rmtree(scratch)
sys.exit(code)
