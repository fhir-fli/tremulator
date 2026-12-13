#!/usr/bin/env bash
# The LiveKit lab app's Linux release bundle, built in Ubuntu 24.04
# (Dockerfile.build) into lab/livekit/app/build-u2404/bundle. The project is
# copied into the container, so the laptop's own build/ is untouched; the
# laptop's pub cache is mounted at its own path so the package paths match.
#
#     bash lab/livekit/build_app.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IMG=tremulator-flutter-build:3.47.0
docker image inspect "$IMG" > /dev/null 2>&1 || docker build -t "$IMG" -f "$HERE/Dockerfile.build" "$HERE"
OUT="$HERE/app/build-u2404"
rm -rf "$OUT"
mkdir -p "$OUT"
PUB="${PUB_CACHE:-$HOME/.pub-cache}"
# The app's path dependencies come along at the same relative places: our
# patched flutter_webrtc (third_party/flutter_webrtc) and the two files
# lib/shared links to in packages/tremulator_calls (lab/livekit/PARITY.md).
REPO=$(cd "$HERE/../.." && pwd)
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp/home -e PUB_CACHE="$PUB" \
  -v "$PUB:$PUB" -v "$REPO:/repo:ro" -v "$OUT:/out" "$IMG" bash -c '
    set -euo pipefail
    mkdir -p /tmp/home /tmp/r/lab/livekit/app /tmp/r/third_party /tmp/r/packages/tremulator_calls/lib/src
    cd /repo/lab/livekit/app && tar --exclude=./build --exclude=./build-u2404 --exclude=./.dart_tool -cf - . | tar -xf - -C /tmp/r/lab/livekit/app
    cd /repo/third_party && tar --exclude=./flutter_webrtc/.dart_tool --exclude=./flutter_webrtc/third_party/libwebrtc --exclude=./flutter_webrtc/third_party/downloads -cf - flutter_webrtc | tar -xf - -C /tmp/r/third_party
    cp /repo/packages/tremulator_calls/lib/src/video_guard.dart /repo/packages/tremulator_calls/lib/src/field_trials.dart /tmp/r/packages/tremulator_calls/lib/src/
    cd /tmp/r/lab/livekit/app && flutter pub get --offline && flutter build linux --release
    cp -a build/linux/x64/release/bundle /out/bundle
'
# nm_stub, compiled on the same release (lk_phone.sh runs it on the phone).
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp/home -e PUB_CACHE="$PUB" \
  -v "$PUB:$PUB" -v "$HERE/nm_stub:/src:ro" -v "$OUT:/out" "$IMG" bash -c '
    set -euo pipefail
    mkdir -p /tmp/home /tmp/nm
    cd /src && tar --exclude=./.dart_tool -cf - . | tar -xf - -C /tmp/nm
    cd /tmp/nm && dart pub get --offline && dart compile exe bin/nm_stub.dart -o /out/nm_stub'
for f in "$OUT"/bundle/lib/*.so "$OUT"/nm_stub; do
  # libapp.so names no glibc version, and grep's no-match would end the
  # script under pipefail: hence the `|| true`.
  need=$( { objdump -T "$f" | grep -o "GLIBC_[0-9.]*" || true; } | sort -V | tail -n 1)
  echo "$(basename "$f"): ${need:-none}"
done
# Refuse a bundle that asks for a newer glibc than Ubuntu 24.04's 2.39.
newest=$(for f in "$OUT"/bundle/lib/*.so "$OUT"/nm_stub; do { objdump -T "$f" | grep -o "GLIBC_[0-9.]*" || true; }; done | sort -V | tail -n 1)
if [ "$(printf '%s\nGLIBC_2.39\n' "$newest" | sort -V | tail -n 1)" != "GLIBC_2.39" ]; then
  echo "build_app.sh: the bundle needs $newest, newer than Ubuntu 24.04's GLIBC_2.39" >&2
  exit 1
fi
echo "build_app.sh: newest glibc asked for: $newest"
