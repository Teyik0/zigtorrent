#!/bin/bash
w=$1; end=$2; out=$3; i=0; run=""; kind=shared
if [ $((w % 2)) = 0 ]; then
  kind=alone; sudo ip netns add w$w; sudo ip netns exec w$w ip link set lo up
  run="sudo ip netns exec w$w sudo -u runner env PATH=$PATH HOME=$HOME"
fi
while [ $(date +%s) -lt $end ]; do
  for v in head follow; do
    log=$out/$v-$kind-$w-$i.log
    ( cd $ROOT/$v && $run timeout 200 bun sdk/tests/tracker_completed_network.ts bun --addon=$ROOT/$v.node --only=fixed,once ) >$log 2>&1
    code=$?
    echo "$v $kind $w $i $code stray=$(grep -c STRAY $log)" >> $out/results-$w.txt
    [ $code = 0 ] && ! grep -q STRAY $log && rm -f $log
  done
  i=$((i+1))
done
