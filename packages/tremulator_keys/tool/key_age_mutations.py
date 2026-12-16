#!/usr/bin/env python3
"""Removes each part of the key ages (docs/DECISIONS.md D22) from lib/src in
turn and runs the whole keys suite, to show every part has a test that fails
without it. Restores the files afterwards, even on failure. Writes one
result line per mutation to OUT/summary.txt as it goes, and each run's
output to OUT/<name>.out.

    python3 tool/key_age_mutations.py OUT_DIR [NAME ...]

Run from packages/tremulator_keys. Every line of summary.txt should name at
least one failing test.
"""
import pathlib
import subprocess
import sys

# name -> (file, old, new). Each old text must occur once.
MUTATIONS = {
    "noleafcheck": ("lib/src/conversation.dart",
                    "if (row != null && _same(row.leafKey, leaf)) {",
                    "if (row != null) {"),
    "nopackagetime": ("lib/src/conversation.dart",
                      "final since = _ages.takePackage(leaf) ?? _now();",
                      "final since = _now();"),
    "noconfirmage": ("lib/src/conversation.dart",
                     "    if (await isMember()) {\n      await keyAge();\n    }\n",
                     ""),
    "nostartage": ("lib/src/key_store.dart",
                   "    final c = conversation(r.groupId);\n    await c.keyAge();\n    return c;\n  });\n\n  /// Joins",
                   "    final c = conversation(r.groupId);\n    return c;\n  });\n\n  /// Joins"),
    "norejoinage": ("lib/src/key_store.dart",
                    "    final c = conversation(r.groupId);\n    await c.keyAge();\n    return Rejoined(",
                    "    final c = conversation(r.groupId);\n    return Rejoined("),
    "nocount": ("lib/src/conversation.dart",
                "    await keyAge();\n    _ages.countSent(id);",
                "    await keyAge();"),
    "noforget": ("lib/src/conversation.dart",
                 "    _ages.forget(id);\n", ""),
    "nokey": ("lib/src/age_store_io.dart",
              "        ..execute(\"PRAGMA key = '$hex'\")\n", ""),
    # Added after the fresh review of 2026-12-16 found these untested.
    "nocipher": ("lib/src/age_store_io.dart",
                 "  if (!encrypted) {", "  if (false) {"),
    "noprune": ("lib/src/key_store.dart",
                "      ages.forgetPackagesBefore(clock().subtract(keyPackageLifetime));\n",
                ""),
    "noagesclose": ("lib/src/key_store.dart",
                    "      // Nothing opened here outlives a failed open.\n      ages.close();\n",
                    "      // Nothing opened here outlives a failed open.\n"),
    "noengineclose": ("lib/src/key_store.dart",
                      "      if (engine != null) {\n        await guarded(engine.close);\n      }\n",
                      ""),
    "noguard": ("lib/src/age_store_io.dart",
                "    } on SqliteException catch (e) {\n      throw KeysError('key ages: ${e.message}');",
                "    } on KeysError {\n      rethrow;"),
}


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    names = sys.argv[2:] or list(MUTATIONS)
    with open(out / "summary.txt", "a") as summary:
        for m in names:
            file, old, new = MUTATIONS[m]
            path = pathlib.Path(file)
            # The baseline must be the committed file: a run killed before
            # its finally leaves a mutation that the next run would read
            # as good.
            if subprocess.run(["git", "diff", "--quiet", "--", file]).returncode:
                sys.exit(f"{file} differs from git; restore it before a run")
            good = path.read_text()
            assert good.count(old) == 1, (m, old)
            path.write_text(good.replace(old, new))
            try:
                try:
                    r = subprocess.run(["dart", "test", "-j", "1"],
                                       capture_output=True, text=True,
                                       timeout=600)
                except subprocess.TimeoutExpired as e:
                    text = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
                    (out / f"{m}.out").write_text(text)
                    print(f"{m}: timed out after 600 s (counts as failing)",
                          file=summary, flush=True)
                    continue
                (out / f"{m}.out").write_text(r.stdout + r.stderr)
                failing = sorted({l.split(": ", 1)[-1].replace(" [E]", "")
                                  for l in r.stdout.splitlines()
                                  if l.endswith("[E]")})
                print(f"{m}: {len(failing)} failing: {' | '.join(failing)}",
                      file=summary, flush=True)
            finally:
                path.write_text(good)


if __name__ == "__main__":
    main()
