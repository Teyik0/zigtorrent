#!/bin/bash
w=$1; end=$2; out=$3; ns=w$w
ip netns add $ns; ip netns exec $ns ip link set lo up
i=0
while [ $(date +%s) -lt $end ]; do
  if [ $(( (i + w) % 2 )) = 0 ]; then order="head fixed"; else order="fixed head"; fi
  for v in $order; do
    cap=$out/$v-$w-$i.pcap; log=$out/$v-$w-$i.log
    ip netns exec $ns tcpdump -i lo --immediate-mode -U -B 8192 -s 96 -w $cap udp or icmp 2>$cap.err & 
    sleep 0.3
    ( cd $ROOT/$v && ip netns exec $ns sudo -u runner env PATH="$PATH" HOME=/home/runner timeout 120 ./loop-test ) >$log 2>&1
    code=$?
    sleep 0.2
    pkill -INT -f "$cap" ; wait
    echo "$v $w $i $code" >> $out/results-$w.txt
    echo "$v $code $(grep -ao "mux queue_full=.*" $log | tr "\n" ";")" >> $out/queues-$w.txt
    if [ $code = 0 ]; then
      python3 $ROOT/loop/pcap.py $cap --summary 2>&1 | sed "s/^/$v /" >> $out/green-shapes.txt
      rm -f $cap $cap.err $log
    fi
  done
  i=$((i+1))
done
