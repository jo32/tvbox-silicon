#!/bin/bash
# motion.sh <udid> <out.mov> [seconds] [w:h:x:y]: records a booted simulator and prints how much the picture changes, ten
# times a second. Zeros: nothing moves. Needs ffmpeg.
[ $# -ge 2 ] || { sed -n '2,3p' "$0"; exit 64; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is missing"; exit 1; }
udid=$1 out=$2 secs=${3:-6} crop=${4:+crop=$4,}
mkdir -p "$(dirname "$out")"
xcrun simctl io "$udid" recordVideo --codec=h264 --force "$out" >/dev/null 2>&1 & recorder=$!
sleep $((secs+2)); kill -INT $recorder; wait $recorder 2>/dev/null
[ -s "$out" ] || { echo "nothing was recorded"; exit 1; }
changes=$(ffmpeg -v error -i "$out" -vf "${crop}fps=10,tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-" -f null - | sed -n 's/.*YAVG=//p')
echo "$changes" | awk '{printf "%.2f ", $1; if ($1>0.02) n++} END {printf "\n%d of %d steps changed\n", n, NR}'
