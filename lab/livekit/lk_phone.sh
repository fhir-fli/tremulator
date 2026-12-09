#!/bin/bash
# The LiveKit lab phone's start: a system D-Bus with nm_stub on it (the
# LiveKit Flutter SDK will not connect on Linux without NetworkManager
# answering; lkchk-nokey 2026-12-08: "Connection failed ... address =
# /var/run/dbus/system_bus_socket" from connectivity_plus), then the calls
# lab's phone start (calls_phone.sh), unchanged.
set -u
dbus-daemon --config-file=/etc/lab-system-bus.conf --fork --print-pid > /tmp/dbus.pid 2> /tmp/dbus.log
/usr/local/bin/nm_stub > /tmp/nm_stub.log 2>&1 &
for _ in $(seq 1 40); do grep -q "primaryOwner" /tmp/nm_stub.log 2>/dev/null && break; sleep 0.25; done
if ! grep -q "primaryOwner" /tmp/nm_stub.log 2>/dev/null; then
  echo "nm_stub did not take its name: $(cat /tmp/nm_stub.log /tmp/dbus.log 2>/dev/null)" > /tmp/phone-failed
  exec sleep infinity
fi
exec /usr/local/bin/calls_phone.sh
