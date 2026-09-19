#!/bin/sh
set -eu
# A timestamp from a confirmed application lease, not merely a live PID.
test -s /tmp/block-health
last=$(cat /tmp/block-health)
case "$last" in *[!0-9]*|'') exit 1;; esac
now=$(date +%s)
age=$((now - last))
test "$age" -ge 0 && test "$age" -lt 19
