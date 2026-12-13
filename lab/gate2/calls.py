#!/usr/bin/env python3
"""Gate 2 calls: one fhirant, one relay (coturn) and two phones running the
app's Linux build in the Docker lab. Alice calls Bob with her screen as the
picture (a test pattern plays full screen on it) and her virtual microphone as
the sound, into which a click track plays once the call connects; Bob's
screen and speaker are recorded.

    python3 lab/gate2/calls.py --label calls1 [--profiles none] [--call-s 30]
                               [--skip-build] [--no-video]
                               [--opus-max-bitrate N] [--opus-ptime MS] [--opus-dtx]
                               [--audio-drop abs-send-time,transport-cc]
                               [--speech] [--relay-link field|decent]
                               [--improve-to P2 --improve-after S]
                               [--browser alice|bob]
                               [--plant-changed-fingerprint alice|bob]
                               [--wrong-relay-password] [--relay-capture]
                               [--shape-only alice|bob]
                               [--split-screen] [--bob-video]
                               [--clicks-from alice|bob] [--alice-speech]
                               [--bob-audio-off echoCancellation,...] [--click-lead S]
                               [--webrtc-log info|verbose|warning|error]
                               [--media livekit [--no-e2ee] [--eavesdrop key|nokey]
                                [--lk-cc KEY=VALUE ...] [--lk-subscribe-quality low|medium|high]
                                [--lk-log-level debug|info]]
    python3 lab/gate2/calls.py --label calls8 --reanalyse   (files on disk only)

Profiles: `none` (no shaping), P1-P5 and P0 from labkit.PROFILES, and
`plus500`, the instrument check: 500 ms one way on every container and
nothing else, so the voice delay must read about 500 ms more than `none` on
a direct call. `cut20`, `cut60` and `cut120`: no shaping, and 30 s after
Alice's call connects both phones lose their link (100% loss on their own
interfaces; the server and relay keep theirs) for 20, 60 or 120 s, so the
call must reconnect, or with 120 s outlast its 90 s grace and end as lost
on both phones (E8 in docs/GATE2-CALLS-PLAN.md). `offercut60` and
`answercut60`: no shaping, and both phones lose their link for 60 s during
call setup, the moment Alice places the call (her offer must go out in the
outage) or the moment Bob receives her offer (his answer must), so the
setup must be retried and the call connect after the link returns, within
the 90 s setup deadline (calls11 P4: never connected).
`--improve-to P --improve-after S`: S seconds after Alice's call connects,
every shaped container's link changes to profile P's (rate, delay, loss)
for the rest of the call; the direct-route block stays, so a `-blocked`
call stays relayed. Each container writes when it switched
(`<container>_improve.at`). `--browser alice|bob`: that phone is the
app's web build in Chrome (Dockerfile.browser, browser/calls_browser.sh)
instead of the Linux app, so Chrome's own WebRTC makes its side of the call
(E1). Any profile with `-blocked` appended (`P2-blocked`) also
blocks the two phones' direct route to each other, so the call must go
through the relay. P5 runs on a second network created with `--internal`
(no route out), as run.py does.

Per profile: a fresh server store and a packet capture on the server; a
fresh relay; Bob waits; Alice calls; both screens and both sound cards are
recorded for the call; then the server's dump. The relay stands for the
deployment's server host, so it is shaped like the server. Both phones are
always given the relay; the route the call took is read from its own stats
and from the relay's log. The DTLS certificate fingerprints both phones used
are then hunted in the server's dump, store and capture
(lab/adversary/canary_scan.py): the call setup that carries them must reach
the server only encrypted.

Raw files land in results/<label>/<profile>/, one summary line per profile
in results/<label>.jsonl, flushed. Recordings (*.mp4, *.mkv, *.wav) stay on
disk only (.gitignore). The networks are created once per run and removed at
the end (labkit's rule: no network churn).

Gate 1's arrangement, matched (lab/e5/REVIEW-2026-11-25.md section 5):
`--clicks-from bob` plays the click track into Bob's microphone and times it
at Alice's speaker, consultant to field phone, as Gate 1's clap test did
(the default, `alice`, times field phone to consultant). `--alice-speech`:
ITU-T P.501 speech into Alice's microphone throughout the call, as Gate 1's
operator talked into the field phone (needs `--clicks-from bob`, so speech
and clicks are on different phones). `--split-screen`: each phone's screen
is 2560x720, the app's window on the left half (where the screen recording
is taken, so the recording is only the picture that arrived) and the test
pattern on the right half, sent as that one window (`--video-window`), not
as the whole screen; Bob's pattern is hue-turned 180 degrees, so a still
tells whose picture it is. `--bob-video`: Bob sends his pattern too (needs
`--split-screen`), as Gate 1 had both cameras on. With `--split-screen` the
frozen-video window is Alice placing the call to Alice's hang-up, the window
WhatsApp's numbers were recomputed over; the connected window is reported
beside it.

`--media livekit` (docs/LIVEKIT-PLAN.md): the same call through a LiveKit
server instead of our app's own calls. Both phones run the LiveKit lab app
(lab/livekit/app, livekit_client 2.15.0) with the same flags, inputs and log
events; the relay's container runs the pinned livekit-server (1.13.11, the
release tarball's sha256 checked) where coturn would run, shaped the same.
Encryption is LiveKit's end-to-end frame encryption with a random shared key
per call, unless `--no-e2ee`. `--eavesdrop key|nokey`: a third member joins
from the server's own container, publishing nothing, with the call's key or
without it, and its speaker is recorded (eve_heard.mkv); the clicks it hears
are counted against what Bob sent (the encryption check: with no key it must
hear none; with the key, or with `--no-e2ee`, it must hear them).
`--lk-cc KEY=VALUE` (repeatable): one setting under the server's
rtc.congestion_control (livekit-server parses its config strictly, so an
unknown key stops it). `--lk-subscribe-quality`: Alice's app caps the layer
it asks of Bob's video. Both are tuning arms, recorded with each call.
`--lk-log-level debug|info`: the server's log level (default info; debug
shows its settings handling, e.g. "enabling subscriber track settings on
bind"), recorded with each call. Our app's
call options (opus, field trials, video guard) do not apply and are refused.

Do not start a run without Grey's go (docs/GATE1.md).
"""
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time

from labkit import (ASYM_LINKS, FIELD_LINKS, PORTS, PROFILES, REPO, build_server, clear_shaping, dx,
                    freeze_spans, ip_of,
                    netem, netem_in, pin_neighbours, sh, start_duty_loop, start_loop, start_server, stop_server, utc)
from lip_drift import grab_cmd, picture_filter
from voice_delay import call_track, measure as voice_delay, record_cmd, speech_track

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(REPO, "app")
BUNDLE = os.path.join(APP, "build", "linux", "x64", "release", "bundle")
CONTEXT = os.path.join(HERE, "build", "calls-context")
SCANNER = os.path.join(REPO, "lab", "adversary", "canary_scan.py")
SUMMARY = os.path.join(HERE, "calls_summary.py")
SRV_IMG = "tremulator-g2-server:latest"
PHONE_IMG = "tremulator-g2-calls:latest"
BROWSER_IMG = "tremulator-g2-browser:latest"
BROWSER_CONTEXT = os.path.join(HERE, "build", "browser-context")
WEB = os.path.join(APP, "build", "web")
# Chrome for Testing, Stable channel on 2026-11-19 (googlechromelabs
# last-known-good-versions.json); the zip's sha256 as downloaded that day.
CHROME_VERSION = "158.0.8127.36"
CHROME_URL = ("https://storage.googleapis.com/chrome-for-testing-public/"
              f"{CHROME_VERSION}/linux64/chrome-linux64.zip")
CHROME_SHA256 = "dba9cc838e1ce269c33ea68170881127bd15d078fc3ca5891c90802819a4d7c7"
CHROME_ZIP = os.path.join(HERE, "build", f"chrome-{CHROME_VERSION}-linux64.zip")
NETS = {False: "tremulator-g2c-ext", True: "tremulator-g2c-int"}
NODES = {  # internal network?: (server, relay, alice, bob)
    False: ("g2c-srv", "g2c-turn", "g2c-alice", "g2c-bob"),
    True: ("g2c-srv5", "g2c-turn5", "g2c-alice5", "g2c-bob5"),
}
CHECKS = {"plus500": (0, 1000, 0, False)}  # name: as PROFILES
CUTS = {"cut20": 20, "cut60": 60, "cut120": 120}  # name: seconds of no link
CUT_AT_S = 30  # after Alice's call connects
# name: (seconds of no link, log whose line starts the cut, that line)
SETUP_CUTS = {"offercut60": (60, "alice", "call-started"),
              "answercut60": (60, "bob", "signal-received")}
TURN_PORT = 3478


def argval(flag, default):
    return sys.argv[sys.argv.index(flag) + 1] if flag in sys.argv else default


# `--media livekit`: LiveKit in place of our app's calls (docs/LIVEKIT-PLAN.md).
media_kind = argval("--media", "ours")
if media_kind not in ("ours", "livekit"):
    raise SystemExit(f"--media {media_kind}: ours or livekit")
livekit = media_kind == "livekit"
LK_APP = os.path.join(REPO, "lab", "livekit", "app")
# Built on Ubuntu 24.04, the phones' release (lab/livekit/build_app.sh).
LK_BUNDLE = os.path.join(LK_APP, "build-u2404", "bundle")
LK_CONTEXT = os.path.join(HERE, "build", "livekit-context")
LK_IMG = "tremulator-g2-livekit:latest"
# livekit/livekit release v1.13.11 (latest on 2026-12-08); the tarball's
# sha256 as GitHub lists it for the asset and as downloaded that day.
LK_VERSION = "1.13.11"
LK_URL = (f"https://github.com/livekit/livekit/releases/download/v{LK_VERSION}/"
          f"livekit_{LK_VERSION}_linux_amd64.tar.gz")
LK_SHA256 = "1e9ee90ca301e1842b2887fc77cb122759756a9c8aeb4334ee91de3325ec43fb"
LK_TARBALL = os.path.join(HERE, "build", f"livekit_{LK_VERSION}_linux_amd64.tar.gz")
LK_PORT = 7880
LK_API_KEY = "lab"
LK_API_SECRET = "lab-secret-not-for-use-outside-the-lab-0001"  # >= 32 characters
lk_e2ee = "--no-e2ee" not in sys.argv
eavesdrop = argval("--eavesdrop", None)
if eavesdrop not in (None, "key", "nokey"):
    raise SystemExit(f"--eavesdrop {eavesdrop}: key or nokey")
if (eavesdrop or "--no-e2ee" in sys.argv) and not livekit:
    raise SystemExit("--eavesdrop and --no-e2ee need --media livekit")
# Tuning arms (lab/livekit/RESULTS-fair.md, "Tuning"): server settings under
# rtc.congestion_control, and the layer Alice's app asks of Bob's video.
lk_cc = {}
for i, a in enumerate(sys.argv[:-1]):
    if a == "--lk-cc":
        k, sep, v = sys.argv[i + 1].partition("=")
        if not sep or not k or not v:
            raise SystemExit(f"--lk-cc {sys.argv[i + 1]}: KEY=VALUE")
        lk_cc[k] = v
lk_subscribe_quality = argval("--lk-subscribe-quality", None)
if lk_subscribe_quality not in (None, "low", "medium", "high"):
    raise SystemExit(f"--lk-subscribe-quality {lk_subscribe_quality}: low, medium or high")
lk_log_level = argval("--lk-log-level", "info")
if lk_log_level not in ("debug", "info"):
    raise SystemExit(f"--lk-log-level {lk_log_level}: debug or info")
if (lk_cc or lk_subscribe_quality or lk_log_level != "info") and not livekit:
    raise SystemExit("--lk-cc, --lk-subscribe-quality and --lk-log-level need --media livekit")


label = argval("--label", time.strftime("calls-%Y%m%d-%H%M"))
profiles = argval("--profiles", "none").split(",")
call_s = int(argval("--call-s", "30"))
# `--no-video`: Alice sends sound only (E7 baseline: does sound alone fit?).
alice_video = "--no-video" not in sys.argv
# What each phone asks the other to send its sound with (RFC 7587 Opus
# receive parameters, E7); both phones ask the same. Unset: the app default.
opus = {k: argval(f"--{k}", None) for k in ("opus-max-bitrate", "opus-ptime")}
opus_args = "".join(f"--{k} {v} " for k, v in opus.items() if v is not None)
opus["opus-dtx"] = "--opus-dtx" in sys.argv
if opus["opus-dtx"]:
    opus_args += "--opus-dtx "
# `--audio-drop`: header extensions both phones leave out of the audio
# section of what they send (RFC 8285; AudioExtensions in the app).
opus["audio-drop"] = [x for x in argval("--audio-drop", "").split(",") if x]
opus_args += "".join(f"--audio-drop {x} " for x in opus["audio-drop"])
# Alice's video goes in a stream of its own by default, so Bob's phone does
# not hold her sound back to match the picture (Calls.separateStreams, D17).
# `--one-stream` puts it in the sound's stream, for comparison. Both phones
# pass it; only the sender's matters.
opus["separate-streams"] = "--one-stream" not in sys.argv
if not opus["separate-streams"]:
    opus_args += "--no-separate-streams "
# `--tap-video-after S`: S seconds after a phone's own video stops, the lab
# presses its "try video again", as a person would (Grey 2026-10-18: video
# comes back only on a tap). Recorded with the run's settings.
opus["tap-video-after"] = argval("--tap-video-after", None)
# The video engine stops sending video while the link allows less than
# video's lowest rate (Calls.suspendVideoBelowMinimum, on by default since
# 2026-11-09). `--no-suspend-video` sends it at its lowest rate whatever the
# link, for comparison; `--suspend-video` is the default, kept for calls34/35.
# Both phones pass it; only the sender's matters.
opus["suspend-video"] = "--no-suspend-video" not in sys.argv
if not opus["suspend-video"]:
    opus_args += "--no-suspend-video "
# `--video-min-kbps K`: the video's lowest rate, K kbit/s
# (Calls.videoMinBitrate; E5f). Unset keeps libwebrtc's own (an encoder
# target of 30,000 bit/s in E5e). Both phones pass it; only the sender's
# matters.
opus["video-min-kbps"] = argval("--video-min-kbps", None)
if opus["video-min-kbps"] is not None:
    opus_args += f"--video-min-kbps {opus['video-min-kbps']} "
# `--video-max-kbps K`: the video's highest rate, K kbit/s
# (Calls.videoMaxBitrate; the stuck-video test, lab/e5/RESULTS-stuck-video.md).
# Unset keeps libwebrtc's own. Both phones pass it; only the sender's matters.
opus["video-max-kbps"] = argval("--video-max-kbps", None)
if opus["video-max-kbps"] is not None:
    opus_args += f"--video-max-kbps {opus['video-max-kbps']} "
# `--hold-counts-video`: through the guard's start hold the video sends
# black frames instead of nothing, so libwebrtc counts it in the most the
# call may use (Calls.holdCountsVideo; lab/e5/RESULTS-stuck-video.md, the
# late-start test). Both phones pass it; only the sender's matters.
opus["hold-counts-video"] = "--hold-counts-video" in sys.argv
if opus["hold-counts-video"]:
    opus_args += "--hold-counts-video "
# `--webrtc-field-trial T` (repeatable): a whole libwebrtc field trial,
# "Key/Value/", given to WebRTC.initialize on both phones (E5g:
# WebRTC-Bwe-LossBasedBweV2/PaddingDuration:0ms/, lab/e5/PADDING.md).
opus["webrtc-field-trials"] = [sys.argv[i + 1] for i, a in enumerate(sys.argv[:-1])
                                if a == "--webrtc-field-trial"]
opus_args += "".join(f"--webrtc-field-trial '{t}' " for t in opus["webrtc-field-trials"])
# The field trials calls ship with (tremulator_calls defaultFieldTrials,
# since 2026-12-03: no bandwidth probe at video start) go to both phones
# unless `--no-default-field-trials`, for comparison with runs before then.
# The phones log the whole list they applied (opus-asked
# webrtc-field-trials). A browser phone uses Chrome's own libwebrtc: no
# field trials reach it.
opus["default-field-trials"] = "--no-default-field-trials" not in sys.argv
if not opus["default-field-trials"]:
    opus_args += "--no-default-field-trials "
# `--webrtc-log info|verbose|...`: each phone writes libwebrtc's own log
# to <phone>.jsonl.webrtc.jsonl (lab_call.dart --webrtc-log). Not in `opus`:
# it changes what is logged, not the call.
webrtc_log = argval("--webrtc-log", None)
if webrtc_log is not None:
    opus_args += f"--webrtc-log {webrtc_log} "
if opus["tap-video-after"] is not None:
    opus_args += f"--tap-video-after {opus['tap-video-after']} "
# `--lip-drift`: a box in Alice's test picture flashes every 10 s and both
# phones grab it off their screens, so lip_drift.py can put the picture's
# delay beside the voice's (calls_lip_drift_check.sh proves the measure).
lip = "--lip-drift" in sys.argv
# `--speech`: real speech between the clicks (voice_delay.call_track), so
# the call carries a talker's load; the clicks still time the voice.
speech = "--speech" in sys.argv
# `--relay-link decent`: the relay is not slowed, as on a cloud server or a
# ground server with good internet. `field` (the default, and every run
# before calls17): the relay is slowed like the phones, as a ground server
# behind the field site's own weak link, carrying both directions on it.
# `--shape-only alice|bob` (E5b): only that phone's link is shaped, both
# ways (labkit.netem_in for what it receives), and nothing else: alice is a
# field phone on its own weak link calling out through a cloud server and
# relay (Gate 1's arrangement); bob is the outside phone behind a ground
# server's weak uplink, everything else on the clinic's network.
shape_only = argval("--shape-only", None)
if shape_only not in (None, "alice", "bob"):
    raise SystemExit(f"--shape-only {shape_only}: alice or bob")
relay_link = argval("--relay-link", "field")
if relay_link not in ("field", "decent"):
    raise SystemExit(f"--relay-link {relay_link}: field or decent")
# `--improve-to P --improve-after S`: the link gets better mid-call (E7:
# does video the engine held back come back by itself, and at what cost to
# the voice; TS 26.114 V19.3.0 §10.3.5).
improve_to = argval("--improve-to", None)
improve_after = int(argval("--improve-after", "0"))
if improve_to is not None and (improve_to not in PROFILES or improve_after <= 0):
    raise SystemExit(f"--improve-to {improve_to} --improve-after {improve_after}: "
                     f"a profile of {sorted(PROFILES)} and seconds > 0")
# `--browser alice|bob`: that phone runs the web build in Chrome (E1).
browser = argval("--browser", None)
if browser not in (None, "alice", "bob"):
    raise SystemExit(f"--browser {browser}: alice or bob")
# `--plant-changed-fingerprint alice|bob`: a planted defect (E1, E3a). That
# phone reads the other's session description with one hex digit of its
# certificate fingerprint changed, so its WebRTC must refuse the handshake
# and the call never connects.
planted = argval("--plant-changed-fingerprint", None)
if planted not in (None, "alice", "bob"):
    raise SystemExit(f"--plant-changed-fingerprint {planted}: alice or bob")
# `--wrong-relay-password`: E3 (d). Both phones are given the relay with a
# password it does not hold (coturn knows only lab:lab, start_relay), so it
# must refuse them an allocation (RFC 8656 section 7.3: 401) and each phone
# must report the relay unavailable; with a `-blocked` profile the call then
# has no route and must end without connecting.
wrong_relay_password = "--wrong-relay-password" in sys.argv
# `--relay-capture`: E4. The relay records every UDP packet whole
# (relay.pcap), for lab/e4/relay_scan.py; after the call, the positive
# control: Alice's container sends the click track as plain Opus RTP to the
# relay's address, recorded the same way (relay_control.pcap). The click
# track also plays into Bob's microphone, so both directions carry clicks.
relay_capture = "--relay-capture" in sys.argv
CONTROL_PORT = 40000
clicks_from = argval("--clicks-from", "alice")
if clicks_from not in ("alice", "bob"):
    raise SystemExit(f"--clicks-from {clicks_from}: alice or bob")
alice_speech = "--alice-speech" in sys.argv
if alice_speech and clicks_from != "bob":
    raise SystemExit("--alice-speech needs --clicks-from bob (speech and clicks on different phones)")
if eavesdrop and clicks_from != "bob":
    raise SystemExit("--eavesdrop needs --clicks-from bob (the eavesdropper hears Bob's clicks)")
# `--bob-audio-off echoCancellation[,noiseSuppression,autoGainControl]`:
# Bob's app turns that part of his microphone's processing off (W3C Media
# Capture names; the app's default keeps all on). Only Bob's, so with
# `--clicks-from bob` it changes the clicking phone alone.
bob_audio_off = [x for x in argval("--bob-audio-off", "").split(",") if x]
bob_audio_args = "".join(f"--audio-processing-off {x} " for x in bob_audio_off)
# `--click-lead S`: the click track starts S s after Alice's call connects
# instead of at once (Alice's speech still starts at once), so the first
# click lands S + 5 s in: how long Bob's echo canceller mutes him while
# Alice talks (lab/e5/RESULTS-first-click.md).
click_lead = int(argval("--click-lead", "0"))
split = "--split-screen" in sys.argv
bob_video = "--bob-video" in sys.argv
if bob_video and not split:
    raise SystemExit("--bob-video needs --split-screen (Bob's screen is otherwise his own picture)")
if split and (browser or lip):
    raise SystemExit("--split-screen: the Linux app only, and no --lip-drift")
SPLIT_SCREEN = "2560x720"
APP_AREA = (1280, 720, 0, 0)  # w, h, x, y: the app's window, recorded
PATTERN_X = 1280  # the pattern's window, sent
PATTERN = {"alice": "testsrc2=size=1280x720:rate=30",
           "bob": "testsrc2=size=1280x720:rate=30,hue=h=180"}
VOICE = {"alice": ("alice_sent", "bob_heard"), "bob": ("bob_sent", "alice_heard")}
turn_pass = " --turn-pass not-the-password" if wrong_relay_password else ""
if livekit:
    ours_only = [f for f in ("--browser", "--plant-changed-fingerprint", "--wrong-relay-password",
                             "--relay-capture", "--lip-drift", "--improve-to", "--tap-video-after")
                 if f in sys.argv]
    # Field trials go to the LiveKit app too: it runs on our patched
    # flutter_webrtc and takes our defaults (lab/livekit/PARITY.md).
    lk_trial_args = "".join(f"--webrtc-field-trial '{t}' " for t in opus["webrtc-field-trials"])
    if not opus["default-field-trials"]:
        lk_trial_args += "--no-default-field-trials "
    rest = opus_args.replace(lk_trial_args, "", 1).strip()
    if rest or ours_only:
        raise SystemExit(f"--media livekit: our app's call options do not apply "
                         f"({rest} {' '.join(ours_only)})")
    # `--no-lk-guard`: the LiveKit app without our video guard (lkl1-6's way).
    if "--no-lk-guard" in sys.argv:
        lk_trial_args += "--no-video-guard "
outroot = os.path.join(HERE, "results", label)
os.makedirs(outroot, exist_ok=True)
summary = open(os.path.join(HERE, "results", f"{label}.jsonl"), "a")


def log(rec):
    rec = {"run": label, "t": time.strftime("%Y-%m-%dT%H:%M:%S"), **rec}
    summary.write(json.dumps(rec) + "\n")
    summary.flush()
    print(json.dumps(rec), flush=True)


def parse(name):
    """(base profile, shaping or None, internal network?, direct route blocked?)"""
    base, _, variant = name.partition("-")
    if variant not in ("", "blocked"):
        raise ValueError(f"unknown variant in {name}")
    if base == "none":
        shape = None
    elif base == "P0":
        shape = (0, 0, 100, False)
    elif base in PROFILES:
        shape = PROFILES[base]
    elif base in FIELD_LINKS:
        if not shape_only:
            raise ValueError(f"{name}: a field link needs --shape-only (its down rate is the phone's ingress)")
        up, _down, rtt, loss, internal = FIELD_LINKS[base]
        shape = (up, rtt, loss, internal)
    elif base in ASYM_LINKS:
        if not shape_only:
            raise ValueError(f"{name}: an asymmetric link needs --shape-only (its in loss is the phone's ingress)")
        rate, rtt, loss_out, _loss_in, internal = ASYM_LINKS[base]
        shape = (rate, rtt, loss_out, internal)
    elif base in CHECKS:
        shape = CHECKS[base]
    elif base in CUTS or base in SETUP_CUTS:
        shape = None
    else:
        raise ValueError(f"unknown profile {name}")
    return base, shape, bool(shape and shape[3]), variant == "blocked"


def build():
    if livekit:
        build_livekit()
        return
    sh(["flutter", "build", "linux", "--release"], cwd=APP, check=True, timeout=1800)
    shutil.rmtree(CONTEXT, ignore_errors=True)
    os.makedirs(CONTEXT)
    shutil.copytree(BUNDLE, os.path.join(CONTEXT, "bundle"))
    shutil.copy(os.path.join(HERE, "calls_phone.sh"), CONTEXT)
    # The lab server image is always the one already built: since 683f6e44
    # (2026-12-08) build_server() only checks it exists and never rebuilds
    # fhirant's image, so `--keep-server` no longer changes anything. (Why the
    # image is kept: fhirant c68418b, #92, 2026-10-21 22:37, refuses
    # message/mls files, every call setup message; calls_test 2026-10-22:
    # 422 "declared message/mls, which this server does not store".)
    build_server()
    sh(["docker", "build", "-t", PHONE_IMG, "-f", os.path.join(HERE, "Dockerfile.calls"), CONTEXT],
       check=True, timeout=1800)
    if browser:
        build_browser()


def livekit_server_binary():
    """The pinned livekit-server, from the release tarball downloaded once
    and checked against its recorded sha256 every time it is used."""
    import hashlib
    import tarfile
    if not os.path.exists(LK_TARBALL):
        os.makedirs(os.path.dirname(LK_TARBALL), exist_ok=True)
        sh(["curl", "-fsSL", "-o", LK_TARBALL + ".part", LK_URL], check=True, timeout=1800)
        os.replace(LK_TARBALL + ".part", LK_TARBALL)
    h = hashlib.sha256(open(LK_TARBALL, "rb").read()).hexdigest()
    if h != LK_SHA256:
        raise RuntimeError(f"{LK_TARBALL}: sha256 {h}, expected {LK_SHA256}")
    out = os.path.join(LK_CONTEXT, "livekit-server")
    with tarfile.open(LK_TARBALL) as t:
        member = t.getmember("livekit-server")
        with t.extractfile(member) as src, open(out, "wb") as dst:
            shutil.copyfileobj(src, dst)
    os.chmod(out, 0o755)


def build_livekit():
    """The LiveKit lab app and its image, on top of the phone image, which
    must already be built from this tree (an arm O call builds it)."""
    if sh(["docker", "image", "inspect", PHONE_IMG]).returncode != 0:
        raise SystemExit(f"{PHONE_IMG} is missing: run one call of ours first (it builds it)")
    sh(["bash", os.path.join(REPO, "lab", "livekit", "build_app.sh")], check=True, timeout=3600)
    shutil.rmtree(LK_CONTEXT, ignore_errors=True)
    os.makedirs(LK_CONTEXT)
    shutil.copytree(LK_BUNDLE, os.path.join(LK_CONTEXT, "bundle"))
    shutil.copy(os.path.join(os.path.dirname(LK_BUNDLE), "nm_stub"), LK_CONTEXT)
    for f in ("lk_phone.sh", "lab-system-bus.conf"):
        shutil.copy(os.path.join(REPO, "lab", "livekit", f), LK_CONTEXT)
    livekit_server_binary()
    sh(["docker", "build", "-t", LK_IMG, "-f", os.path.join(REPO, "lab", "livekit", "Dockerfile.livekit"),
        LK_CONTEXT], check=True, timeout=1800)


def lk_token(identity):
    """A LiveKit join token (an HS256 JSON Web Token, RFC 7519) for room
    "lab", signed with the lab's key, valid for a day."""
    import base64
    import hashlib
    import hmac
    def b64(b):
        return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
    now = int(time.time())
    head = {"alg": "HS256", "typ": "JWT"}
    claims = {"iss": LK_API_KEY, "sub": identity, "name": identity, "nbf": now - 60,
              "exp": now + 86400,
              "video": {"room": "lab", "roomJoin": True, "canPublish": True, "canSubscribe": True}}
    signing = f"{b64(json.dumps(head).encode())}.{b64(json.dumps(claims).encode())}"
    sig = hmac.new(LK_API_SECRET.encode(), signing.encode(), hashlib.sha256).digest()
    return f"{signing}.{b64(sig)}"


def start_livekit(turn, d, host_d):
    """A fresh livekit-server for the profile in the relay's container: its
    own address as the node's, UDP media on 50000-50999, the lab's key; its
    log in the profile's directory; `--lk-cc` settings under
    rtc.congestion_control. Everything else is LiveKit's default."""
    ip = ip_of(turn)
    os.makedirs(host_d, exist_ok=True)
    with open(os.path.join(host_d, "livekit.yaml"), "w") as f:
        f.write(f"port: {LK_PORT}\n"
                f"rtc:\n  tcp_port: 7881\n  port_range_start: 50000\n  port_range_end: 50999\n"
                f"  use_external_ip: false\n  node_ip: {ip}\n"
                + ("  congestion_control:\n" + "".join(f"    {k}: {v}\n" for k, v in lk_cc.items())
                   if lk_cc else "")
                + f"keys:\n  {LK_API_KEY}: {LK_API_SECRET}\n"
                f"logging:\n  level: {lk_log_level}\n")
    sh(["docker", "exec", "-d", turn, "sh", "-c",
        f"livekit-server --config {d}/livekit.yaml > {d}/livekit.log 2>&1 & echo $! > {d}/livekit.pid"])
    for _ in range(30):
        if dx(turn, "sh", "-c", f"ss -ltn | grep -q ':{LK_PORT} '", timeout=10).returncode == 0:
            return f"ws://{ip}:{LK_PORT}"
        time.sleep(1)
    raise RuntimeError(f"livekit-server on {turn} never listened: "
                       f"{dx(turn, 'tail', '-5', f'{d}/livekit.log').stdout}")


def stop_livekit(turn, d, host_d):
    dx(turn, "sh", "-c", f"kill -INT $(cat {d}/livekit.pid); sleep 2; kill -KILL $(cat {d}/livekit.pid) 2>/dev/null; true")
    p = os.path.join(host_d, "livekit.log")
    text = open(p, errors="replace").read() if os.path.exists(p) else ""
    return {"livekit_version": LK_VERSION, "livekit_log_lines": text.count("\n")}


def chrome_zip():
    """The pinned Chrome for Testing zip, downloaded once and checked
    against its recorded sha256 every time it is used."""
    import hashlib
    if not os.path.exists(CHROME_ZIP):
        os.makedirs(os.path.dirname(CHROME_ZIP), exist_ok=True)
        sh(["curl", "-fsS", "-o", CHROME_ZIP + ".part", CHROME_URL], check=True, timeout=1800)
        os.replace(CHROME_ZIP + ".part", CHROME_ZIP)
    h = hashlib.sha256()
    with open(CHROME_ZIP, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    if h.hexdigest() != CHROME_SHA256:
        raise RuntimeError(f"{CHROME_ZIP}: sha256 {h.hexdigest()}, expected {CHROME_SHA256}")
    return CHROME_ZIP


def build_browser():
    """The web build and the browser phone image, on top of the phone
    image just built."""
    # --no-web-resources-cdn: the page loads Flutter's renderer from the
    # build, not from www.gstatic.com. With the default, every Chrome phone
    # sent 199-233 UDP 443 packets to Google per call (calls47/48 media
    # captures), over the shaped link, and in calls48ba P2 the renderer took
    # 143 s to arrive, so Alice's call connected past the click wait.
    sh(["flutter", "build", "web", "--release", "--no-web-resources-cdn"], cwd=APP,
       check=True, timeout=1800)
    if not os.path.exists(os.path.join(WEB, "pkg", "openmls_frb_bg.wasm")):
        raise RuntimeError("web build has no pkg/openmls_frb_bg.wasm (openmls build hook)")
    shutil.rmtree(BROWSER_CONTEXT, ignore_errors=True)
    os.makedirs(BROWSER_CONTEXT)
    shutil.copytree(WEB, os.path.join(BROWSER_CONTEXT, "web"))
    os.link(chrome_zip(), os.path.join(BROWSER_CONTEXT, "chrome-linux64.zip"))
    for f in ("lab_helper.py", "calls_browser.sh"):
        shutil.copy(os.path.join(HERE, "browser", f), BROWSER_CONTEXT)
    sh(["docker", "build", "-t", BROWSER_IMG, "-f", os.path.join(HERE, "Dockerfile.browser"),
        BROWSER_CONTEXT], check=True, timeout=1800)


def app_cmd(who, d):
    """How a phone starts the app: the Linux build, or the web build in
    Chrome for the `--browser` phone (same arguments, same exit code); with
    the planted defect for the `--plant-changed-fingerprint` phone."""
    plant = " --plant-changed-fingerprint" if planted == who else ""
    if browser == who:
        return f"/usr/local/bin/calls_browser.sh {who} {d}{plant}"
    return f"/app/tremulator{plant}"


def setup(internals):
    teardown()
    for internal in sorted(internals):
        net = NETS[internal]
        sh(["docker", "network", "create", *(["--internal"] if internal else []), net], check=True)
        srv, turn, alice, bob = NODES[internal]
        sh(["docker", "run", "-d", "--rm", "--name", srv, "--network", net, "--cap-add", "NET_ADMIN",
            "-v", f"{outroot}:/out", SRV_IMG], check=True)
        # The relay is the phone image (it carries coturn) with no screen.
        # With LiveKit it is the LiveKit image and runs livekit-server; with
        # an eavesdropper it also gets its screen and sound card.
        relay_img = LK_IMG if livekit else PHONE_IMG
        relay_cmd = [] if eavesdrop else ["sleep", "infinity"]
        sh(["docker", "run", "-d", "--rm", "--name", turn, "--network", net, "--cap-add", "NET_ADMIN",
            "-v", f"{outroot}:/out", relay_img, *relay_cmd], check=True)
        for c, who in ((alice, "alice"), (bob, "bob")):
            sh(["docker", "run", "-d", "--rm", "--name", c, "--network", net, "--cap-add", "NET_ADMIN",
                *(["-e", f"SCREEN={SPLIT_SCREEN}"] if split else []),
                "-v", f"{outroot}:/out",
                BROWSER_IMG if browser == who else LK_IMG if livekit else PHONE_IMG], check=True)
        for c in (alice, bob, *((turn,) if eavesdrop else ())):
            for _ in range(60):
                if dx(c, "test", "-e", "/tmp/phone-ready", timeout=10).returncode == 0:
                    break
                if dx(c, "test", "-e", "/tmp/phone-failed", timeout=10).returncode == 0:
                    raise RuntimeError(f"{c}: {dx(c, 'cat', '/tmp/phone-failed').stdout}")
                time.sleep(1)
            else:
                raise RuntimeError(f"{c}: screen and sound never ready")
        pin_neighbours(NODES[internal])


def teardown():
    for nodes in NODES.values():
        sh(["docker", "rm", "-f", *nodes])
    for net in NETS.values():
        sh(["docker", "network", "rm", net])


def wait_for(c, path, needle, seconds):
    for _ in range(seconds):
        if dx(c, "grep", "-q", needle, path, timeout=10).returncode == 0:
            return True
        time.sleep(1)
    return False


def tcp_probe(c, ip):
    """What a TCP connect from c to ip's port 1 says. Nothing listens there,
    so an open route answers 'Connection refused'; a blackholed one does not."""
    r = dx(c, "bash", "-c", f"timeout 3 bash -c 'exec 3<>/dev/tcp/{ip}/1' 2>&1; echo exit=$?", timeout=10)
    return r.stdout.strip().splitlines()[-2:] if r.stdout.strip() else [r.stderr.strip()]


def block_direct(alice, bob):
    """Each phone silently drops what arrives from the other (an ingress
    filter on its own interface), as a firewall or a NAT between them
    would; prove it with a TCP probe before and after (known positive:
    refused before; after, no answer).

    Until 2026-11-19 each phone had a blackhole route to the other, so a
    send to the other failed at once on the sender. Chrome then closed the
    UDP socket it shares with its relay connection ("Error when sending
    data in UDP socket: -4", then "Failed to send TURN message, error:
    103") and never reached the relay: calls47bb and calls47ba P2-blocked
    never connected. libwebrtc in the Linux app kept its socket."""
    a_ip, b_ip = ip_of(alice), ip_of(bob)
    before = {"alice": tcp_probe(alice, b_ip), "bob": tcp_probe(bob, a_ip)}
    for c, other in ((alice, b_ip), (bob, a_ip)):
        # The ingress qdisc may be there already (netem_in's, with its
        # redirect filter); the drop goes on it at prio 1, ahead of that.
        has = "ingress" in dx(c, "tc", "qdisc", "show", "dev", "eth0", "ingress", user="0").stdout
        cmds = [] if has else [["tc", "qdisc", "add", "dev", "eth0", "handle", "ffff:", "ingress"]]
        cmds.append(["tc", "filter", "add", "dev", "eth0", "parent", "ffff:", "protocol", "ip",
                     "prio", "1", "u32", "match", "ip", "src", f"{other}/32", "action", "drop"])
        for cmd in cmds:
            r = dx(c, *cmd, user="0")
            if r.returncode:
                raise RuntimeError(f"{' '.join(cmd)} on {c}: {r.stderr.strip()}")
    # The probes show the route closed both ways; one probe cannot tell
    # which side dropped it, so each phone's own drop filter is counted too.
    after = {"alice": tcp_probe(alice, b_ip), "bob": tcp_probe(bob, a_ip)}
    filters = {c: dx(c, "tc", "filter", "show", "dev", "eth0", "ingress", user="0").stdout.count("drop")
               for c in (alice, bob)}
    refused = lambda lines: any("refused" in l.lower() for l in lines)
    if (not all(refused(v) for v in before.values()) or any(refused(v) for v in after.values())
            or not all(filters.values())):
        raise RuntimeError(f"direct-route block not proved: before {before}, after {after}, drops {filters}")
    return {"probe_before": before, "probe_after": after, "drop_filters": filters}


def unblock_direct(alice, bob):
    """Removes the ingress filter (and any blackhole route of the old block)."""
    for c in (alice, bob):
        dx(c, "sh", "-c", "tc qdisc del dev eth0 ingress 2>/dev/null; "
                          "ip route show type blackhole | while read -r _ dst _; do "
                          "ip route del blackhole \"$dst\"; done; true", user="0")


def start_relay(turn, d, internal):
    """A fresh coturn for the profile, long-term credentials lab:lab, its
    log in the profile's directory. Docker's networks are private addresses,
    which the relay is told it may forward to."""
    ip = ip_of(turn)
    subnet = ipaddress.ip_network(
        sh(["docker", "network", "inspect", NETS[internal], "-f",
            "{{(index .IPAM.Config 0).Subnet}}"], check=True).stdout.strip())
    dx(turn, "mkdir", "-p", d)
    sh(["docker", "exec", "-d", turn, "sh", "-c",
        f"turnserver -n --listening-port {TURN_PORT} --listening-ip {ip} --relay-ip {ip} "
        f"--lt-cred-mech --user lab:lab --realm tremulator.lab --no-tls --no-dtls --no-cli "
        f"--min-port 49152 --max-port 49999 --verbose --log-file stdout --simple-log "
        f"--allowed-peer-ip {subnet[0]}-{subnet[-1]} > {d}/turn.log 2>&1 & echo $! > {d}/turn.pid"])
    for _ in range(30):
        if dx(turn, "sh", "-c", f"ss -lun | grep -q '{ip}:{TURN_PORT} '", timeout=10).returncode == 0:
            return f"turn:{ip}:{TURN_PORT}?transport=udp"
        time.sleep(1)
    raise RuntimeError(f"relay on {turn} never listened: {dx(turn, 'tail', '-5', f'{d}/turn.log').stdout}")


def stop_relay(turn, d, host_d):
    dx(turn, "sh", "-c", f"kill -INT $(cat {d}/turn.pid); sleep 1; kill -KILL $(cat {d}/turn.pid) 2>/dev/null; true")
    p = os.path.join(host_d, "turn.log")
    text = open(p, errors="replace").read() if os.path.exists(p) else ""
    return {"relay_allocations": text.count("ALLOCATE processed, success"),
            "relay_log_lines": text.count("\n")}


def run_profile(name):
    base, shape, internal, blocked = parse(name)
    if shape_only and (improve_to is not None or base in CUTS or base in SETUP_CUTS):
        raise SystemExit("--shape-only shapes one phone both ways; cuts and --improve-to do not")
    if improve_to is not None and (shape is None or base == "P4"):
        raise SystemExit(f"--improve-to needs a steady shaped profile, not {name}")
    srv, turn, alice, bob = NODES[internal]
    nodes = (srv, turn, alice, bob)
    port = PORTS[base]
    d = f"/out/{name}"
    host_d = os.path.join(outroot, name)
    clear_shaping(nodes)
    unblock_direct(alice, bob)
    shaped = nodes if relay_link == "field" else (srv, alice, bob)
    if shape_only:
        shaped = (alice if shape_only == "alice" else bob,)
    if shape is not None:
        rate, rtt, loss, _internal = shape
        # A field link's down rate differs from its up rate (FIELD_LINKS).
        down = FIELD_LINKS[base][1] if base in FIELD_LINKS else rate
        # An asymmetric link's in loss differs from its out loss (ASYM_LINKS).
        loss_in = ASYM_LINKS[base][3] if base in ASYM_LINKS else loss
        for c in shaped:
            netem(c, rate, rtt / 2, loss)
            if shape_only:
                netem_in(c, down, rtt / 2, loss_in)
        if base == "P4":
            start_duty_loop(shaped, rate, rtt, loss, both_ways=bool(shape_only))
    # After the shaping: netem_in replaces the phone's ingress qdisc, and
    # with it any filter on it. Until 2026-11-28 the block came first, so on
    # every --shape-only alice -blocked call (E5b-E5g) Alice's half of it was
    # gone and only Bob's dropped the direct route.
    block = block_direct(alice, bob) if blocked else None
    qdisc_watch(nodes, d)
    media_capture((alice, bob), d)
    srv_port = start_server(srv, name, port)
    url = f"http://{ip_of(srv)}:{srv_port}"
    if livekit:
        relay = start_livekit(turn, d, host_d)
        lk_key = __import__("secrets").token_urlsafe(32) if lk_e2ee else None
    else:
        relay = start_relay(turn, d, internal)
    if relay_capture:
        capture_start(turn, d, "relay", "udp")
    stop = f"{d}/alice.done"
    for c in (alice, bob):
        dx(c, "sh", "-c", f"rm -rf /tmp/state; mkdir -p /tmp/state {d}")
    dx(bob, "rm", "-f", f"{d}/bob.exit", stop)
    if split:
        # Bob's app lists the windows when it starts, so his pattern is up
        # first; Alice's goes up as before, ahead of her app.
        start_pattern(bob, "bob")
    bob_video_args = "--video --video-window pattern-bob " if bob_video else ""

    bob_cmd = (f"{lk_cmd('bob', d, relay, lk_key)} {bob_video_args}--audio {bob_audio_args}"
               f"--until-file {stop}" if livekit else
               f"{app_cmd('bob', d)} --lab --server {url} --name bob --state /tmp/state --out {d}/bob.jsonl "
               f"{bob_video_args}--audio {bob_audio_args}{opus_args}--turn '{relay}'{turn_pass} --until-file {stop}")
    sh(["docker", "exec", "-d", bob, "sh", "-c",
        f"{bob_cmd} > {d}/bob.stdout 2>&1; echo $? > {d}/bob.exit"])
    if not wait_for(bob, f"{d}/bob.jsonl", "waiting-for-call", 90):
        # P0 is the known negative: Bob cannot reach the server, so no call
        # can be placed. That is a result, logged; calls8 raised here and
        # left P0 without a summary line. Alice still places the call, as
        # Gate 1's caller did into a dead link (WhatsApp: "Calling" until
        # ended by hand at 57 s), so what her app does with it is measured:
        # how long until it gives up, how it ends, and that it exits (E5).
        t0 = time.time()
        alice_cmd = (f"{lk_cmd('alice', d, relay, lk_key)} --peer bob --audio --call-s {call_s}"
                     if livekit else
                     f"{app_cmd('alice', d)} --lab --server {url} --name alice --state /tmp/state --out {d}/alice.jsonl "
                     f"--peer bob --audio {opus_args}--turn '{relay}'{turn_pass} --call-s {call_s}")
        sh(["docker", "exec", "-d", alice, "sh", "-c",
            f"{alice_cmd} > {d}/alice.stdout 2>&1; echo $? > {d}/alice.exit"])
        for _ in range(call_s + 240):
            if dx(alice, "test", "-e", f"{d}/alice.exit", timeout=10).returncode == 0:
                break
            time.sleep(1)
        alice_s = round(time.time() - t0, 1)
        dx(bob, "touch", stop)
        alice_summary = None
        alice_log = os.path.join(host_d, "alice.jsonl")
        if os.path.exists(alice_log):
            for line in sh(["python3", "-I", SUMMARY, alice_log]).stdout.splitlines():
                alice_summary = {k: v for k, v in json.loads(line).items() if k != "log"}
        stop_server(srv, name, port)
        relay_facts = stop_livekit(turn, d, host_d) if livekit else stop_relay(turn, d, host_d)
        media_stop((alice, bob), d)
        clear_shaping(nodes)
        unblock_direct(alice, bob)
        bob_log = os.path.join(host_d, "bob.jsonl")
        first = open(bob_log).readline().strip() if os.path.exists(bob_log) else None
        log({"profile": name, "placed": False, "bob_exit": read(bob, f"{d}/bob.exit"),
             "bob_first_line": first and json.loads(first), "alice_wall_s": alice_s,
             "alice_exit": read(alice, f"{d}/alice.exit"), "alice": alice_summary,
             "alice_last_lines": last_lines(alice_log, 5), **relay_facts})
        return

    # Both screens are recorded from before the call to after it: Bob's is
    # what arrived, Alice's what was sent, so a freeze on Bob's alone is the
    # link's. The start time is written in the container just before ffmpeg
    # starts, so freezes can be placed against each phone's own connected
    # and ended times (same clock: the containers share the host's). The
    # sound is recorded the same way: Alice's microphone (what went in) and
    # Bob's speaker (what came out), each stamped by ffmpeg with the wall
    # clock: every packet's arrival is logged and the start is derived from
    # them (voice_delay.record_cmd). calls1-calls9-before used the start
    # ffmpeg prints, which was off by up to 722 ms (pulse_stamp_check.py).
    rec_s = call_s + 900
    for c, who in ((bob, "bob"), (alice, "alice")):
        sh(["docker", "exec", "-d", c, "sh", "-c",
            f"date -u +%Y-%m-%dT%H:%M:%S.%NZ > {d}/{who}_record.start; exec ffmpeg -y -loglevel error "
            f"-f x11grab -framerate 30 -video_size 1280x720 -i :0 -t {rec_s} -c:v libx264 "
            f"-preset ultrafast -crf 30 -pix_fmt yuv420p {d}/{who}_screen.mp4 > {d}/{who}_record.log 2>&1"])
    if split:
        # The control: each phone's own pattern, as its screen showed it
        # while its app captured it, at 10 frames a second (enough for
        # freezedetect's 0.5 s) to keep the load down. A freeze here is the
        # sending phone's, not the link's (e5m-check-video: Bob's picture
        # froze on Alice's screen 34.8-43.6 s on an unshaped link while
        # every frame was decoded).
        for c, who in ((bob, "bob"), (alice, "alice")):
            sh(["docker", "exec", "-d", c, "sh", "-c",
                f"date -u +%Y-%m-%dT%H:%M:%S.%NZ > {d}/{who}_pattern_record.start; exec ffmpeg -y -loglevel error "
                f"-f x11grab -framerate 10 -video_size 1280x720 -i :0+{PATTERN_X},0 -t {rec_s} -c:v libx264 "
                f"-preset ultrafast -crf 30 -pix_fmt yuv420p {d}/{who}_pattern.mp4 > {d}/{who}_pattern_record.log 2>&1"])
    # Every microphone and speaker, so either direction can be timed and
    # what went into each phone can be checked (Alice's speech, say).
    for c, who in ((alice, "alice"), (bob, "bob")):
        for kind, source in (("sent", "mic.monitor"), ("heard", "speaker.monitor")):
            sh(["docker", "exec", "-d", c, "sh", "-c", record_cmd(source, f"{d}/{who}_{kind}", rec_s)])
    if eavesdrop:
        sh(["docker", "exec", "-d", turn, "sh", "-c", record_cmd("speaker.monitor", f"{d}/eve_heard", rec_s)])
    if lip:
        for c, who in ((bob, "bob"), (alice, "alice")):
            sh(["docker", "exec", "-d", c, "sh", "-c", grab_cmd(f"{d}/{who}", rec_s)])
    # The test pattern is up and moving before Alice's app starts; once her
    # app's window exists the pattern is raised above it (no window manager:
    # a new window maps on top). calls2 started the pattern 3 s after the
    # app, and Bob received 2.15 s of her still app window as a "freeze".
    # Ubuntu 24.04's xdotool has windowraise but not windowlower (calls3).
    if split:
        start_pattern(alice, "alice")
    else:
        sh(["docker", "exec", "-d", alice, "sh", "-c",
            "ffplay -loglevel error -noborder -left 0 -top 0 -x 1280 -y 720 -an "
            f"-f lavfi \"{picture_filter() if lip else 'testsrc2=size=1280x720:rate=30'}\" > /tmp/ffplay.log 2>&1"])
    time.sleep(2)
    if base in SETUP_CUTS:
        seconds, who, event = SETUP_CUTS[base]
        cut_links_on((alice, bob), d, seconds, f"{d}/{who}.jsonl", event)
    alice_video_args = ("--video --video-window pattern-alice " if split else "--video ") if alice_video else ""
    t0 = time.time()
    alice_lk_args = f"--subscribe-quality {lk_subscribe_quality} " if lk_subscribe_quality else ""
    alice_cmd = (f"{lk_cmd('alice', d, relay, lk_key)} --peer bob {alice_video_args}{alice_lk_args}--audio --call-s {call_s}"
                 if livekit else
                 f"{app_cmd('alice', d)} --lab --server {url} --name alice --state /tmp/state --out {d}/alice.jsonl "
                 f"--peer bob {alice_video_args}--audio {opus_args}--turn '{relay}'{turn_pass} --call-s {call_s}")
    sh(["docker", "exec", "-d", alice, "sh", "-c",
        f"{alice_cmd} > {d}/alice.stdout 2>&1; echo $? > {d}/alice.exit"])
    # calls6 `none`: the raise ran, yet her app window ended on top and both
    # screens were grey all call. The raise is now repeated until the stack
    # itself shows the pattern above her window, and the stack is read again
    # when the call connects.
    # Split screen: the windows sit side by side and the pattern is sent as
    # its own window, so nothing is raised; where each window landed is
    # read instead, once the app's is up.
    raised = None if split else raise_pattern(alice, 40)
    # The click track starts when Alice's call connects: a 30 ms tone 5 s
    # into every 10 s, ending before her call does.
    clicks = max(1, (call_s - click_lead) // 10 - 1)
    # 150 s: setup may now take up to its 90 s deadline after a 60 s outage.
    clicked = wait_for(alice, f"{d}/alice.jsonl", '"event": *"connected"', 150)
    if split:
        on_top_at_connect = None
        layout = {c: window_layout(c) for c in (alice, bob)}
    else:
        on_top_at_connect = pattern_on_top(alice)
        layout = None
        if not on_top_at_connect:
            raise_pattern(alice, 8)
    if clicked and eavesdrop:
        # The eavesdropper joins once the call is up: the server's own
        # container, publishing nothing, with the call's key or without.
        eve_key = lk_key if eavesdrop == "key" else None
        sh(["docker", "exec", "-d", turn, "sh", "-c",
            f"{lk_cmd('eve', d, relay, eve_key)} --listen-only --until-file {stop} "
            f"> {d}/eve.stdout 2>&1; echo $? > {d}/eve.exit"])
    if clicked and base in CUTS:
        cut_links((alice, bob), d, CUTS[base])
    if clicked and improve_to is not None:
        improve_links(shaped, d, improve_to, improve_after)
    if clicked:
        track = "speech_track.wav" if speech else "click_track.wav"
        call_track(os.path.join(host_d, track), clicks, speech)
        sh(["docker", "exec", "-d", alice if clicks_from == "alice" else bob, "sh", "-c",
            f"sleep {click_lead}; paplay --device=mic {d}/{track} > {d}/click.log 2>&1"])
        if alice_speech:
            speech_track(os.path.join(host_d, "alice_speech_track.wav"), call_s)
            sh(["docker", "exec", "-d", alice, "sh", "-c",
                f"paplay --device=mic {d}/alice_speech_track.wav > {d}/alice_speech.log 2>&1"])
        if split:
            # A still of each whole screen 20 s into the call: app on the
            # left, the phone's own pattern on the right.
            for c, who in ((alice, "alice"), (bob, "bob")):
                sh(["docker", "exec", "-d", c, "sh", "-c",
                    f"sleep 20; ffmpeg -y -loglevel error -f x11grab -video_size {SPLIT_SCREEN} -i :0 "
                    f"-frames:v 1 {d}/{who}_whole_screen.png"])
        if relay_capture:
            sh(["docker", "exec", "-d", bob, "sh", "-c",
                f"paplay --device=mic {d}/{track} > {d}/bob_click.log 2>&1"])
    for _ in range(call_s + 240):
        if dx(alice, "test", "-e", f"{d}/alice.exit", timeout=10).returncode == 0:
            break
        time.sleep(1)
    alice_s = round(time.time() - t0, 1)
    # The recordings run until Bob's call has ended too, then 5 s more, and
    # are stopped with SIGINT so ffmpeg closes the files. calls8 P1: Bob
    # heard the hang-up 61 s after Alice sent it, past a fixed-length
    # recording's end. rec_s is only a cap.
    bob_ended = wait_for(bob, f"{d}/bob.jsonl", '"event": *"call-ended"', 300)
    time.sleep(5)
    for c in (alice, bob, *((turn,) if eavesdrop else ())):
        dx(c, "sh", "-c", "pkill -INT -x ffmpeg; true")
    # Both phones' patterns: e5mp1 left Bob's running into the next
    # profile, his app found two windows titled pattern-bob and refused to
    # call (4 of 6 video profiles lost).
    for c in (alice, bob):
        dx(c, "sh", "-c", "pkill -x ffplay; true")
    # And the click and speech players: lkl1 P2-blocked ended 40 s into a
    # 180 s call, its click track played on into P3-blocked's microphone,
    # and P3's sent recording read as two interleaved click tracks.
    for c in (alice, bob):
        dx(c, "sh", "-c", "pkill -x paplay; true")
    for c in (alice, bob):
        for _ in range(60):
            if dx(c, "pgrep", "-x", "ffmpeg", timeout=10).returncode != 0:
                break
            time.sleep(1)
    dx(bob, "touch", stop)
    for _ in range(120):
        if dx(bob, "test", "-e", f"{d}/bob.exit", timeout=10).returncode == 0:
            break
        time.sleep(1)
    if eavesdrop:
        for _ in range(60):
            if dx(turn, "test", "-e", f"{d}/eve.exit", timeout=10).returncode == 0:
                break
            time.sleep(1)
    # An app still running now is stopped, and named in the result: lkl3
    # P1-blocked's Bob (LiveKit) was still reconnecting 13 min later, joined
    # P2-blocked's server as "bob" and the server closed the new Bob as a
    # duplicate identity, so that call never connected.
    apps_left = []
    for c, who in ((alice, "alice"), (bob, "bob"), *(((turn, "eve"),) if eavesdrop else ())):
        if dx(c, "pgrep", "-x", "tremulator", timeout=10).returncode == 0:
            apps_left.append(who)
            dx(c, "sh", "-c", "pkill -KILL -x tremulator; true")
    stop_server(srv, name, port)
    relay_facts = stop_livekit(turn, d, host_d) if livekit else stop_relay(turn, d, host_d)
    if relay_capture:
        capture_stop(turn, d, "relay")
        relay_facts.update(relay_control(turn, alice, d, host_d))
    qdisc_stop(nodes, d)
    media_stop((alice, bob), d)
    clear_shaping(nodes)
    unblock_direct(alice, bob)
    dx(srv, "chown", "-R", f"{os.getuid()}:{os.getgid()}", "/out", user="0")
    # The track Alice's microphone played is made afresh each call by
    # call_track and read by nothing after it: kept, it was 138 copies of
    # 4 files, 3.8 GB, by calls31.
    for track in ("speech_track.wav", "click_track.wav", "alice_speech_track.wav"):
        if os.path.exists(os.path.join(host_d, track)):
            os.remove(os.path.join(host_d, track))

    rec = {"profile": name, "media": media_kind, "livekit_e2ee": lk_e2ee if livekit else None,
           "field_link": FIELD_LINKS.get(name.partition("-")[0]),
           "asym_link": ASYM_LINKS.get(name.partition("-")[0]),
           "livekit_congestion_control": lk_cc if livekit else None,
           "livekit_subscribe_quality": lk_subscribe_quality if livekit else None,
           "livekit_log_level": lk_log_level if livekit else None,
           "eavesdrop": eavesdrop, "browser": browser, "planted_changed_fingerprint": planted,
           "wrong_relay_password": wrong_relay_password, "relay_capture": relay_capture,
           "chrome": CHROME_VERSION if browser else None, "alice_video": alice_video, "opus": opus, "speech": speech, "lip_drift": lip, "server_kept": True, "relay_link": relay_link, "shape_only": shape_only, "shaped": list(shaped) if shape else [], "alice_wall_s": alice_s, "pattern_raised": raised,
           "pattern_on_top_at_connect": on_top_at_connect,
           "split_screen": split, "window_layout": layout,
           "app_on_recorded_area": ({c: (v or {}).get("tremulator") == list(APP_AREA) for c, v in layout.items()}
                                    if layout else None),
           "bob_video": bob_video,
           "clicks_from": clicks_from, "alice_speech": alice_speech, "bob_audio_off": bob_audio_off, "click_lead_s": click_lead, "webrtc_log": webrtc_log,
           "voice_direction": "alice-to-bob" if clicks_from == "alice" else "bob-to-alice",
           "direct_blocked": block, "apps_left_running": apps_left, "clicks_started": clicked, "bob_call_ended_seen": bob_ended,
           "alice_exit": read(alice, f"{d}/alice.exit"), "bob_exit": read(bob, f"{d}/bob.exit"),
           **relay_facts}
    for line in sh(["python3", "-I", SUMMARY, os.path.join(host_d, "alice.jsonl"),
                    os.path.join(host_d, "bob.jsonl")]).stdout.splitlines():
        s = json.loads(line)
        who = "alice" if s["log"].endswith("alice.jsonl") else "bob"
        rec[who] = {k: v for k, v in s.items() if k != "log"}
    rec["recording_bob"] = recording_facts(host_d, "bob", split)
    rec["recording_alice"] = recording_facts(host_d, "alice", split)
    if split:
        rec["pattern_bob"] = recording_facts(host_d, "bob", split, "pattern")
        rec["pattern_alice"] = recording_facts(host_d, "alice", split, "pattern")
    rec["voice"] = voice_facts(host_d, speech, clicks_from)
    if eavesdrop:
        rec["eve_exit"] = read(turn, f"{d}/eve.exit")
        rec["eve_voice"] = eve_voice_facts(host_d)
    if base in CUTS:
        rec["cut"] = cut_facts(host_d, CUTS[base])
    if improve_to is not None:
        rec["improve"] = {"to": improve_to, "after_s": improve_after,
                          "at": improve_facts(host_d, shaped if shape else ())}
    if base in SETUP_CUTS:
        rec["cut"] = cut_facts(host_d, SETUP_CUTS[base][0])
    rec["qdisc"] = qdisc_facts(nodes, host_d)
    if shape_only:
        rec["qdisc_in"] = qdisc_facts(nodes, host_d, "_qdisc_in")
    rec.update(fingerprint_hunt(host_d))
    rec["outside_pkts"] = outside_packets(host_d, (alice, bob))
    log(rec)


def lk_cmd(who, d, url, key):
    """The LiveKit lab app's start, up to the call's own flags."""
    return (f"/app/tremulator --lab --url {url} --token {lk_token(who)} --name {who} "
            f"--out {d}/{who}.jsonl " + lk_trial_args + (f"--key {key}" if key else ""))


def eve_voice_facts(host_d):
    """The clicks Bob sent, as the eavesdropper's speaker heard them."""
    sent, heard = (os.path.join(host_d, f) for f in ("bob_sent.mkv", "eve_heard.mkv"))
    if not (os.path.exists(sent) and os.path.exists(heard)):
        return {"missing": [os.path.basename(p) for p in (sent, heard) if not os.path.exists(p)]}
    try:
        return voice_delay(sent, heard, os.path.join(host_d, "eve_voice_delay.jsonl"), speech)
    except RuntimeError as e:
        return {"error": str(e)[:500]}


def last_lines(path, n):
    """The last n lines of a phone's log, parsed, or None."""
    if not os.path.exists(path):
        return None
    return [json.loads(l) for l in open(path).read().splitlines()[-n:] if l.strip()]


def outside_packets(host_d, phones):
    """UDP packets each phone sent off the lab network, from its media
    capture (UDP only, so TCP is not seen). A lab call should send none;
    the Chrome phone sent 199-233 per call to Google before the web build
    stopped using the CDN (calls47/48)."""
    out = {}
    for c in phones:
        p = os.path.join(host_d, f"{c}_media.pcap")
        if not os.path.exists(p):
            out[c] = None
            continue
        r = sh(["tcpdump", "-nr", p, "udp and not dst net 172.16.0.0/12 and not dst net 224.0.0.0/4 "
                                    "and not ip6"])
        out[c] = len([l for l in r.stdout.splitlines() if l.strip()])
    return out


QDISC = re.compile(r"Sent (\d+) bytes (\d+) pkt \(dropped (\d+), overlimits (\d+) requeues (\d+)\)\s+backlog (\d+)b (\d+)p")


def qdisc_watch(nodes, d):
    """Every 5 s, each machine's own shaping counters (tc -s qdisc on eth0:
    bytes and packets sent, dropped, and the queue held) with the time, to
    <node>_qdisc.log; the loop's pid in <node>_qdisc.pid. calls20 P1-blocked:
    the round trip reached 15 s with only sound (~16 kbit/s each way) on a
    50 kbit/s relay link, and nothing measured the relay's queue."""
    for c in nodes:
        sh(["docker", "exec", "-d", "-u", "0", c, "sh", "-c",
            f"mkdir -p {d}; echo $$ > {d}/{c}_qdisc.pid; while :; do echo t=$(date +%s.%N); "
            f"tc -s qdisc show dev eth0; "
            f"{{ echo t=$(date +%s.%N); tc -s qdisc show dev ifb0; }} >> {d}/{c}_qdisc_in.log 2>&1; "
            f"sleep 5; done > {d}/{c}_qdisc.log 2>&1"])


def media_capture(phones, d):
    """Each phone's UDP packets on eth0, first 96 bytes (to the end of the
    RTP header and its extensions), to <phone>_media.pcap; tcpdump's pid in
    <phone>_media.pid. A packet the phone sent is captured after its own
    outgoing shaper; a packet it received is captured BEFORE its own
    incoming shaper (eth0's tap runs before the redirect to ifb0): vs1,
    2026-11-30, Alice's eth0 capture held all 3,194 of Bob's sound packets
    that Bob's capture sent, on a link set to lose 2%. So, where the phone
    has an incoming shaper, ifb0 is captured too, to <phone>_media_in.pcap
    (pid <phone>_media_in.pid): ifb0's tap sees each packet as it leaves the
    shaper, so this is the packet as the phone got it. calls26: with abs-send-time and
    transport-cc dropped, P1 direct heard 73 of 87 clicks against 82 of 87,
    at the same loss (~5%), and the only capture was the server's, so no
    missed click could be put against a lost or a late packet."""
    for c in phones:
        sh(["docker", "exec", "-d", "-u", "0", c, "sh", "-c",
            f"mkdir -p {d}; tcpdump -i eth0 -s 96 -U -w {d}/{c}_media.pcap udp "
            f"2>{d}/{c}_media.err & echo $! > {d}/{c}_media.pid"])
        sh(["docker", "exec", "-d", "-u", "0", c, "sh", "-c",
            f"ip link show ifb0 >/dev/null 2>&1 || exit 0; "
            f"tcpdump -i ifb0 -s 96 -U -w {d}/{c}_media_in.pcap udp "
            f"2>{d}/{c}_media_in.err & echo $! > {d}/{c}_media_in.pid"])


def capture_start(c, d, stem, filt):
    """Every packet on `c`'s eth0 matching `filt`, whole (-s 0), to
    <stem>.pcap; tcpdump's pid in <stem>.pid."""
    sh(["docker", "exec", "-d", "-u", "0", c, "sh", "-c",
        f"mkdir -p {d}; tcpdump -i eth0 -s 0 -U -w {d}/{stem}.pcap {filt} "
        f"2>{d}/{stem}.err & echo $! > {d}/{stem}.pid"])
    time.sleep(1)


def capture_stop(c, d, stem):
    dx(c, "sh", "-c", f"kill -INT $(cat {d}/{stem}.pid) 2>/dev/null; sleep 1; true", user="0")


def relay_control(turn, alice, d, host_d):
    """E4's positive control: the click track sent as plain (unencrypted)
    Opus RTP from Alice's container to the relay's address, recorded at the
    relay as the call was. The same scan must find the clicks in it."""
    track = os.path.join(host_d, "control_track.wav")
    call_track(track, 9)
    capture_start(turn, d, "relay_control", f"udp port {CONTROL_PORT}")
    r = dx(alice, "sh", "-c",
           f"ffmpeg -loglevel error -re -i {d}/control_track.wav -c:a libopus -b:a 32k "
           f"-f rtp rtp://{ip_of(turn)}:{CONTROL_PORT} > {d}/relay_control_send.log 2>&1; echo $?",
           timeout=300)
    capture_stop(turn, d, "relay_control")
    return {"relay_control_send_exit": r.stdout.strip()}


def media_stop(phones, d):
    for c in phones:
        dx(c, "sh", "-c", f"kill -INT $(cat {d}/{c}_media.pid) 2>/dev/null; "
           f"[ -e {d}/{c}_media_in.pid ] && kill -INT $(cat {d}/{c}_media_in.pid) 2>/dev/null; "
           f"sleep 1; true", user="0")


def qdisc_stop(nodes, d):
    for c in nodes:
        dx(c, "sh", "-c", f"kill $(cat {d}/{c}_qdisc.pid) 2>/dev/null; true", user="0")


def qdisc_facts(nodes, host_d, stem="_qdisc"):
    """Per machine: the last counters read, and the largest queue seen."""
    out = {}
    for c in nodes:
        p = os.path.join(host_d, f"{c}{stem}.log")
        if not os.path.exists(p):
            out[c] = None
            continue
        # Only the root qdisc's counters: on a `-blocked` or `--shape-only`
        # call eth0 also carries an `ingress ffff:` qdisc (the direct-route
        # drop filter, the redirect to ifb), printed after the root one, and
        # until 2026-12-10 its counters were read as the link's (review of
        # qc1: 202 "dropped" against netem's 249).
        rows = [tuple(int(g) for g in m.groups())
                for block in re.split(r"(?m)^(?=qdisc )", open(p).read())
                if block.startswith("qdisc ") and " root " in block.splitlines()[0]
                for m in QDISC.finditer(block)]
        if not rows:
            out[c] = {"samples": 0}
            continue
        sent_b, sent_p, dropped, _, _, _, _ = rows[-1]
        out[c] = {"samples": len(rows), "sent_bytes": sent_b, "sent_pkts": sent_p,
                  "dropped": dropped, "max_backlog_bytes": max(r[5] for r in rows),
                  "max_backlog_pkts": max(r[6] for r in rows)}
    return out


def cut_links(phones, d, seconds):
    """CUT_AT_S from now, each phone's own interface drops every packet for
    `seconds`, then is cleared; the times are written beside the logs. Runs
    in each container, as root (tc), its pid recorded for clear_shaping."""
    for c in phones:
        who = c.split("-")[-1].rstrip("5")
        # Each time is written to a temporary file and renamed, so a loop
        # killed mid-write by clear_shaping leaves no file rather than an
        # empty one (calls10 cut120-blocked: the cut ended as the profile's
        # clean-up ran, and an empty bob_cut.end stopped the run).
        start_loop(c, f"sleep {CUT_AT_S}; date +%s.%N > {d}/{who}_cut.start.tmp && "
                      f"mv {d}/{who}_cut.start.tmp {d}/{who}_cut.start; "
                      f"tc qdisc replace dev eth0 root netem loss 100%; sleep {seconds}; "
                      f"tc qdisc del dev eth0 root; date +%s.%N > {d}/{who}_cut.end.tmp && "
                      f"mv {d}/{who}_cut.end.tmp {d}/{who}_cut.end")


def improve_links(cs, d, profile, after_s):
    """`after_s` from now, each container's link becomes `profile`'s, for
    the rest of the call; the time is written beside the logs. A loop, its
    pid recorded, so clear_shaping kills it if the call ends first."""
    rate, rtt, loss, _internal = PROFILES[profile]
    for c in cs:
        start_loop(c, f"sleep {after_s}; tc qdisc replace dev eth0 root netem "
                      f"delay {rtt / 2}ms loss {loss}% rate {rate}kbit && "
                      f"date +%s.%N > {d}/{c}_improve.at.tmp && "
                      f"mv {d}/{c}_improve.at.tmp {d}/{c}_improve.at")


def improve_facts(host_d, cs):
    """When each container's link changed, or None where it never did."""
    out = {}
    for c in cs:
        p = os.path.join(host_d, f"{c}_improve.at")
        out[c] = float(open(p).read()) if os.path.exists(p) else None
    return out


def cut_links_on(phones, d, seconds, log_path, event):
    """As cut_links, but each phone's cut starts when `event` first
    appears in `log_path` (polled every 50 ms, given up after 120 s, which
    leaves no cut.start file), not at a fixed time."""
    for c in phones:
        who = c.split("-")[-1].rstrip("5")
        start_loop(c, f"i=0; until grep -qE '\"event\": *\"{event}\"' {log_path} 2>/dev/null; do "
                      f"i=$((i+1)); [ $i -ge 2400 ] && exit 0; sleep 0.05; done; "
                      f"date +%s.%N > {d}/{who}_cut.start.tmp && "
                      f"mv {d}/{who}_cut.start.tmp {d}/{who}_cut.start; "
                      f"tc qdisc replace dev eth0 root netem loss 100%; sleep {seconds}; "
                      f"tc qdisc del dev eth0 root; date +%s.%N > {d}/{who}_cut.end.tmp && "
                      f"mv {d}/{who}_cut.end.tmp {d}/{who}_cut.end")


def cut_facts(host_d, seconds):
    """When each phone's link went and came back, and the clicks sent before
    the cut and after it with how many were heard (voice_delay.jsonl)."""
    times = {}
    for who in ("alice", "bob"):
        for edge in ("start", "end"):
            p = os.path.join(host_d, f"{who}_cut.{edge}")
            text = open(p).read().strip() if os.path.exists(p) else ""
            # No time: the loop was killed first (the profile ended before
            # the cut did, and its clean-up restored the link).
            times[f"{who}_{edge}"] = float(text) if text else None
    out = {"planned_s": seconds, **times}
    starts = [times[f"{w}_start"] for w in ("alice", "bob") if times[f"{w}_start"]]
    ends = [times[f"{w}_end"] for w in ("alice", "bob") if times[f"{w}_end"]]
    pairs_p = os.path.join(host_d, "voice_delay.jsonl")
    if starts and ends and os.path.exists(pairs_p):
        pairs = [json.loads(l) for l in open(pairs_p)]
        before = [p for p in pairs if p["sent"] < min(starts)]
        after = [p for p in pairs if p["sent"] > max(ends)]
        heard_after = sorted(p["delay_ms"] for p in after if p["delay_ms"] is not None)
        out.update({
            "clicks_before": len(before),
            "heard_before": sum(p["delay_ms"] is not None for p in before),
            "clicks_after": len(after), "heard_after": len(heard_after),
            "first_heard_after_s": next((round(p["sent"] - max(ends), 1) for p in after
                                         if p["delay_ms"] is not None), None),
            "delay_after_median_ms": heard_after[len(heard_after) // 2] if heard_after else None})
    return out


def start_pattern(c, who):
    """Split screen: the phone's moving test pattern in a window titled
    pattern-<who> on the right half of its screen, the window its app sends
    (`--video-window`). Any pattern still up is closed first and its window
    proved gone, so there is exactly one."""
    dx(c, "sh", "-c", "pkill -x ffplay; true")
    for _ in range(40):
        if dx(c, "xdotool", "search", "--name", f"^pattern-{who}$", timeout=10).returncode != 0:
            break
        time.sleep(0.25)
    else:
        raise RuntimeError(f"{c}: an old pattern-{who} window would not close")
    sh(["docker", "exec", "-d", c, "sh", "-c",
        f"ffplay -loglevel error -noborder -window_title pattern-{who} -left {PATTERN_X} -top 0 "
        f"-x 1280 -y 720 -an -f lavfi \"{PATTERN[who]}\" > /tmp/ffplay.log 2>&1"])
    for _ in range(40):
        r = dx(c, "xdotool", "search", "--onlyvisible", "--name", f"^pattern-{who}$", timeout=10)
        if r.returncode == 0:
            break
        time.sleep(0.25)
    else:
        raise RuntimeError(f"{c}: pattern-{who} window never mapped")
    # libwebrtc's X11 window list keeps only windows a window manager has
    # marked normal (WM_STATE = NormalState, ICCCM 4.1.3.1), and the lab
    # has no window manager: e5m-check-video's first call listed 0 windows.
    # The mark is set here, as a manager would on mapping the window.
    wid = r.stdout.split()[0]
    m = dx(c, "xprop", "-id", wid, "-f", "WM_STATE", "32c", "-set", "WM_STATE", "1,0", timeout=10)
    if m.returncode:
        raise RuntimeError(f"{c}: WM_STATE on pattern-{who}: {m.stderr.strip()}")


WINDOW = re.compile(r'^\s*0x[0-9a-f]+ "([^"]*)":.*?\s(\d+)x(\d+)\+(-?\d+)\+(-?\d+)')


def window_layout(c):
    """Each named top-level window's size and place, {name: [w, h, x, y]}.
    Split screen needs the app's window exactly on APP_AREA, the area
    recorded, and the pattern beside it."""
    out = {}
    for line in dx(c, "xwininfo", "-root", "-children", timeout=10).stdout.splitlines():
        m = WINDOW.match(line)
        if m and m.group(1):
            out[m.group(1)] = [int(g) for g in m.groups()[1:]]
    return out


def pattern_on_top(c):
    """True when the test pattern is above the app's window. xwininfo lists
    the root's children top of the stack first (checked in the phone image:
    a later window is listed first, and a raised one moves to the front)."""
    out = dx(c, "xwininfo", "-root", "-children", timeout=10).stdout
    for line in out.splitlines():
        if '("ffplay"' in line:
            return True
        if '"tremulator"' in line:
            return False
    return False


def raise_pattern(c, tries):
    """Once the app's window is visible, raise the pattern until the stack
    shows it on top, every 0.25 s for up to `tries` attempts."""
    for _ in range(tries):
        if dx(c, "xdotool", "search", "--onlyvisible", "--name", "^tremulator$",
              timeout=10).returncode == 0:
            dx(c, "xdotool", "search", "--class", "ffplay", "windowraise", timeout=10)
            if pattern_on_top(c):
                return True
        time.sleep(0.25)
    return False


def read(c, path):
    return dx(c, "cat", path, timeout=10).stdout.strip() or None


def voice_facts(host_d, speech=False, clicks_from="alice"):
    """One-way voice delay per click (voice_delay.py), or why there is none:
    from the clicking phone's microphone to the other phone's speaker."""
    sent, heard = (os.path.join(host_d, f"{f}.mkv") for f in VOICE[clicks_from])
    if not (os.path.exists(sent) and os.path.exists(heard)):
        return {"missing": [os.path.basename(p) for p in (sent, heard) if not os.path.exists(p)]}
    try:
        return voice_delay(sent, heard, os.path.join(host_d, "voice_delay.jsonl"), speech)
    except RuntimeError as e:
        return {"error": str(e)[:500]}
    except subprocess.TimeoutExpired as e:
        # e5r1 P2: one onset-detector run took over 600 s, then 15 s on the
        # same files after; the call's voice is lost, not the whole pass
        # (`--reanalyse` measures it again from the files).
        return {"error": f"timed out: {str(e)[:400]}"}


AREA = {(False, "alice"): "own-pattern", (False, "bob"): "alice-picture",
        (True, "alice"): "bob-picture", (True, "bob"): "alice-picture"}


def recording_facts(host_d, who, split=False, stem="screen"):
    """Frozen video on one phone's recording, by ffmpeg freezedetect (the
    Gate 1 instrument), over two windows, clipped to the recording:
    - connected-to-first-end: that phone's connected line to the FIRST
      call-ended line of either phone (media stops when either hangs up;
      calls8 P1's Bob logged the end 61 s after Alice and was divided by
      his longer call);
    - placed-to-hangup: Alice's call-started to Alice's call-ended, the
      window WhatsApp's numbers were recomputed over (call tap to hang-up,
      lab/baseline/whatsapp_frozen_check.py); it includes the setup, when
      no picture has arrived yet.
    The top-level numbers are the split screen's placed-to-hangup, else
    connected-to-first-end (every run before 2026-11-28). `area` says what
    the recording shows: without the split, Alice's is her own pattern
    (it reads 0 frozen whatever arrives) and Bob's is Alice's picture.
    Plus three stills from the call to look at."""
    mp4 = os.path.join(host_d, f"{who}_{stem}.mp4")
    start_file = os.path.join(host_d, f"{who}_record.start" if stem == "screen" else f"{who}_{stem}_record.start")
    if not os.path.exists(mp4) or not os.path.exists(start_file):
        return None
    length = float(sh(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                       "-of", "csv=p=0", mp4]).stdout.strip())
    # Gate 1's settings exactly (lab/baseline/README.md): n=-60dB, d=0.5.
    fd = sh(["ffmpeg", "-hide_banner", "-i", mp4, "-vf", "freezedetect=n=-60dB:d=0.5", "-map", "0:v",
             "-f", "null", "-"], timeout=600).stderr
    with open(mp4[:-4] + "_freezedetect.txt", "w") as f:
        f.write(fd)
    rec_start = utc(open(start_file).read())
    logs = {}
    for w in ("alice", "bob"):
        p = os.path.join(host_d, f"{w}.jsonl")
        logs[w] = [json.loads(l) for l in open(p)] if os.path.exists(p) else []
    def first(w, event):
        return next((utc(e["t"]) for e in logs[w] if e["event"] == event), None)
    ends = [utc(e["t"]) for w in logs for e in logs[w] if e["event"] == "call-ended"]
    bounds = {"connected-to-first-end": (first(who, "connected"), min(ends) if ends else None),
              "placed-to-hangup": (first("alice", "call-started"), first("alice", "call-ended"))}
    spans = freeze_spans(fd, length)
    windows = {}
    for name, (t0, t1) in bounds.items():
        if t0 is None or t1 is None:
            windows[name] = None
            continue
        a, b_end = t0 - rec_start, t1 - rec_start
        b = min(b_end, length)
        inside = [(max(s0, a), min(s1, b)) for s0, s1 in spans if s1 > a and s0 < b]
        frozen = sum(s1 - s0 for s0, s1 in inside)
        call = b - a
        windows[name] = {"call_window_s": [round(a, 2), round(b, 2)],
                         "window_cut_by_recording_s": round(b_end - b, 2),
                         "freezes": len(inside), "frozen_s": round(frozen, 2),
                         "frozen_s_per_min": round(frozen / call * 60, 2) if call > 0 else None}
    primary = "placed-to-hangup" if split else "connected-to-first-end"
    out = {"length_s": length, "area": AREA[(split, who)] if stem == "screen" else "own-pattern", "window": primary,
           "hangup_lag_s": round(max(ends) - min(ends), 2) if len(ends) > 1 else None,
           "windows": windows}
    if windows[primary] is None:
        return {**out, "call_window": None}
    out.update(windows[primary])
    a, b = windows[primary]["call_window_s"]
    stills = []
    for frac in (0.25, 0.5, 0.75):
        png = f"{mp4[:-4]}_{int(frac * 100)}.png"
        sh(["ffmpeg", "-y", "-loglevel", "error", "-ss", str(a + (b - a) * frac), "-i", mp4,
            "-frames:v", "1", png])
        stills.append(os.path.basename(png))
    out["stills"] = stills
    return out


def fingerprint_hunt(host_d):
    """The DTLS certificate fingerprints, as the stats name them, hunted in
    what the server holds and what crossed its interface."""
    fps = set()
    for who in ("alice", "bob"):
        p = os.path.join(host_d, f"{who}.jsonl")
        if not os.path.exists(p):
            continue
        for l in open(p):
            e = json.loads(l)
            # A phone's own fingerprints from its description (the
            # `gathered` event), so a call that never connected, whose stats
            # name no certificate, is still hunted (E3 b, 2026-11-21: the
            # plain-text setup run found 0 fingerprints and so hunted nothing).
            for v in e.get("fingerprints", []) if e.get("event") == "gathered" else []:
                if isinstance(v, str) and v:
                    fps.add(v)
            for r in e.get("reports", []):
                for k in ("localCertificateId", "remoteCertificateId"):
                    v = r.get(k)
                    if isinstance(v, str) and v.startswith("CF"):
                        fps.add(v[2:])
    tsv = os.path.join(host_d, "fingerprints.tsv")
    with open(tsv, "w") as f:
        for i, fp in enumerate(sorted(fps)):
            f.write(f"{i}\t{fp}\n")
    hits = os.path.join(host_d, "fingerprint_hits.jsonl")
    evidence = [os.path.join(host_d, f) for f in
                ("server_dump.json", "devices_dump.json", "fhirant.db", "traffic.pcap", "server.log")]
    evidence = [f for f in evidence if os.path.exists(f)]
    scan = sh(["python3", "-I", SCANNER, tsv, hits, *evidence], timeout=1800)
    # Positive control: the phones' own logs hold the fingerprints, so the
    # scanner must find them there, or a clean result above means nothing.
    control = os.path.join(host_d, "fingerprint_control_hits.jsonl")
    sh(["python3", "-I", SCANNER, tsv, control, os.path.join(host_d, "alice.jsonl")], timeout=600)
    def count(p):
        return sum(1 for _ in open(p)) if os.path.exists(p) else None

    # The scanner reads traffic.pcap twice, as packets and as reassembled
    # TCP streams ("traffic.pcap#tcp"), and lists a find under each view, so
    # fingerprint_hits counts one find in the capture twice (E3 review,
    # 2026-12-08: e3b-planted2's 94 lines were 47 finds). Hits per view say
    # how many distinct finds there were.
    def by_view(p):
        if not os.path.exists(p):
            return None
        out = {}
        for line in open(p):
            where = json.loads(line).get("where", "")
            view = os.path.basename(where.split("|")[0])
            out[view] = out.get(view, 0) + 1
        return out
    # With no fingerprint to hunt, 0 hits means nothing: say so.
    return {"fingerprints": len(fps), "fingerprint_scan_blind": not fps,
            "fingerprint_scan_exit": scan.returncode,
            "fingerprint_hits": count(hits), "fingerprint_hits_by_view": by_view(hits),
            "fingerprint_control_hits": count(control)}


def reanalyse():
    """`--reanalyse --label L`: the frozen-video and voice numbers again from
    a finished run's files on disk, with today's code, into
    results/L-reanalysed.jsonl. Nothing runs in Docker."""
    out = open(os.path.join(HERE, "results", f"{label}-reanalysed.jsonl"), "a")
    for l in open(os.path.join(HERE, "results", f"{label}.jsonl")):
        r = json.loads(l)
        if "profile" not in r:
            continue
        host_d = os.path.join(outroot, r["profile"])
        rec = {"run": label, "profile": r["profile"], "reanalysed": time.strftime("%Y-%m-%dT%H:%M:%S"),
               "recording_bob": recording_facts(host_d, "bob", r.get("split_screen", False)),
               "recording_alice": recording_facts(host_d, "alice", r.get("split_screen", False)),
               "voice": voice_facts(host_d, r.get("speech", False), r.get("clicks_from", "alice"))}
        out.write(json.dumps(rec) + "\n")
        out.flush()
        print(json.dumps(rec), flush=True)


if __name__ == "__main__":
    if "--reanalyse" in sys.argv:
        reanalyse()
        sys.exit(0)
    for name in profiles:
        parse(name)  # an unknown name fails before anything is built
    if "--skip-build" not in sys.argv:
        build()
    log({"event": "start", "profiles": profiles, "call_s": call_s})
    try:
        setup({parse(n)[2] for n in profiles})
        for name in profiles:
            run_profile(name)
    finally:
        teardown()
        log({"event": "end"})
