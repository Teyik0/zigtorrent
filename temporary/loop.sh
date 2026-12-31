set +e +o pipefail
unset ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
build() {
  touch "$RUNNER_TEMP/mark"
  zig build test-unit --test-timeout 60s -Dunit-filter="tracker proxied stop" -Dunit-filter="testing io" -Dunit-filter="test relay" -Dunit-filter="UDP proxy fixture" > build.log 2>&1
  grep -a "error:\|tests passed" build.log | cut -c1-220 | head -8
  binary=""
  for candidate in $(find .zig-cache/o -name test -type f -newer "$RUNNER_TEMP/mark"); do
    LC_ALL=C grep -aq "300 torrents behind a silent proxy" "$candidate" && binary=$candidate
  done
  cp "$binary" "$RUNNER_TEMP/$1"
}
one() {
  log="$RUNNER_TEMP/$1-$2.log"
  "$RUNNER_TEMP/$1" --seed="$2" > "$log" 2>&1 & pid=$!
  waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 150 ]; do sleep 1; waited=$((waited + 1)); done
  if kill -9 "$pid" 2>/dev/null; then
    echo "ROUND $1 $2 HANG"; LC_ALL=C grep -a "^[0-9]*/[0-9]* " "$log" | tail -1 | cut -c1-150
  else
    wait "$pid"; code=$?
    echo "ROUND $1 $2 exit $code in $waited s"
    [ "$code" = 0 ] || LC_ALL=C grep -a "FAIL\|expected\|error" "$log" | head -5
  fi
}
git checkout -q "$RED"; echo "== red $RED"; build red
git checkout -q "$GREEN"; echo "== green $GREEN"; build green
for round in 1 2 3; do one red $round; done
for round in $(seq 1 2 50); do one green $round & one green $((round + 1)) & wait; done > "$RUNNER_TEMP/green.txt" 2>&1
grep -v Killed "$RUNNER_TEMP/green.txt"
echo "RESULT green rounds $(grep -c '^ROUND' "$RUNNER_TEMP/green.txt") ok $(grep -c 'exit 0' "$RUNNER_TEMP/green.txt") hangs $(grep -c HANG "$RUNNER_TEMP/green.txt")"
exit 0
