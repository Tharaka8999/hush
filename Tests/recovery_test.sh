#!/bin/sh
# Checks that the administrator script restores DNS however Hush stops. A stand-in replaces scutil,
# so nothing on this Mac changes. Usage: Tests/recovery_test.sh <path to a debug Hush binary>
set -u
hush=$1
dir=$(mktemp -d "${TMPDIR:-/tmp}/hush test's.XXXXXX")   # the space and quote test the escaping
trap 'rm -rf "$dir"' EXIT
fake=$(mktemp -d)/scutil
printf '#!/bin/sh\ncat >> "%s"\n' "$fake.log" > "$fake"; chmod +x "$fake"
failed=0

run() { # name, how to stop it
    : > "$fake.log"; touch "$dir/filter-on"
    sleep 30 & app=$!
    "$hush" --print-script "$dir/filter-on" $app | sed "s#/usr/sbin/scutil#$fake#g" > "$dir/script"
    /bin/sh "$dir/script"
    sleep 1.5
    if ! grep -q '^set State:/Network/Service/app.hush.filter/DNS' "$fake.log" || grep -q '^remove' "$fake.log"; then
        echo "FAIL $1: not set, or removed too early"; failed=1
    fi
    watcher=$(pgrep -f "while kill -0 $app " | head -1)
    case $2 in
        flag) rm "$dir/filter-on" ;;
        crash) kill -9 $app ;;
        shutdown) kill -TERM "$watcher" ;;
    esac
    sleep 2.5
    if [ "$(grep -c '^remove State:/Network/Service/app.hush.filter/DNS' "$fake.log")" = 1 ] && ! kill -0 "$watcher" 2>/dev/null
    then echo "PASS $1"; else echo "FAIL $1"; failed=1; fi
    kill $app 2>/dev/null; wait $app 2>/dev/null
}
run "turning off restores DNS" flag
run "a crash restores DNS" crash
run "shutting down restores DNS" shutdown
exit $failed
