#!/bin/bash
# usage: temporary/verdict.sh LOG [LABEL] [STARTS]
log=$1; label=${2:-checked}; starts=${3:-20}
lines() { grep -a "^STUCK $label " $log | grep -av "peer socket"; }
moving=$(lines | grep -c "| before .* NOT FROZEN")
finished=$(lines | grep "then FINISHED" | grep -c "files identical true")
bad=$(lines | grep -c " s [0-9.]* FROZEN\|HANGS\|NOT FINISHED\|identical false\|NO DATA\|| ERROR")
control=$(grep -a "^STUCK published .* pause HANGS" $log | awk '{print $3}' | sort -u | wc -l | tr -d ' ')
echo "VERDICT $label: starts not frozen $moving/$starts, finished with identical files $finished/$starts, bad lines $bad; control v0.1.4 blocked in $control/2 formats"
[ $moving = $starts ] && [ $finished = $starts ] && [ $bad = 0 ] && [ $control = 2 ] && { echo "VERDICT pass"; exit 0; }
echo "VERDICT fail"; exit 1
