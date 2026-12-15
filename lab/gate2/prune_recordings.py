#!/usr/bin/env python3
"""Delete old call recordings under lab/gate2/results to keep the disk from filling.

Recordings (screen and sound, and the sound packet logs) stay on disk only
(.gitignore, Grey 2026-10-16); the numbers taken from them are committed in
results/<label>.jsonl and the RESULTS write-ups. A recording is needed only to
measure that call again, so this keeps:

  * every recording modified in the last --keep-days days (default 7);
  * every recording in a run named by lab/gate2/recordings-keep.txt (runs an
    open item still needs);
  * every file git tracks (calls1-5 recordings were committed before the rule).

Without --delete it only lists what it would delete. Each deleted file is
written to --log as it goes (Grey 2026-12-14 approved the 7-day rule + keep list).
"""

import argparse
import fnmatch
import os
import subprocess
import sys
import time
from pathlib import Path

LAB = Path(__file__).resolve().parent
RESULTS = LAB / "results"
KEEP_FILE = LAB / "recordings-keep.txt"
REPO = LAB.parent.parent

# The recording patterns .gitignore keeps out of git for lab/gate2/results.
SUFFIXES = (".mp4", ".mkv", ".wav", "_sent_record.log", "_heard_record.log")
EXTRA = {"pulse-stamp-check/a_record.log", "pulse-stamp-check/b_record.log"}


def keep_globs():
    out = []
    for line in KEEP_FILE.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            out.append(line)
    return out


def tracked():
    res = subprocess.run(
        ["git", "-C", str(REPO), "ls-files", "-z", "lab/gate2/results"],
        check=True, capture_output=True)
    return {REPO / p for p in res.stdout.decode().split("\0") if p}


def is_recording(rel):
    return rel in EXTRA or rel.endswith(SUFFIXES)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keep-days", type=float, default=7)
    ap.add_argument("--delete", action="store_true")
    ap.add_argument("--log", required=True, help="file listing each deleted (or would-delete) path")
    a = ap.parse_args()
    if a.keep_days < 1:
        ap.error("--keep-days must be at least 1 (a live run writes recordings today)")

    globs = keep_globs()
    git_files = tracked()
    cutoff = time.time() - a.keep_days * 86400
    n = size = kept_recent = kept_listed = kept_tracked = 0
    with open(a.log, "a") as log:
        for root, _dirs, files in os.walk(RESULTS):
            for name in files:
                p = Path(root) / name
                rel = p.relative_to(RESULTS).as_posix()
                if not is_recording(rel):
                    continue
                run = rel.split("/", 1)[0]
                try:
                    st = p.stat()
                except FileNotFoundError:  # removed since the walk listed it
                    continue
                if p in git_files:
                    kept_tracked += 1
                elif any(fnmatch.fnmatchcase(run, g) for g in globs):
                    kept_listed += 1
                elif st.st_mtime >= cutoff:
                    kept_recent += 1
                else:
                    if a.delete:
                        p.unlink()
                    n += 1
                    size += st.st_size
                    print(f"{'deleted' if a.delete else 'would delete'} {st.st_size} {rel}",
                          file=log, flush=True)
    verb = "deleted" if a.delete else "would delete"
    print(f"{verb} {n} files, {size / 1e9:.1f} GB; kept {kept_recent} recent, "
          f"{kept_listed} in listed runs, {kept_tracked} tracked", flush=True)


if __name__ == "__main__":
    sys.exit(main())
