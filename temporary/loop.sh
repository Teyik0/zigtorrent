set +e +o pipefail
unset ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
root="$PWD"
build() {
  cd "$root/$1" && git checkout -q . || exit 1
  for edit in $4; do python "$root/temporary/edit.py" $edit || { echo "RESULT $1 $4 edit failed"; return 1; }; done
  rm -rf .zig-cache
  zig build test-unit --summary all -Dunit-filter="$2" > build.log 2>&1
  code=$?
  echo "BUILD $1 [$4] exit $code $(grep -a 'Build Summary' build.log)"
  grep -aE "FAIL|failed:$|SEED|expected|swarm.zig:88|stream.zig:2[01]..:" build.log | cut -c1-220 | head -12
  binary=""
  for candidate in $(ls -t .zig-cache/o/*/test.exe); do
    LC_ALL=C grep -aq "$3" "$candidate" && binary=$candidate && break
  done
  [ -n "$binary" ] && cp "$binary" "$root/$5.exe"
}
loop() {
  name="$1"; text="$2"; rounds="$3"; load="$4"; burn="$5"
  cd "$root"; [ -f "$name.exe" ] || { echo "RESULT $name no binary"; return; }
  burners=""
  for n in $(seq $burn); do (while :; do :; done) & burners="$burners $!"; done
  passed=0; failed=0; listed=0
  for round in $(seq $((rounds / load))); do
    pids=""
    for lane in $(seq $load); do
      "./$name.exe" --seed="$((round * 100 + lane))" > "lane$lane.log" 2>&1 & pids="$pids $!"
    done
    lane=0
    for pid in $pids; do
      lane=$((lane + 1)); wait $pid; code=$?
      grep -aq "$text" "lane$lane.log" && listed=$((listed + 1))
      if [ $code = 0 ]; then passed=$((passed + 1)); else
        failed=$((failed + 1)); echo "=== red $name round $round"
        [ $failed -le 4 ] && grep -aE "FAIL|^SEED|FIN [0-9]+ ack|stream.zig:2[01]..:|swarm_test.zig:[0-9]+:" "lane$lane.log" | cut -c1-200 | tail -12
      fi
    done
  done
  [ -n "$burners" ] && kill $burners 2>/dev/null
  echo "RESULT $name: $load at a time, $burn burners: passed $passed, failed $failed, lists the test $listed"
}
