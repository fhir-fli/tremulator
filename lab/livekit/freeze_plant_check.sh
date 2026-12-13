#!/usr/bin/env bash
# Does freezedetect (calls.py's settings, n=-60dB d=0.5) see a freeze in a
# small (240-320 px) LiveKit picture scaled to Alice's window? Plants a
# 10 s held frame (the frame at 70 s) between 60-70 s and 80-90 s of a call's
# recording and runs the detector on the pieces and the planted clip.
#     bash lab/livekit/freeze_plant_check.sh <call dir> > out.txt
set -euo pipefail
V=$(realpath "$1")/alice_screen.mp4
W=$(mktemp -d /home/grey/.cache/claude-tmp/freeze-plant-XXXX)
cd "$W"
ffmpeg -v error -y -ss 60 -t 10 -i "$V" -an a.mp4
ffmpeg -v error -y -ss 70 -i "$V" -frames:v 1 f.png
ffmpeg -v error -y -ss 80 -t 10 -i "$V" -an c.mp4
r=$(ffprobe -v error -select_streams v -show_entries stream=r_frame_rate -of csv=p=0 a.mp4)
wh=$(ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=s=x:p=0 a.mp4)
ffmpeg -v error -y -loop 1 -framerate "$r" -t 10 -i f.png -vf "scale=$wh,format=yuv420p" b.mp4
printf "file a.mp4\nfile b.mp4\nfile c.mp4\n" > l.txt
ffmpeg -v error -y -f concat -i l.txt -vf format=yuv420p planted.mp4
for f in a.mp4 c.mp4 planted.mp4; do
  echo "== $f (planted: 10-20 s of planted.mp4)"
  ffmpeg -hide_banner -i "$f" -vf freezedetect=n=-60dB:d=0.5 -map 0:v -f null - 2>&1 |
    grep -o "freeze_\(start\|duration\|end\): [0-9.]*" | paste - - -
done
rm -rf "$W"
