#!/usr/bin/env python3
"""Gate 2 order step 4 (docs/GATE2-CALLS-PLAN.md): the app on a real Android
phone, Grey's Pixel 7 (Grey 2026-12-05: the OnePlus is in use), as Alice,
the field phone, calling Bob, the lab's Linux app in Docker on this laptop,
the consultant. Gate 1's layout (lab/baseline/README.md): only the field
phone's link is shaped, both directions, on the laptop.

Where this differs from Gate 1, and why: Gate 1's Android joined the
laptop's own hotspot and shape.sh shaped the whole hotspot interface. The
laptop now has no Ethernet (enp1s0f0 no carrier, 2026-12-05), so a hotspot
would take its only uplink (lab/baseline/hotspot.sh: never cut it). The
Pixel stays on the home Wi-Fi and the laptop shapes only the packets to and
from the Pixel's address on its Wi-Fi interface: same netem numbers, same
place (the laptop), one more radio hop (phone to router to laptop).

The far side, in Docker on this laptop as calls.py runs it: fhirant (port
published), the relay (coturn in the phone image; 3478 and its relay ports
published, telling clients the laptop's address), Bob (split screen: his
moving pattern on the right half, sent as his picture; the app on the left,
recorded: what arrived from the Pixel). The Pixel's own screen and sound
are recorded by Android's screenrecord over USB (what arrived from Bob;
no sound; scrcpy works on this phone only without --time-limit, whose timer
crashes it, RESULTS-pixel.md). Bob plays the
coded click track into his microphone once the Pixel connects, as in E5
matched (--clicks-from bob).

    python3 lab/gate2/pixel_call.py --label px1 --profile none [--call-s 60]
        [--serial 29081FDH2000E6] [--webrtc-log info]
    python3 lab/gate2/pixel_call.py --label pxv --profile P2 --validate
(`--validate`: pings to the Pixel unshaped, shaped, unshaped; no call.)
(`--no-clicks`: Bob plays no click track; the call carries silence.)
(`--voice`: time Bob's clicks to the Pixel's loudspeaker with the laptop's
microphone; the phone makes noise.)

`--profile`: none, P1, P2, P3 (labkit.PROFILES numbers), each optionally
`-blocked` (Bob drops packets to and from the Pixel's address, so the call
must go through the relay). `--plant-changed-fingerprint`: the Pixel reads
Bob's description with a digit of his certificate fingerprint changed; the
call must fail (E1/E3's negative). Raw files land in
results/<label>/<profile>/, one summary line in results/<label>.jsonl.
The camera films whatever it faces (Grey 2026-12-05: pointed at the
ceiling); its picture and the room's sound reach Bob's recordings, which
stay on disk only (.gitignore: *.mp4, *.mkv).
"""
import atexit
import base64
import ipaddress
import json
import os
import re
import signal
import subprocess
import sys
import time

from labkit import PORTS, PROFILES, REPO, dx, freeze_spans, ip_of, sh, start_server, stop_server, utc
from voice_delay import call_track, measure as voice_measure, record_cmd

HERE = os.path.dirname(os.path.abspath(__file__))
SUMMARY = os.path.join(HERE, "calls_summary.py")
APK = os.path.join(REPO, "app", "build", "app", "outputs", "flutter-apk", "app-profile.apk")
PKG = "dev.fhirfli.tremulator"
FILES = f"/sdcard/Android/data/{PKG}/files"
SRV_IMG = "tremulator-g2-server:latest"
PHONE_IMG = "tremulator-g2-calls:latest"
SHAPE_IMG = "tremulator-lab:latest"
NET = "tremulator-g2c-ext"
SRV, TURN, BOB = "g2c-srv", "g2c-turn", "g2c-bob"
WIFI = "wlp2s0"
IFB = "ifb1"  # not shape.sh's ifb0
TURN_PORT = 3478
# Outside Linux's ephemeral range (32768-60999 here): 49152-49199 collided
# with a port the laptop already held (pxe1 P1-blocked, 49167/udp).
RELAY_PORTS = (30000, 30047)
SCREEN = "2560x720"
PATTERN_X = 1280
ALICE_CROP = "1080:600:0:900"
PATTERN_BOB = "testsrc2=size=1280x720:rate=30,hue=h=180"


def arg(flag, default=None):
    return sys.argv[sys.argv.index(flag) + 1] if flag in sys.argv else default


label = arg("--label")
profile = arg("--profile", "none")
call_s = int(arg("--call-s", "60"))
serial = arg("--serial", "29081FDH2000E6")
webrtc_log = arg("--webrtc-log")
plant = "--plant-changed-fingerprint" in sys.argv
# No clicks from Bob (Grey 2026-12-06: they beeped through the room). The
# Pixel plays the call on its loudspeaker whatever the app asks: the plugin
# prefers the loudspeaker to the earpiece (third_party/flutter_webrtc
# AudioSwitchManager.java, lines 136-140), so --earpiece was dropped. Nothing
# measured hears the clicks (screenrecord records no sound); Bob then sends
# silence, not clicks, the one difference from the lab's census.
no_clicks = "--no-clicks" in sys.argv
# Voice delay at the Pixel, Gate 1's way (lab/baseline/README.md, clap test):
# the laptop's microphone hears the Pixel's loudspeaker. Sent = what went
# into Bob's microphone (his mic.monitor), heard = the laptop's microphone;
# both recorded by voice_delay.record_cmd on this machine's clock (Bob's
# container shares it), read by voice_delay.measure. The phone plays sound:
# run only when Grey has said the noise is acceptable (2026-12-06).
voice = "--voice" in sys.argv
# The Pixel's call volume during a --voice call (of 15), set back after.
VOICE_VOLUME = 15
# pxvo1 at 10: the beeps stood ~5 times the room's noise at the laptop's
# microphone, too few to read (RESULTS-pixel.md).
# --call-volume N: the Pixel's call volume (1-15) during the call, set back
# at exit: normal end, an exception, or SIGTERM (the batch scripts' `timeout`
# sends it; Python runs atexit hooks on none of a signal's deaths unless the
# signal is turned into SystemExit, as below). SIGKILL cannot be caught.
# The volume read back after the restore is printed. --voice alone means
# VOICE_VOLUME.
# Bob's clicks play on the Pixel's loudspeaker (the plugin forces it), so a
# run with clicks makes noise at the call volume: Grey agreed to clicks at 1
# on 2026-12-07.
call_volume_set = arg("--call-volume", str(VOICE_VOLUME) if voice else None)
if call_volume_set is not None and not (call_volume_set.isdigit() and 1 <= int(call_volume_set) <= 15):
    raise SystemExit(f"--call-volume {call_volume_set}: must be 1-15 (STREAM_VOICE_CALL's range)")
if not label:
    raise SystemExit(__doc__)
base = profile.removesuffix("-blocked")
blocked = profile.endswith("-blocked")
if base != "none" and base not in ("P1", "P2", "P3"):
    raise SystemExit(f"--profile {profile}: none, P1, P2, P3, optionally -blocked")
outroot = os.path.join(HERE, "results", label)
host_d = os.path.join(outroot, profile)
d = f"/out/{profile}"
if os.path.exists(host_d):
    # A call that ended before its summary line: kept aside, never mixed
    # with the new one's files.
    os.rename(host_d, f"{host_d}-incomplete-{time.strftime('%Y%m%d%H%M%S')}")
os.makedirs(host_d)
summary = open(os.path.join(HERE, "results", f"{label}.jsonl"), "a")


def log(rec):
    rec = {"run": label, "t": time.strftime("%Y-%m-%dT%H:%M:%S"), **rec}
    summary.write(json.dumps(rec) + "\n")
    summary.flush()
    print(json.dumps(rec), flush=True)


def adb(*args, timeout=60):
    return sh(["adb", "-s", serial, *args], timeout=timeout)


def address(dev_cmd):
    m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", dev_cmd)
    if not m:
        raise RuntimeError(f"no IPv4 address in: {dev_cmd[:200]}")
    return m.group(1)


def clock_offset():
    """Pixel clock minus laptop clock, seconds, from the tightest of 10
    round trips through adb (the midpoint rule); with the round trip."""
    best = None
    for _ in range(10):
        t0 = time.time()
        out = adb("shell", "date +%s.%N").stdout.strip()
        t1 = time.time()
        rtt = t1 - t0
        if best is None or rtt < best[1]:
            best = (float(out) - (t0 + t1) / 2, rtt)
    return round(best[0], 4), round(best[1], 4)


def tc(script):
    """tc on the laptop's own interfaces, in the lab image on the host
    network (no sudo), as lab/baseline/shape.sh does."""
    r = sh(["docker", "run", "--rm", "--network", "host", "--cap-add", "NET_ADMIN", SHAPE_IMG,
            "sh", "-c", script], timeout=120)
    if r.returncode:
        raise RuntimeError(f"tc failed: {r.stderr[-500:]}")
    return r.stdout


def unshape():
    tc(f"tc qdisc del dev {WIFI} root 2>/dev/null; tc qdisc del dev {WIFI} ingress 2>/dev/null; "
       f"ip link del {IFB} 2>/dev/null; true")


def shape(phone, rate, rtt, loss):
    """The profile's netem (half the round trip and the full loss each way,
    the rate cap both ways: shape.sh's numbers) on packets to the phone
    (WIFI egress) and from it (WIFI ingress, redirected through IFB). All
    other traffic, the laptop's own included, keeps an unshaped band."""
    n = f"delay {rtt / 2}ms loss {loss}% rate {rate}kbit"
    tc(f"""set -e
tc qdisc del dev {WIFI} root 2>/dev/null || true
tc qdisc del dev {WIFI} ingress 2>/dev/null || true
ip link del {IFB} 2>/dev/null || true
tc qdisc add dev {WIFI} root handle 1: prio bands 3 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
tc qdisc add dev {WIFI} parent 1:3 handle 30: netem {n}
tc filter add dev {WIFI} parent 1: protocol ip prio 1 u32 match ip dst {phone}/32 flowid 1:3
ip link add {IFB} type ifb
ip link set {IFB} up
tc qdisc add dev {IFB} root handle 1: netem {n}
tc qdisc add dev {WIFI} handle ffff: ingress
tc filter add dev {WIFI} parent ffff: protocol ip prio 1 u32 match ip src {phone}/32 action mirred egress redirect dev {IFB}
""")
    return n


def setup(laptop):
    """Server, relay and Bob, fresh. The network is made if missing and
    left for the next call (labkit: no network churn)."""
    sh(["docker", "rm", "-f", SRV, TURN, BOB])
    if sh(["docker", "network", "inspect", NET]).returncode:
        sh(["docker", "network", "create", NET], check=True)
    port = PORTS[base]
    sh(["docker", "run", "-d", "--rm", "--name", SRV, "--network", NET, "--cap-add", "NET_ADMIN",
        "-p", f"{port}:{port}", "-v", f"{outroot}:/out", SRV_IMG], check=True)
    lo, hi = RELAY_PORTS
    sh(["docker", "run", "-d", "--rm", "--name", TURN, "--network", NET, "--cap-add", "NET_ADMIN",
        "-p", f"{TURN_PORT}:{TURN_PORT}/udp", "-p", f"{lo}-{hi}:{lo}-{hi}/udp",
        "-v", f"{outroot}:/out", PHONE_IMG, "sleep", "infinity"], check=True)
    sh(["docker", "run", "-d", "--rm", "--name", BOB, "--network", NET, "--cap-add", "NET_ADMIN",
        "-e", f"SCREEN={SCREEN}", "-v", f"{outroot}:/out", PHONE_IMG], check=True)
    for _ in range(60):
        if dx(BOB, "test", "-e", "/tmp/phone-ready", timeout=10).returncode == 0:
            break
        if dx(BOB, "test", "-e", "/tmp/phone-failed", timeout=10).returncode == 0:
            raise RuntimeError(dx(BOB, "cat", "/tmp/phone-failed").stdout)
        time.sleep(1)
    else:
        raise RuntimeError("Bob's screen and sound never ready")
    return port


def start_relay(laptop):
    """coturn, lab:lab, telling every client the laptop's address for its
    relayed ports (--external-ip public/private), so the Pixel reaches them
    through the published ports and Bob through the same address."""
    ip = ip_of(TURN)
    lo, hi = RELAY_PORTS
    subnet = sh(["docker", "network", "inspect", NET, "-f", "{{(index .IPAM.Config 0).Subnet}}"],
                check=True).stdout.strip()
    net = ipaddress.ip_network(subnet)
    dx(TURN, "mkdir", "-p", d)
    sh(["docker", "exec", "-d", TURN, "sh", "-c",
        f"turnserver -n --listening-port {TURN_PORT} --listening-ip {ip} --relay-ip {ip} "
        f"--external-ip {laptop}/{ip} --lt-cred-mech --user lab:lab --realm tremulator.lab "
        f"--no-tls --no-dtls --no-cli --min-port {lo} --max-port {hi} --verbose --log-file stdout "
        f"--simple-log --allowed-peer-ip {net[0]}-{net[-1]} --allowed-peer-ip {laptop} "
        f"> {d}/turn.log 2>&1 & echo $! > {d}/turn.pid"])
    for _ in range(30):
        if dx(TURN, "sh", "-c", f"ss -lun | grep -q '{ip}:{TURN_PORT} '", timeout=10).returncode == 0:
            return ip
        time.sleep(1)
    raise RuntimeError("relay never listened")


def start_pattern():
    """Bob's moving pattern, window pattern-bob on the right half (calls.py
    start_pattern; WM_STATE set so libwebrtc lists it)."""
    sh(["docker", "exec", "-d", BOB, "sh", "-c",
        f"ffplay -loglevel error -noborder -window_title pattern-bob -left {PATTERN_X} -top 0 "
        f"-x 1280 -y 720 -an -f lavfi \"{PATTERN_BOB}\" > /tmp/ffplay.log 2>&1"])
    for _ in range(40):
        r = dx(BOB, "xdotool", "search", "--onlyvisible", "--name", "^pattern-bob$", timeout=10)
        if r.returncode == 0:
            break
        time.sleep(0.25)
    else:
        raise RuntimeError("pattern-bob never mapped")
    dx(BOB, "xprop", "-id", r.stdout.split()[0], "-f", "WM_STATE", "32c", "-set", "WM_STATE", "1,0")


def wait_file_line(path, needle, seconds):
    for _ in range(seconds):
        if os.path.exists(path) and re.search(needle, open(path, errors="replace").read()):
            return True
        time.sleep(1)
    return False


def pixel_log_lines():
    r = adb("shell", f"cat {FILES}/alice.jsonl")
    return r.stdout


def frozen(mp4, start_wall, t0, t1, crop=None):
    """Frozen seconds per minute in [t0, t1] (wall clock) of a recording
    that started at start_wall, freezedetect n=-60dB d=0.5 (Gate 1's)."""
    if not os.path.exists(mp4) or None in (start_wall, t0, t1):
        return None
    length = float(sh(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
                       mp4]).stdout.strip() or 0)
    vf = (f"crop={crop}," if crop else "") + "freezedetect=n=-60dB:d=0.5"
    fd = sh(["ffmpeg", "-hide_banner", "-i", mp4, "-vf", vf, "-map", "0:v", "-f", "null", "-"],
            timeout=900).stderr
    with open(mp4.rsplit(".", 1)[0] + "_freezedetect.txt", "w") as f:
        f.write(fd)
    a, b = t0 - start_wall, min(t1 - start_wall, length)
    inside = [(max(s, a), min(e, b)) for s, e in freeze_spans(fd, length) if e > a and s < b]
    total = sum(e - s for s, e in inside)
    return {"window_s": [round(a, 2), round(b, 2)], "freezes": len(inside), "frozen_s": round(total, 2),
            "frozen_s_per_min": round(total / (b - a) * 60, 2) if b > a else None}


def validate(phone):
    """The instrument under a known condition: 20 pings from the laptop to
    the Pixel with no shaping, then with the profile's (expect about the
    profile's round trip more, and its loss each way), then none again."""
    def ping():
        out = sh(["ping", "-c", "20", "-i", "0.5", "-W", "3", phone], timeout=120).stdout
        m = re.search(r"(\d+)% packet loss.*?(?:= [\d.]+/([\d.]+)/)?", out, re.S)
        rtt = re.search(r"= [\d.]+/([\d.]+)/", out)
        return {"loss_pct": int(m.group(1)) if m else None, "avg_rtt_ms": float(rtt.group(1)) if rtt else None}
    unshape()
    before = ping()
    rate, rtt, loss, _internal = PROFILES[base]
    netem = shape(phone, rate, rtt, loss)
    shaped = ping()
    unshape()
    after = ping()
    log({"validate": profile, "phone": phone, "netem_each_way": netem, "profile_rtt_ms": rtt,
         "profile_loss_pct_each_way": loss, "unshaped": before, "shaped": shaped, "unshaped_after": after})


def laptop_mic():
    """The laptop's own microphone (Gate 1 used it), by name, not the
    default source, which can follow a Bluetooth device."""
    return next(l.split()[1] for l in sh(["pactl", "list", "short", "sources"]).stdout.splitlines()
                if "Mic1__source" in l)


def call_volume():
    out = adb("shell", "cmd media_session volume --stream 0 --get").stdout
    return int(re.search(r"volume is (\d+)", out).group(1))


def voice_result(host_d):
    sent, heard = (os.path.join(host_d, f) for f in ("bob_sent.mkv", "alice_heard.mkv"))
    if not (os.path.exists(sent) and os.path.exists(heard)):
        return {"missing": [os.path.basename(p) for p in (sent, heard) if not os.path.exists(p)]}
    try:
        return voice_measure(sent, heard, os.path.join(host_d, "voice_delay.jsonl"), acoustic=True)
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        return {"error": str(e)[:500]}


def main():
    laptop = address(sh(["ip", "-4", "addr", "show", WIFI]).stdout)
    phone = address(adb("shell", "ip -4 addr show wlan0").stdout)
    if "--validate" in sys.argv:
        validate(phone)
        return
    if adb("shell", "settings get global mobile_data").stdout.strip() != "0":
        raise RuntimeError("the Pixel's mobile data is on: it could leave the shaped path")
    offset, offset_rtt = clock_offset()
    unshape()
    port = setup(laptop)
    netem = None
    if base != "none":
        rate, rtt, loss, _internal = PROFILES[base]
        netem = shape(phone, rate, rtt, loss)
    block = None
    if blocked:
        # calls.py block_direct's way (the phone image has no iptables): Bob
        # silently drops what arrives from the Pixel's address, as a NAT or
        # firewall between them would; the relay's packets come from its
        # own address and pass. The proof is the route each phone reports.
        for cmd in (["tc", "qdisc", "add", "dev", "eth0", "handle", "ffff:", "ingress"],
                    ["tc", "filter", "add", "dev", "eth0", "parent", "ffff:", "protocol", "ip", "prio", "1",
                     "u32", "match", "ip", "src", f"{phone}/32", "action", "drop"]):
            r = dx(BOB, *cmd, user="0")
            if r.returncode:
                raise RuntimeError(f"block: {' '.join(cmd)}: {r.stderr.strip()}")
        block = dx(BOB, "tc", "filter", "show", "dev", "eth0", "ingress", user="0").stdout.count("drop")
    start_server(SRV, profile, port)
    turn_ip = start_relay(laptop)
    dx(BOB, "sh", "-c", f"rm -rf /tmp/state; mkdir -p /tmp/state {d}")
    stop = f"{d}/alice.done"
    start_pattern()
    trials = f"--webrtc-log {webrtc_log} " if webrtc_log else ""
    sh(["docker", "exec", "-d", BOB, "sh", "-c",
        f"/app/tremulator --lab --server http://{ip_of(SRV)}:{port} --name bob --state /tmp/state "
        f"--out {d}/bob.jsonl --video --video-window pattern-bob --audio {trials}"
        f"--turn 'turn:{turn_ip}:{TURN_PORT}?transport=udp' --until-file {stop} "
        f"> {d}/bob.stdout 2>&1; echo $? > {d}/bob.exit"])
    if not wait_file_line(os.path.join(host_d, "bob.jsonl"), '"waiting-for-call"', 90):
        raise RuntimeError("Bob never waited for the call")
    rec_s = call_s + 300
    sh(["docker", "exec", "-d", BOB, "sh", "-c",
        f"date -u +%Y-%m-%dT%H:%M:%S.%NZ > {d}/bob_record.start; exec ffmpeg -y -loglevel error "
        f"-f x11grab -framerate 30 -video_size 1280x720 -i :0 -t {rec_s} -c:v libx264 "
        f"-preset ultrafast -crf 30 -pix_fmt yuv420p {d}/bob_screen.mp4 > {d}/bob_record.log 2>&1"])
    heard_rec = None
    if call_volume_set is not None:
        old_volume = call_volume()
        def restore():
            adb("shell", f"cmd media_session volume --stream 0 --set {old_volume}")
            print(json.dumps({"pixel_call_volume_restored": call_volume(), "was": old_volume}), flush=True)
        atexit.register(restore)
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
        adb("shell", f"cmd media_session volume --stream 0 --set {int(call_volume_set)}")
    if voice:
        sh(["docker", "exec", "-d", BOB, "sh", "-c", record_cmd("mic.monitor", f"{d}/bob_sent", rec_s)])
        heard_rec = subprocess.Popen(["sh", "-c", record_cmd(laptop_mic(), os.path.join(host_d, "alice_heard"),
                                                             rec_s)])
    # The Pixel: fresh state, and its screen recorded from before the call
    # by Android's own screenrecord (scrcpy 4.0 crashed here on 2026-12-05
    # because of its own --time-limit timer, not the phone; RESULTS-pixel.md).
    # screenrecord has no sound, so Bob's clicks are not timed
    # at the Pixel. Its start is stamped on the Pixel's clock just before it
    # starts.
    adb("shell", f"am force-stop {PKG}; rm -rf {FILES}/state {FILES}/alice.jsonl "
                 f"{FILES}/alice.jsonl.webrtc.jsonl {FILES}/alice_screen.mp4 {FILES}/alice_record.start")
    mp4 = os.path.join(host_d, "alice_screen.mp4")
    scr_log = open(os.path.join(host_d, "alice_screenrecord.log"), "w")
    scr = subprocess.Popen(["adb", "-s", serial, "shell",
                            f"date +%s.%N > {FILES}/alice_record.start; exec screenrecord --time-limit 0 "
                            f"{FILES}/alice_screen.mp4"], stdout=scr_log, stderr=subprocess.STDOUT)
    time.sleep(2)
    args = ["--lab", "--server", f"http://{laptop}:{port}", "--name", "alice", "--state", "{files}/state",
            "--out", "{files}/alice.jsonl", "--peer", "bob", "--video", "--camera", "--audio",
            "--speaker", "--turn", f"turn:{laptop}:{TURN_PORT}?transport=udp", "--turn-user", "lab",
            "--turn-pass", "lab", "--call-s", str(call_s)]
    if webrtc_log:
        args += ["--webrtc-log", webrtc_log]
    if plant:
        args += ["--plant-changed-fingerprint"]
    t_launch = time.time()
    adb("shell", f"am start -S -n {PKG}/.MainActivity --es lab "
                 f"{base64.b64encode(json.dumps(args).encode()).decode()}")
    connected = False
    for _ in range(150):
        text = pixel_log_lines()
        if '"event":"connected"' in text.replace(" ", ""):
            connected = True
            break
        if '"run-failed"' in text or '"call-ended"' in text:
            break
        time.sleep(1)
    # The volume as the call has it (the app sets the call's audio mode).
    in_call_volume = call_volume() if connected else None
    clicks = 0
    if connected and not no_clicks:
        clicks = max(1, call_s // 10 - 1)
        call_track(os.path.join(host_d, "click_track.wav"), clicks)
        sh(["docker", "exec", "-d", BOB, "sh", "-c", f"paplay --device=mic {d}/click_track.wav > {d}/click.log 2>&1"])
    for _ in range(call_s + 240):
        text = pixel_log_lines()
        if '"event":"done"' in text.replace(" ", "") or '"run-failed"' in text:
            break
        time.sleep(1)
    alice_wall = round(time.time() - t_launch, 1)
    time.sleep(3)
    adb("shell", "pkill -INT screenrecord")
    try:
        scr.wait(timeout=30)
    except subprocess.TimeoutExpired:
        scr.kill()
    scr_log.close()
    dx(BOB, "touch", stop)
    for _ in range(60):
        if dx(BOB, "test", "-e", f"{d}/bob.exit", timeout=10).returncode == 0:
            break
        time.sleep(1)
    dx(BOB, "sh", "-c", "pkill -INT ffmpeg; true")
    if heard_rec:
        heard_rec.send_signal(signal.SIGINT)
        heard_rec.wait(timeout=30)
    for name in ("alice.jsonl", "alice.jsonl.webrtc.jsonl", "alice_screen.mp4", "alice_record.start"):
        adb("pull", f"{FILES}/{name}", os.path.join(host_d, name), timeout=120)
    stop_server(SRV, profile, port)
    dx(TURN, "sh", "-c", f"kill -INT $(cat {d}/turn.pid); true")
    unshape()
    # Summaries, as calls.py's: each phone's log through calls_summary.py.
    phones = {}
    for who in ("alice", "bob"):
        p = os.path.join(host_d, f"{who}.jsonl")
        if os.path.exists(p):
            out = sh(["python3", "-I", SUMMARY, p]).stdout.splitlines()
            phones[who] = {k: v for k, v in json.loads(out[-1]).items() if k != "log"} if out else None
    events = {}
    for who in ("alice", "bob"):
        p = os.path.join(host_d, f"{who}.jsonl")
        events[who] = [json.loads(l) for l in open(p)] if os.path.exists(p) else []

    def first(who, event, shift=0.0):
        t = next((utc(e["t"]) for e in events[who] if e["event"] == event), None)
        return None if t is None else t - shift

    # The Pixel's times are on its clock; less the offset they are the
    # laptop's, as Bob's are.
    placed, hung = first("alice", "call-started", offset), first("alice", "call-ended", offset)
    start_file = os.path.join(host_d, "alice_record.start")
    rec_start = float(open(start_file).read()) - offset if os.path.exists(start_file) else None
    turn_log = os.path.join(host_d, "turn.log")
    log({"profile": profile, "phone": phone, "laptop": laptop, "netem_each_way": netem, "blocked": blocked, "no_clicks": no_clicks, "bob_drop_filters": block,
         "planted_changed_fingerprint": plant, "clock_offset_s": offset, "clock_offset_rtt_s": offset_rtt,
         "alice_wall_s": alice_wall, "clicks_sent": clicks if connected else 0,
         "relay_allocations": open(turn_log, errors="replace").read().count("ALLOCATE processed, success")
         if os.path.exists(turn_log) else None,
         "alice": phones.get("alice"), "bob": phones.get("bob"),
         "voice_bob_to_pixel": voice_result(host_d) if voice else None,
         "pixel_call_volume": None if call_volume_set is None else int(call_volume_set), "pixel_call_volume_in_call": in_call_volume,
         # Only the picture's band: the status bar's clock and icons move
         # (px1: Bob's 16:9 picture fills y 888-1504 of the 1080x2400
         # portrait screen; this crop lies inside it).
         "frozen_alice_view_placed_to_hangup": frozen(mp4, rec_start, placed, hung, crop=ALICE_CROP),
         "frozen_bob_view_placed_to_hangup": frozen(
             os.path.join(host_d, "bob_screen.mp4"),
             utc(open(os.path.join(host_d, "bob_record.start")).read()) if os.path.exists(
                 os.path.join(host_d, "bob_record.start")) else None, placed, hung)})


try:
    main()
finally:
    try:
        unshape()
    except Exception as e:  # leave nothing shaped; say so if it failed
        print(json.dumps({"unshape_failed": str(e)}), flush=True)
