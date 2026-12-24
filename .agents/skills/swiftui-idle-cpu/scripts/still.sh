#!/bin/bash
# CPU of a page nobody touches, with a picture before and after the measurement.
#   still.sh [options] sim <udid> <bundle id> [launch arguments]   launches the app on a booted simulator
#   still.sh [options] pid <pid>                                   a Mac app that is already running
# -w seconds to settle (16)   -t seconds to measure (10)   -o path and name for the files (./still)   -s also write a sample
here="$(cd "$(dirname "$0")" && pwd)"; warm=16 secs=10 out=./still sample=
while getopts w:t:o:s f; do case $f in w) warm=$OPTARG;; t) secs=$OPTARG;; o) out=$OPTARG;; s) sample=1;; *) exit 64;; esac; done
shift $((OPTIND-1)); mode=$1; shift
mkdir -p "$(dirname "$out")"
case $mode in
sim)
  udid=$1 bundle=$2; shift 2
  p=$(xcrun simctl launch --terminate-running-process "$udid" "$bundle" "$@" | awk '{print $NF}')
  shot() { xcrun simctl io "$udid" screenshot "$1" >/dev/null 2>&1 || echo "warning: no picture $1"; };;
pid)
  p=$1
  window=$(swift "$here/window.swift" "$p") || exit 1
  shot() { screencapture -o -x -l "$window" "$1" || echo "warning: no picture $1"; };;
*) sed -n '2,5p' "$0"; exit 64;;
esac
[[ $p =~ ^[0-9]+$ ]] && kill -0 "$p" || { echo "the app is not running"; exit 1; }
cpu() { ps -o cputime= -p "$p" | awk -F: '{t=0; for (i=1;i<=NF;i++) t=t*60+$i; print t}'; }
now() { perl -MTime::HiRes=time -e 'print time'; }
sleep "$warm"; shot "$out-1.png"; sleep 1
a=$(cpu); s=$(now); sleep "$secs"; b=$(cpu); e=$(now)
[ -n "$a" ] && [ -n "$b" ] || { echo "the app quit during the measurement"; exit 1; }
shot "$out-2.png"
memory=$(footprint -p "$p" 2>/dev/null | grep -m1 -oE 'Footprint: [0-9.]+ [KMG]B')
awk -v a="$a" -v b="$b" -v s="$s" -v e="$e" -v m="$memory" -v o="$out" 'BEGIN {printf "%s: CPU %.1f%% of one core over %.1f s. %s\n", o, (b-a)*100/(e-s), e-s, m}'
cmp -s "$out-1.png" "$out-2.png" && echo "the two pictures are identical: is the decoration moving?"
echo "look at $out-1.png and $out-2.png: is it the right page, in the right state?"
[ -z "$sample" ] || { sample "$p" 3 -file "$out.sample" >/dev/null 2>&1; echo "sample: $out.sample"; }
