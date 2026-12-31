#!/usr/bin/env bash
set +e +o pipefail
rounds=$1; parallel=$2; burners=$3
root=$PWD
unset ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
declare -A binary
for variant in old new; do
  cd "$root/$variant"
  zig build test-integration-build --summary failures || { echo "RESULT $variant build failed"; exit 1; }
  for candidate in $(ls -t .zig-cache/o/*/test .zig-cache/o/*/test.exe 2>/dev/null); do
    if LC_ALL=C grep -aq "IPv6 listener and tracker preserve" "$candidate"; then binary[$variant]=$candidate; break; fi
  done
  [ -n "${binary[$variant]}" ] || { echo "RESULT $variant no binary"; exit 1; }
  echo "$variant $(git rev-parse HEAD) ${binary[$variant]}"
done
mkdir -p "$root/logs"
for _ in $(seq "$burners"); do (while :; do :; done) & done
one() { cd "$root/$1"; "./$2" > "$root/logs/$1-$3-$4.log" 2>&1; echo "exit $?" >> "$root/logs/$1-$3-$4.log"; }
for round in $(seq "$rounds"); do
  for variant in old new; do
    jobs=()
    for slot in $(seq "$parallel"); do one "$variant" "${binary[$variant]}" "$round" "$slot" & jobs+=($!); done
    wait "${jobs[@]}"
  done
done
cd "$root/logs"
for variant in old new; do
  total=$(ls $variant-*.log | wc -l)
  clean=$(grep -l '^exit 0' $variant-*.log | wc -l)
  for name in "started periodic uploaded" "IPv6 listener and tracker" "lost started response"; do
    ok=$(grep -aE "$name.*OK" $variant-*.log | wc -l)
    echo "RESULT $variant | $name | ok $ok of $total"
  done
  echo "RESULT $variant | runs with exit 0: $clean of $total"
  echo "RESULT $variant | expected 107, found 16: $(grep -al 'expected 107, found 16' $variant-*.log | wc -l)"
  grep -ahE 'FAIL|expected |error: ' $variant-*.log | sed -E 's/0x[0-9a-f]+//g' | sort | uniq -c | sort -rn | head -12
done
for file in $(grep -L '^exit 0' new-*.log | head -3) $(grep -L '^exit 0' old-*.log | head -2); do echo "=== $file"; head -c 5000 "$file"; done
kill $(jobs -p) 2>/dev/null
exit 0
