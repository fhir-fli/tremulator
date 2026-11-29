#!/bin/bash
# Starts the phone's virtual screen and sound card, then waits. calls.py runs
# the app and the media tools in it with docker exec.
set -u
mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
# XVFB_EXTRA: more Xvfb arguments, set by Dockerfile.browser (none here).
# SCREEN: the screen's size; calls.py --split-screen passes 2560x720, the
# app on the left half and the picture this phone sends on the right.
Xvfb :0 -screen 0 ${SCREEN:-1280x720}x24 -nolisten tcp ${XVFB_EXTRA:-} > /tmp/xvfb.log 2>&1 &
for _ in $(seq 1 40); do xdpyinfo > /dev/null 2>&1 && break; sleep 0.25; done
pulseaudio --start --exit-idle-time=-1 > /tmp/pulse.log 2>&1
for _ in $(seq 1 40); do pactl info > /dev/null 2>&1 && break; sleep 0.25; done
pactl load-module module-null-sink sink_name=mic > /dev/null
pactl load-module module-null-sink sink_name=speaker > /dev/null
pactl set-default-source mic.monitor
pactl set-default-sink speaker
if xdpyinfo > /dev/null 2>&1 && pactl info > /dev/null 2>&1; then
  touch /tmp/phone-ready
else
  echo "screen or sound did not start" > /tmp/phone-failed
fi
exec sleep infinity
