#!/bin/bash
# build.sh <rtl dir> <out dir>
set -e
RTL=$1; OUT=$2
verilator --cc --exe --build -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-lint -Wno-style \
  --top-module vision_tracker -Mdir $OUT \
  $RTL/vision_tracker.v $RTL/vision_regs.v $RTL/ball_detect.v $RTL/ball_track.v \
  $( [ -f $RTL/track_log.v ] && echo $RTL/track_log.v ) \
  $(dirname $0)/harness.cpp -o harness > $OUT.buildlog 2>&1 || { tail -30 $OUT.buildlog; exit 1; }
echo built $OUT/harness
