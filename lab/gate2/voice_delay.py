#!/usr/bin/env python3
"""One-way voice delay from two recordings on one clock: what went into the
sender's microphone and what came out of the receiver's speaker.

    voice_delay.py SENT.mkv RECEIVED.mkv OUT.jsonl     a call's two recordings
    voice_delay.py --self-check DIR                    the instrument, offline
    voice_delay.py --self-check-speech DIR             the same, with speech

With speech (E7, `call_track`): the same clicks with real speech between
them, so the call carries the load of a person talking. The speech is ITU-T
P.501 (07/2026) clause 7.3.2, the British English single-talk sequence
(speech/, with ITU's notice), looped, at half its level, stopping 1 s before
each click and resuming 1 s after it.

Each recording is made in its container by ffmpeg's PulseAudio input
(record_cmd) with every 10 ms packet stamped with its arrival on the wall
clock (`-use_wallclock_as_timestamps 1`) and listed in the recording's log
(<recording>_record.log, ashowinfo lines); the containers share the host's
clock. The recording's start is the earliest of (arrival - audio before the
packet): a packet can arrive late, never early, so the earliest bounds the
true start most tightly. The start stamp ffmpeg prints by default was wrong
by 60-722 ms, varying per recording (pulse_stamp_check.py, 2026-10-17, two
recordings of one sound in one container: 16 of 16 trials). Onsets come from Gate 1's
amplitude detector (lab/tool/bin/baseline_onsets.dart, threshold 0.5 of the
file's peak, 150 ms dead time), so the instrument is the one that measured
WhatsApp.

Each click is one 30 ms beep whose pitch is its number modulo 6
(CODE_TONES, call_track). Both recordings are band-passed around each tone
in turn and onsets found in each, so a click heard is known by its number.
A heard beep counts only where its band reaches CLICK_FRACTION of the sent
beep's peak in that band (coded):
the self-check's band with its clicks removed peaked at 0.28 (the next
tones leaking through) and speech alone at 0.10; calls241fc's heard sound
(the 1 kHz track) at 0.31 of a beep in the top bands, and its beep arrived
at 1.17 of the level sent. Heard beeps paired with no click are counted
(heard_unpaired): noise taken for beeps shows there. Clicks sent are paired
with clicks heard in order (a call's sound plays in order), each with one
heard after it, within PAIR_WINDOW_S, carrying the same tone, so as to pair
the most clicks, and of those the least total delay (pair); a click with
none is counted as lost.

Why tones: until calls23 every click was the same 1 kHz beep, paired with the
first click heard within 3 s after it, so a click 10-13 s late read as the
next click on time (calls23a: 8 ms, with a 15 s round trip) and one later
than 3 s counted as lost. Two beeps a gap apart (13036c9) carried the number
but any lost beep lost the click: calls241fc P1 (5% loss at each phone), 8
of 29 clicks unread, each a lone beep with its partner gone; one beep a
click keeps the loss exposure Gate 1's single clap had. The beeps of
pulse_stamp_check.py and cross_stamp_check.py (click_track_cmd) stay single
1 kHz: they time one recording against another, not a call.

A received file whose peak is under 1,000 of 32,767 is reported as silent and
yields no pairs: on near-silence the detector's 0.5-of-peak level falls into
the noise and would pair noise with clicks.

The self-check makes a click track, a copy delayed by a known 0.300 s and a
copy with every third click removed, and must read back 300 ms and the loss
count; it is the known condition the instrument is tested under first.
"""
import bisect
import contextlib
import json
import math
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import wave
from array import array

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.abspath(os.path.join(HERE, "..", "tool"))
SILENT_PEAK = 1000
# Click n's pitch is CODE_TONES[n % 6]: about 1.35 apart, so through
# another tone's band (Q 8) a beep is at most about 0.2 of its own band's
# peak, under the detector's 0.5; within Opus wideband's 8 kHz.
CODE_TONES = [800, 1100, 1500, 2000, 2700, 3600]
BEEP_S = 0.03
# Under the 60 s after which the codes repeat.
PAIR_WINDOW_S = 50.0
SPEECH = os.path.join(HERE, "speech", "P501_7.3.2_FB_male_female_single-talk_seq.wav")
SPEECH_GAIN = 0.5
SPEECH_GAP_S = 1.0  # quiet either side of each click
BAND = "bandpass=f={}:t=q:w=8"
# A heard onset counts as a beep only if (calls26, all 18 runs, e7_surround.py:
# 480 paired onsets and 88 not, results/calls26-surround.jsonl):
# - its band reaches CLICK_FRACTION of the sent beep's peak in that band.
#   0.5 (9a31ce1) dropped real beeps the codec left at 0.36-0.46, whole
#   pitches at a time in some calls (1100 Hz in calls262fd P1-blocked);
# - the whole recording is quiet around it, at most QUIET_FRACTION of the
#   beep's own peak over QUIET_WINDOWS (s from the onset), as the track
#   keeps SPEECH_GAP_S clear either side: 66 of the 88 unpaired onsets had
#   sound there and 11 of 480 paired ones did, those mostly paired 2-27 s
#   off the call's median, so strays themselves. Over 0.8 s it dropped 13
#   more real beeps, where the receiver had sped playback up through the
#   quiet; over 0.3 s it kept 2 more;
# - no other band's onset within BEEP_S of it is stronger, against its own
#   band's sent peak: the leak of a real beep into a neighbouring band came
#   at 0.25-0.37 at the same instant (calls262dd, calls263dd).
# With all three, every one of the 18 runs had no unpaired onset, and 468
# of 522 clicks paired against 459 under the half-level rule. The rule was
# fitted to those runs; the self-check holds each case as a known condition.
CLICK_FRACTION = 0.25
QUIET_FRACTION = 0.1
# acoustic_wav: what a room microphone needs before the bands read it.
ACOUSTIC_HIGHPASS_HZ = 300
ACOUSTIC_MUTE_S = 1.0
ACOUSTIC_PEAK = 26210
# The room's hiss in a beep's own band, after acoustic_wav, reaches 7-15% of
# the beep (self-check's air copy, made to pxvo1's noise); speech-free, so
# the bar is CLICK_FRACTION's, not QUIET_FRACTION's.
ACOUSTIC_QUIET_FRACTION = 0.25
# A beep through the air must reach this many times its band's noise floor
# (noise_floor). pxvo1's beeps stood 14-38 times the band's median level at
# their tone (a 30 ms Goertzel sweep, 2026-12-06); 8 keeps them and leaves
# the hiss's own peaks (~3 times the median) out.
ACOUSTIC_FLOOR_X = 8
# A beep through the air must be this many times the loudest other band at
# the same instant: a tone fills one band, a room sound (a knock, a voice)
# all of them. Fitted on pxvo2 (2026-12-07): its four clicks stood 3.4-4.9
# times the next band, its 13 room sounds 1.1-1.7. Over all ten acoustic
# calls (voice_tonal_diag.py, results/voice_tonal_diag.jsonl, independent
# review 2026-12-07): of 470 onsets passing the other rules it removed 331,
# all at 2.33 or under; kept clicks went down to 2.53. It is not a clean
# split: two real clicks with room sound on top (1.05, 1.64; pxvd1 P2 click
# 10, pxvd3 P3 click 6) are removed and count as lost, and tonal strays at
# 2.6-2.9 (pxvd2 P3) pass and show as unpaired.
ACOUSTIC_TONAL_X = 2.5
QUIET_WINDOWS = ((-0.5, -0.15), (0.2, 0.5))


def sh(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=600, **kw)
    if r.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd)}: {r.stderr.strip()}")
    return r.stdout


def click_track_cmd(path, clicks):
    """sox: a 30 ms 1 kHz tone 5 s into every 10 s, `clicks` times (Gate 1:
    10 s of silence around each clap)."""
    return ["sox", "-n", "-r", "48000", "-c", "1", "-b", "16", path,
            "synth", "0.03", "sine", "1000", "vol", "0.8", "pad", "5", "4.97", "repeat", str(clicks - 1)]


def speech_track(path, seconds):
    """SPEECH looped at SPEECH_GAIN for `seconds`, no clicks: a person
    talking into one phone throughout while the other phone's clicks time
    the voice (Gate 1's operator talked into the field phone, E5 matched
    runs). 48 kHz mono 16-bit."""
    rate = 48000
    with wave.open(SPEECH) as w:
        if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (48000, 1, 2):
            raise RuntimeError(f"{SPEECH}: not 48 kHz mono 16-bit")
        talk = array("h", w.readframes(w.getnframes()))
    n = int(seconds * rate)
    out = array("h", (int(talk[i % len(talk)] * SPEECH_GAIN) for i in range(n)))
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(out.tobytes())


def call_track(path, clicks, speech=False):
    """The call's sound: click n 5 s into its 10 s, a 30 ms tone of
    CODE_TONES[n % 6] at 0.8 of full scale; with
    `speech`, SPEECH looped in between at SPEECH_GAIN, SPEECH_GAP_S clear of
    each click. 48 kHz mono 16-bit."""
    rate = 48000
    talk = None
    if speech:
        with wave.open(SPEECH) as w:
            if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (48000, 1, 2):
                raise RuntimeError(f"{SPEECH}: not 48 kHz mono 16-bit")
            talk = array("h", w.readframes(w.getnframes()))
    out = array("h", bytes(2 * clicks * 10 * rate))
    k = 0
    for c in range(clicks):
        base = c * 10 * rate
        if talk is not None:
            for a, b in ((0, 5 - SPEECH_GAP_S), (5 + SPEECH_GAP_S, 10)):
                for i in range(base + int(a * rate), base + int(b * rate)):
                    out[i] = int(talk[k % len(talk)] * SPEECH_GAIN)
                    k += 1
        tone = CODE_TONES[c % len(CODE_TONES)]
        for i in range(int(BEEP_S * rate)):
            out[base + 5 * rate + i] = int(0.8 * 32767 * math.sin(2 * math.pi * tone * i / rate))
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(out.tobytes())


FRAGMENT_BYTES = 1920  # 10 ms of 48 kHz stereo 16-bit, the pulse default format
FRAME = re.compile(r"Parsed_ashowinfo_\d+ @ \S+\] n:(\d+) pts:(-?\d+) .*? rate:(\d+) nb_samples:(\d+)")


def record_cmd(source, stem, cap_s):
    """The shell command recording PulseAudio `source` to <stem>.mkv with
    each packet's arrival logged to <stem>_record.log. No -t: with -copyts
    (which keeps the arrival stamps) -t counts from 0 and the file came out
    empty (calls6), so `timeout -s INT` is the cap and the caller stops it
    with SIGINT. ashowinfo's pts is in units of 1/rate (its first value
    divided by 48000 equals ffmpeg's printed start, checked 2026-10-17)."""
    return (f"exec timeout -s INT {cap_s} ffmpeg -y -nostdin -hide_banner -nostats "
            f"-use_wallclock_as_timestamps 1 -f pulse -fragment_size {FRAGMENT_BYTES} -i {source} "
            f"-copyts -af ashowinfo -ac 1 -c:a pcm_s16le {stem}.mkv > {stem}_record.log 2>&1")


def start_time(path):
    """The wall-clock time of the recording's first sample: the earliest
    (packet arrival - audio before that packet) over the packets in
    <recording>_record.log."""
    log = os.path.splitext(path)[0] + "_record.log"
    best, before = None, 0
    with open(log, errors="replace") as f:
        for line in f:
            m = FRAME.search(line)
            if m is None:
                continue
            _, pts, rate, samples = (int(g) for g in m.groups())
            t = (pts - before) / rate
            best = t if best is None else min(best, t)
            before += samples
    if best is None:
        raise RuntimeError(f"{os.path.basename(log)}: no packet times (ashowinfo lines)")
    return best


def lag(path):
    """For a recording's sample time t (s from its first sample), the wall
    time lost before t: samples PulseAudio dropped (an overrun) leave the
    rest of the file early on the clock. A packet's arrival less the audio
    before it is the recording's start plus whatever is lost so far plus
    how late that packet came; lateness passes and loss stays, so the loss
    up to a packet is the least such value from it on, less the start.
    pxvd2 P3-blocked (2026-12-07): the laptop microphone lost 0.38 s from
    120 s on and its clicks read up to that much early (217 ms on P3);
    Bob's monitor lost nothing in the same call. One direction only: a
    recording whose sample clock runs fast against the wall (more samples
    than wall time) is not corrected (pxvd2 P3 Bob's: 5.9 ms over 200 s),
    and near a recording's end the shorter suffix can read a few ms high
    (pxvo1's last click: 1.8 to 5.6 ms); both found by the 2026-12-07
    review."""
    log = os.path.splitext(path)[0] + "_record.log"
    points, before = [], 0
    with open(log, errors="replace") as f:
        for line in f:
            m = FRAME.search(line)
            if m is None:
                continue
            _, pts, rate, samples = (int(g) for g in m.groups())
            points.append((before / rate, (pts - before) / rate))
            before += samples
    if not points:
        raise RuntimeError(f"{os.path.basename(log)}: no packet times (ashowinfo lines)")
    best = min(x for _, x in points)
    times, lost, run = [], [], float("inf")
    for t, x in reversed(points):
        run = min(run, x)
        times.append(t)
        lost.append(run - best)
    times.reverse()
    lost.reverse()
    return lambda t: lost[max(0, bisect.bisect_right(times, t) - 1)]


@contextlib.contextmanager
def scratch(near):
    """A folder beside `near` for the WAVs made from it, removed on leaving.
    Each WAV is rebuilt from its recording byte for byte (calls312c0 P1,
    2026-10-28), and kept beside it they were 14 a call, 55 GB of
    results/ by calls31, which filled the disk mid-run."""
    d = tempfile.mkdtemp(prefix=".wav-", dir=os.path.dirname(os.path.abspath(near)))
    try:
        yield d
    finally:
        shutil.rmtree(d, ignore_errors=True)


def to_wav(path, into, band=None):
    """`path` as 48 kHz mono 16-bit WAV in folder `into` (a `scratch`),
    band-passed around `band` Hz if set."""
    stem = os.path.splitext(os.path.basename(path))[0]
    wav = os.path.join(into, stem + (f"_band{band}.wav" if band else ".wav"))
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", path, "-ac", "1", "-ar", "48000",
        *(["-af", BAND.format(band)] if band else []), "-c:a", "pcm_s16le", wav])
    return wav


def noise_floor(wav, span=BEEP_S + 0.02):
    """The median over the recording of `level_at`'s peak per `span`."""
    with wave.open(wav) as w:
        a = array("h", w.readframes(w.getnframes()))
        n = int(span * w.getframerate())
    return statistics.median(max((abs(x) for x in a[i:i + n]), default=0) for i in range(0, len(a), n))


def peak(wav):
    with wave.open(wav) as w:
        a = array("h", w.readframes(w.getnframes()))
    return max((abs(s) for s in a), default=0)


ONSETS_SRC = os.path.join(TOOL, "bin", "baseline_onsets.dart")
ONSETS_EXE = os.path.join(TOOL, "build", "baseline_onsets.dill")


def onsets_exe():
    """The detector compiled once to a kernel file (dart compile kernel; exe
    refuses a package with build hooks, sqlite3's), rebuilt when its source
    (or the library it uses) is newer. `dart run` per band hung past 600 s twice in E5 (e5r1 P2,
    e5r2 P3-blocked, both the second band of a call) and took 1.3 s on the
    same files after; the compiled program leaves out what `dart run` does
    before the code runs (resolving packages, build hooks)."""
    lib = os.path.join(TOOL, "lib")
    newest = max([os.path.getmtime(ONSETS_SRC), os.path.getmtime(os.path.join(TOOL, "pubspec.lock"))] +
                 [os.path.getmtime(os.path.join(r, f)) for r, _, fs in os.walk(lib) for f in fs])
    if not os.path.exists(ONSETS_EXE) or os.path.getmtime(ONSETS_EXE) < newest:
        os.makedirs(os.path.dirname(ONSETS_EXE), exist_ok=True)
        r = subprocess.run(["dart", "compile", "kernel", ONSETS_SRC, "-o", ONSETS_EXE],
                           cwd=TOOL, capture_output=True, text=True, timeout=600)
        if r.returncode != 0:
            raise RuntimeError(f"dart compile kernel: {r.stderr[-500:]}")
    return ONSETS_EXE


def onsets(wav, threshold=0.5):
    """Onset times (s) in `wav`: where it first passes `threshold` of its own
    peak, at least 150 ms after the last (baseline.dart onsets)."""
    out = sh(["dart", onsets_exe(), os.path.abspath(wav), "--threshold", repr(threshold)], cwd=TOOL)
    return [float(m.group(1)) for m in re.finditer(r"^\s+([\d.]+) s", out, re.M)]


def level_at(wav, t, span=BEEP_S + 0.02):
    """The peak of `wav` over `span` seconds from `t`."""
    with wave.open(wav) as w:
        w.setpos(max(0, min(w.getnframes(), int(t * w.getframerate()))))
        a = array("h", w.readframes(int(span * w.getframerate())))
    return max((abs(x) for x in a), default=0)


def coded(path, start, sent_peaks=None, quiet_in_band=False, lost=lambda t: 0.0):
    """(time, code) for every beep in the recording at `path`, in time order,
    from its onsets in each tone's band, by the rule above CLICK_FRACTION;
    and each band's peak. Levels are fractions of one full beep through its
    own band: the largest of `sent_peaks` (each band's peak in the sent
    recording) or, for the sent recording itself, of its own. Every tone is
    made at the same level, so this is each band's own peak whenever every
    pitch was sent (26,210-26,212 in every band of all 18 calls26 runs); where a pitch was not,
    that band's peak is only the leak of the others (calls27a: 7,800 at
    3600 Hz, read as a full beep). Both sides use the same bar so a beep at
    full level is timed at the same point of its rise on each (one 2 ms
    apart when the sent side kept the detector's half-peak bar)."""
    with scratch(path) as tmp:
        full = to_wav(path, tmp)
        bands = [to_wav(path, tmp, tone) for tone in CODE_TONES]
        peaks = [peak(wav) for wav in bands]
        ref = [max(sent_peaks or peaks)] * len(CODE_TONES)
        found = []
        for code, wav in enumerate(bands):
            # The detector's own bar is half the band's peak in this recording,
            # so a beep at a third of a louder one in its band was never an
            # onset (the self-check's click 2).
            # Through the air the bar is the band's own noise floor times
            # ACOUSTIC_FLOOR_X: a room sound louder than every beep (pxvo1,
            # 1100 Hz band, before the call) set a fraction-of-peak bar above
            # the beeps.
            bar = (ACOUSTIC_FLOOR_X * noise_floor(wav) if quiet_in_band
                   else max(SILENT_PEAK, CLICK_FRACTION * ref[code]))
            for t in onsets(wav, min(1.0, bar / max(peaks[code], 1))):
                level = level_at(wav, t)
                if level < bar:
                    continue
                # Through the air the room's hiss fills the whole band as loud
                # as a beep (pxvo1), so the quiet around a beep is looked for in
                # the beep's own band; inside a phone, in the full sound, where
                # speech shows (the rule above).
                if quiet_in_band and level < ACOUSTIC_TONAL_X * max(
                        level_at(other, t) for i, other in enumerate(bands) if i != code):
                    continue
                quiet = wav if quiet_in_band else full
                beep = level_at(quiet, t)
                around = max(level_at(quiet, t + a, b - a) for a, b in QUIET_WINDOWS)
                if around <= (ACOUSTIC_QUIET_FRACTION if quiet_in_band else QUIET_FRACTION) * max(beep, 1):
                    found.append((t, code, level / ref[code]))
    kept = [(t, code) for t, code, f in found
            if not any(abs(t2 - t) <= BEEP_S and f2 > f for t2, _, f2 in found)]
    # On the wall clock: the start, the sample time, and what was lost before
    # it (lag).
    return sorted((start + t + lost(t), code) for t, code in kept), peaks


def pair(sent, heard):
    """(sent time, delay or None) for every click sent: sent and heard are
    (time, code), in time order. Of every pairing that keeps the order (a
    call's sound plays in order), same tone, heard after sent and within
    PAIR_WINDOW_S, the one pairing the most clicks; of those, the least
    total delay. Until 2026-12-07 each click took the first match after the
    last one paired, so a stray tone 32 s after a lost click took it and
    the next three clicks, heard before the stray, counted as lost
    (pxvd2 P3-blocked)."""
    n, m = len(sent), len(heard)
    ok = lambda i, j: heard[j][1] == sent[i][1] and sent[i][0] < heard[j][0] <= sent[i][0] + PAIR_WINDOW_S
    # best[i][j]: (pairs, -total delay) using sent[i:] and heard[j:].
    best = [[(0, 0.0)] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            b = max(best[i + 1][j], best[i][j + 1])
            if ok(i, j):
                c, dl = best[i + 1][j + 1]
                b = max(b, (c + 1, dl - (heard[j][0] - sent[i][0])))
            best[i][j] = b
    out, i, j = [], 0, 0
    while i < n:
        if j < m and ok(i, j):
            c, dl = best[i + 1][j + 1]
            if (c + 1, dl - (heard[j][0] - sent[i][0])) == best[i][j]:
                out.append((sent[i][0], heard[j][0] - sent[i][0]))
                i, j = i + 1, j + 1
                continue
        if j < m and best[i][j + 1] == best[i][j]:
            j += 1
        else:
            out.append((sent[i][0], None))
            i += 1
    return out


def acoustic_wav(path, into):
    """A heard recording made through the air (a microphone in the room
    hearing a phone's loudspeaker: pixel_call.py --voice, Gate 1's clap
    test) made comparable with one made inside the phone: high-passed at
    ACOUSTIC_HIGHPASS_HZ (the laptop's microphone sits at +7,038 of
    32,767 with a 331 standard deviation, pxvo1), its first ACOUSTIC_MUTE_S
    silenced (each recording opens on a full-scale pop), then scaled so its
    loudest sample is ACOUSTIC_PEAK (the level a beep has in a recording
    made inside the phone, 26,210). The level then says nothing about the
    sound's loudness in the room, only its shape; the timing is untouched
    (no samples added or removed)."""
    stem = os.path.splitext(os.path.basename(path))[0]
    flat = os.path.join(into, stem + "_air.wav")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", path, "-ac", "1", "-ar", "48000", "-af",
        f"highpass=f={ACOUSTIC_HIGHPASS_HZ},volume=enable='lt(t,{ACOUSTIC_MUTE_S})':volume=0",
        "-c:a", "pcm_s16le", flat])
    top = peak(flat)
    if top == 0:
        return flat
    out = os.path.join(into, stem + "_air_scaled.wav")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", flat, "-af", f"volume={ACOUSTIC_PEAK / top:.6f}",
        "-c:a", "pcm_s16le", out])
    return out


def measure(sent_path, heard_path, out_path, speech=False, acoustic=False):
    """`speech` is recorded in the result; the bands do the same work with
    or without it. `acoustic`: the heard recording was made through the
    air (acoustic_wav)."""
    if acoustic and speech:
        raise RuntimeError("acoustic with speech: speech can read as a beep (self_check)")
    t_sent, t_heard = start_time(sent_path), start_time(heard_path)
    # A stamp that is not a wall-clock time means the instrument is broken.
    for path, t in ((sent_path, t_sent), (heard_path, t_heard)):
        if t < 1e9:
            raise RuntimeError(f"{os.path.basename(path)} starts at {t}: no wall-clock stamp")
    lost_sent, lost_heard = lag(sent_path), lag(heard_path)
    with scratch(heard_path) as air:
        if acoustic:
            heard_path = acoustic_wav(heard_path, air)
        return _measure(sent_path, heard_path, out_path, speech, acoustic, t_sent, t_heard,
                        lost_sent, lost_heard)


def _measure(sent_path, heard_path, out_path, speech, acoustic, t_sent, t_heard, lost_sent, lost_heard):
    with scratch(heard_path) as tmp:
        heard_peak = peak(to_wav(heard_path, tmp))
    sent_on, sent_peaks = coded(sent_path, t_sent, lost=lost_sent)
    want = [c % len(CODE_TONES) for c in range(len(sent_on))]
    if [c for _, c in sent_on] != want:
        # What went into the microphone must read back as the track made.
        raise RuntimeError(f"{os.path.basename(sent_path)}: codes {[c for _, c in sent_on]}: "
                           "not a coded click track")
    heard_on, _ = ([], None) if heard_peak < SILENT_PEAK else coded(
        # Through the air a beep's level is the room's, not the sender's: the
        # bar is a fraction of the heard recording's own loudest band.
        heard_path, t_heard, None if acoustic else sent_peaks, acoustic, lost_heard)
    pairs = pair(sent_on, heard_on)
    with open(out_path, "w") as f:
        for s, d in pairs:
            f.write(json.dumps({"sent": round(s, 4), "delay_ms": None if d is None else round(d * 1000)}) + "\n")
            f.flush()
    delays = sorted(d * 1000 for _, d in pairs if d is not None)
    return {"sent_start": round(t_sent, 4), "heard_start": round(t_heard, 4),
            "clicks_sent": len(sent_on), "clicks_heard": len(delays),
            "speech": speech, "acoustic": acoustic, "heard_peak": heard_peak, "heard_beeps": len(heard_on),
            "heard_unpaired": len(heard_on) - len(delays),
            "delay_median_ms": round(statistics.median(delays)) if delays else None,
            "delay_min_ms": round(delays[0]) if delays else None,
            "delay_max_ms": round(delays[-1]) if delays else None}


def self_check(d, speech=False):
    """Known conditions: a 0.300 s delay and 3 of 9 clicks removed; the same
    at 10.300 s, which single clicks paired within 3 s read as 300 ms
    (calls23a); with speech, the same on the speech track, and a heard copy
    with every click removed must read no clicks heard, never speech taken
    for one."""
    os.makedirs(d, exist_ok=True)
    track = os.path.join(d, "track.wav")
    call_track(track, 9, speech)
    sent = os.path.join(d, "sent.mkv")
    heard = os.path.join(d, "heard.mkv")
    # The same recording twice, logged as starting at T and T + 0.300 s with
    # T a wall-clock time, as ffmpeg's ashowinfo lists packets: 480 samples
    # each, every one arriving 2-40 ms late except one 2 ms late, so the
    # start must come out exactly 2 ms after T (and after T + 0.3).
    t = 1_800_000_000
    def logged(path, start, gap_after_s=None, gap_s=0.0):
        with open(os.path.splitext(path)[0] + "_record.log", "w") as f:
            for k in range(9000):
                late = 0.002 if k == 4000 else 0.002 + 0.038 * ((k * 7919) % 97) / 96 + 0.001
                if gap_after_s is not None and k * 0.01 >= gap_after_s:
                    late += gap_s
                pts = round((start + (k + 1) * 0.01 - 0.01 + late) * 48000)
                f.write(f"[Parsed_ashowinfo_0 @ 0x5] n:{k} pts:{pts} pts_time:1.8e+09 fmt:s16 "
                        f"channels:2 chlayout:stereo rate:48000 nb_samples:480 checksum:0\n")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", track, sent])
    logged(sent, t)
    # The heard copy: clicks 3, 6, 9 (at 25, 55, 85 s) silenced; click 2
    # (15 s, 1100 Hz) at 0.35 of its level with a 2000 Hz tone at 0.28 on
    # top of it, as the codec left a weak beep and its leak into another
    # band (calls26: real beeps came through at 0.36-0.46 of the sent level
    # and their neighbours at 0.25-0.37, at the same instant); with speech, a
    # 1500 Hz beep (click 3's pitch) inside the speech at 28 s, as the codec
    # made beeps out of speech (calls26: 88 onsets in all, paired with a
    # click 27.9 s and 48 s after it was sent).
    edited = os.path.join(d, "heard.wav")
    with wave.open(track) as w:
        a = array("h", w.readframes(w.getnframes()))
    rate, n = 48000, int(BEEP_S * 48000)
    for k in (3, 6, 9):
        a[int((10 * k - 5 - 0.1) * rate):int((10 * k - 5 + 0.2) * rate)] = array("h", bytes(2 * int(0.3 * rate)))
    tone = lambda f, i, g: int(g * 0.8 * 32767 * math.sin(2 * math.pi * f * i / rate))
    for i in range(n):
        a[15 * rate + i] = tone(CODE_TONES[1], i, 0.35) + tone(CODE_TONES[3], i, 0.28)
        if speech:
            a[28 * rate + i] = tone(CODE_TONES[2], i, 1.0)
    with wave.open(edited, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(a.tobytes())
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", edited, heard])
    logged(heard, t + 0.3)
    starts_ok = (abs(start_time(sent) - (t + 0.002)) < 1e-4
                 and abs(start_time(heard) - (t + 0.302)) < 1e-4)
    got = measure(sent, heard, os.path.join(d, "pairs.jsonl"), speech)
    want = {"clicks_sent": 9, "clicks_heard": 6, "delay_median_ms": 300, "heard_unpaired": 0}
    # Click 2, at 0.35, crosses the bar later on its rise than a full beep:
    # 1 ms (301) when this was written; every full beep reads exactly.
    def exact(path, ms):
        d = [json.loads(l)["delay_ms"] for l in open(path)]
        return all(x == ms for i, x in enumerate(d) if i != 1 and x is not None) and abs(d[1] - ms) <= 2
    ok = (starts_ok and all(got[k] == v for k, v in want.items())
          and exact(os.path.join(d, "pairs.jsonl"), 300))
    late = os.path.join(d, "late.mkv")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", heard, "-c", "copy", late])
    logged(late, t + 10.3)
    got["late"] = measure(sent, late, os.path.join(d, "pairs_late.jsonl"), speech)
    # Every click heard 10.3 s late, less the three removed (3, 6, 9).
    ok = (ok and got["late"]["clicks_heard"] == 6 and got["late"]["heard_unpaired"] == 0
          and exact(os.path.join(d, "pairs_late.jsonl"), 10300))
    # Samples lost: the heard copy with 0.3 s of sound cut out at 48 s (after
    # the one packet only 2 ms late, so the start still reads), its
    # packets after the cut arriving 0.3 s later than their place in the
    # file, as a recording that dropped samples (pxvd2 P3-blocked, lag).
    # Every click after the cut must still read 300 ms, not 0.
    with wave.open(edited) as w:
        b = array("h", w.readframes(w.getnframes()))
    del b[48 * rate:int(48.3 * rate)]
    dropped_wav, dropped = os.path.join(d, "dropped.wav"), os.path.join(d, "dropped.mkv")
    with wave.open(dropped_wav, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b.tobytes())
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", dropped_wav, dropped])
    logged(dropped, t + 0.3, 48.0, 0.3)
    got["dropped"] = measure(sent, dropped, os.path.join(d, "pairs_dropped.jsonl"), speech)
    ok = (ok and got["dropped"]["clicks_heard"] == 6 and got["dropped"]["heard_unpaired"] == 0
          and exact(os.path.join(d, "pairs_dropped.jsonl"), 300))
    # A stray: the heard copy with a beep of lost click 3's tone (1500 Hz) at
    # 37 s, after click 4 was heard (35.3 s), as a room tone or a late copy
    # (pxvd2 P3-blocked). Click 3 must stay lost and click 4 read 300 ms;
    # first-match pairing gave click 3 12 s and lost click 4.
    # Without speech only: inside the speech track the quiet rule hides it.
    if not speech:
        with wave.open(edited) as w:
            c = array("h", w.readframes(w.getnframes()))
        for i in range(n):
            c[37 * rate + i] = tone(CODE_TONES[2], i, 1.0)
        stray_wav, stray = os.path.join(d, "stray.wav"), os.path.join(d, "stray.mkv")
        with wave.open(stray_wav, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(rate)
            w.writeframes(c.tobytes())
        sh(["ffmpeg", "-y", "-loglevel", "error", "-i", stray_wav, stray])
        logged(stray, t + 0.3)
        got["stray"] = measure(sent, stray, os.path.join(d, "pairs_stray.jsonl"), speech)
        stray_d = [json.loads(l)["delay_ms"] for l in open(os.path.join(d, "pairs_stray.jsonl"))]
        ok = (ok and got["stray"]["clicks_heard"] == 6 and got["stray"]["heard_unpaired"] == 1
              and stray_d[2] is None and exact(os.path.join(d, "pairs_stray.jsonl"), 300))
    # Four clicks: no 2700 or 3600 Hz beep is sent, so those bands hold only
    # the leak of the others (calls27a, five clicks: the 3600 Hz band's own
    # peak was the 2700 Hz beep's leak, read as a beep of its own, and the
    # sent codes came out 0 1 2 3 5 4).
    short = os.path.join(d, "short.wav")
    call_track(short, 4, speech)
    short_sent, short_heard = os.path.join(d, "short_sent.mkv"), os.path.join(d, "short_heard.mkv")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", short, short_sent])
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", short, short_heard])
    logged(short_sent, t)
    logged(short_heard, t + 0.3)
    try:
        got["short"] = measure(short_sent, short_heard, os.path.join(d, "pairs_short.jsonl"), speech)
    except RuntimeError as e:
        got["short"] = {"error": str(e)}
    ok = (ok and got["short"].get("clicks_heard") == 4 and got["short"]["heard_unpaired"] == 0
          and got["short"]["delay_min_ms"] == got["short"]["delay_max_ms"] == 300)
    if speech:
        every = "+".join(f"between(t,{10 * k - 5 - 0.1},{10 * k - 5 + 0.2})" for k in range(1, 10))
        none = os.path.join(d, "none.mkv")
        sh(["ffmpeg", "-y", "-loglevel", "error", "-i", track, "-af",
            f"volume=enable='{every}':volume=0", none])
        logged(none, t + 0.3)
        got["all_clicks_removed"] = measure(sent, none, os.path.join(d, "pairs_none.jsonl"), True)
        ok = ok and got["all_clicks_removed"]["clicks_heard"] == 0
    if speech:
        # Through the air the quiet is looked for in the beep's band only, so
        # a beep made of speech (this check's 1500 Hz beep at 28 s) reads as
        # a click (2026-12-06: paired 3,299 ms late); measure refuses it.
        print(json.dumps({"self_check": "pass" if ok else "FAIL", "got": got, "want": want}), flush=True)
        return ok
    # Through the air (acoustic): the heard copy as the laptop's microphone
    # gave it: on an offset of +7,038 with noise of standard deviation ~330
    # (pxvo1), opening on a full-scale pop, with a room sound after each
    # click (pxvo2), at 7% of its level. Real beeps stood 14-38 times their
    # band's noise floor in pxvo1 and 15-40 in pxvo2; 7% puts a full beep
    # at about 14. At 4% (until 2026-12-07) a full beep stood exactly at the
    # 8-times bar, and adding the room sounds moved the floor enough to lose
    # click 4 (2,485 against a bar of 2,488). It must read as the clean
    # copy does.
    with wave.open(edited) as w:
        clean = array("h", w.readframes(w.getnframes()))
    seed, room = 12345, array("h")
    for i, x in enumerate(clean):
        seed = (seed * 1103515245 + 12345) % 2**31
        noise = sum(((seed >> k) & 0xFF) for k in (0, 8, 16)) - 3 * 127.5
        v = 32767 if i < 240 else round(0.07 * x + 7038 + 2.6 * noise)
        # A room sound (pxvo2): a 30 ms broadband burst ten times a beep's peak
        # (in a tone's band it then stands about as high as a beep),
        # 3 s after each click, in quiet; a tone rule that reads it as a
        # beep shows it unpaired or pairs it.
        if any(0 <= i - round((10 * k - 5 + 3) * rate) < round(BEEP_S * rate) for k in range(1, 10)):
            v += round(0.7 * 26210 * (noise / 383))
        room.append(max(-32768, min(32767, v)))
    air_wav = os.path.join(d, "air.wav")
    with wave.open(air_wav, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(room.tobytes())
    air = os.path.join(d, "air.mkv")
    sh(["ffmpeg", "-y", "-loglevel", "error", "-i", air_wav, air])
    logged(air, t + 0.3)
    got["acoustic"] = measure(sent, air, os.path.join(d, "pairs_air.jsonl"), speech, acoustic=True)
    # Every full beep read at exactly 300 ms, none invented. Click 2, the weak
    # beep (0.35 of full, its leak at 0.28), sits at the room's noise level
    # through the air: lost without speech, read with it (2026-12-06; the
    # speech sets the scaling). Through the air a weak beep may count as
    # lost, so acoustic loss counts are not in-phone ones.
    air_d = [json.loads(l)["delay_ms"] for l in open(os.path.join(d, "pairs_air.jsonl"))]
    ok = (ok and got["acoustic"]["heard_unpaired"] == 0
          # the bar sits lower on a beep's rise than the sent side's: 302-306
          # when this was written; Gate 1's clap test held to ~10 ms.
          and all(air_d[i] is not None and abs(air_d[i] - 300) <= 10 for i in (0, 3, 4, 6, 7))
          and all(air_d[i] is None for i in (2, 5, 8))
          and (air_d[1] is None or abs(air_d[1] - 300) <= 10))
    print(json.dumps({"self_check": "pass" if ok else "FAIL", "got": got, "want": want}), flush=True)
    return ok


if __name__ == "__main__":
    if sys.argv[1:2] == ["--self-check"]:
        sys.exit(0 if self_check(sys.argv[2]) else 1)
    if sys.argv[1:2] == ["--self-check-speech"]:
        sys.exit(0 if self_check(sys.argv[2], speech=True) else 1)
    if sys.argv[1:2] == ["--acoustic"]:
        print(json.dumps(measure(*sys.argv[2:5], acoustic=True)), flush=True)
        sys.exit(0)
    print(json.dumps(measure(*sys.argv[1:4])), flush=True)
