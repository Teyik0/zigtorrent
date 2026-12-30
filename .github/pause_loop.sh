# pause_loop.sh <copies> : runs every version with this many processes at once
copies=$1; pass=$2
for name in fixed; do
  for runtime in node bun; do
    echo "== $name $runtime pass $pass, $copies at once"
    addon="$(cd ../$name && pwd -W)/zig-out/lib/zigtorrent.node"
    for i in $(seq $copies); do
      (cd ../$name; timeout 420 $runtime sdk/tests/large_piece_network.ts $runtime --addon=$addon > ../loop$i.txt 2>&1; echo "exit $?" >> ../loop$i.txt) &
    done
    wait
    for i in $(seq $copies); do grep -a "LOOP\|exit [1-9]" ../loop$i.txt || true; grep -qa "LOOP done" ../loop$i.txt || tail -20 ../loop$i.txt; done
  done
done
