#!/bin/bash
# usage: temporary/freeze.sh REF   (Linux, from the repository root, full history)
set +e
T=/tmp/freeze; mkdir -p $T/source; export T SOURCE=$T/source STACKS=1
for i in 0 1 2 3 4 5; do head -c 16777216 /dev/urandom > $SOURCE/f$i; done
for name in published checked; do
  case $name in published) sha=v0.1.4;; checked) sha=$1;; esac
  git worktree add -q --detach $T/$name $sha || exit 1
  (cd $T/$name && ZIG_LOCAL_CACHE_DIR=$T/cache-$name zig build node-addon -Doptimize=ReleaseSafe && cp zig-out/lib/zigtorrent.node $T/$name.node && cd sdk && bun install --frozen-lockfile > /dev/null 2>&1) || { echo "BUILD FAILED $name"; exit 1; }
done
n=0
one() {
  n=$((n + 1)); at=$T/seed-$n-; pids=
  export LABEL=$1 VERSION=$2 DYNAMIC=1 PEER=$3 SEEDS=2 ADDON=$T/$1.node SDK=$T/$1/sdk/src/index.ts SEEDS_AT=$at DIR=$T/out-$n
  mkdir -p $DIR
  for i in 0 1; do SEED=$at$i bun temporary/start.ts & pids="$pids $!"; done
  ACTION=$4 timeout 200 bun temporary/stuck.ts 2>&1 | tail -60
  kill -9 $pids 2>/dev/null; rm -rf $DIR
}
( for version in hybrid v2; do
  one published $version raw pause
  for r in 1 2 3 4 5; do one checked $version raw pause; done
  for action in remove close; do one checked $version raw $action; done
  for r in 1 2 3; do one checked $version libtorrent pause; done
done ) 2>&1 | grep --line-buffered -v "Killed\|Terminated" | tee $T/log
bash temporary/verdict.sh $T/log
