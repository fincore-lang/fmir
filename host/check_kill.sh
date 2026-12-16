#!/usr/bin/env bash
# Kills a process that publishes snapshots without a pause (SIGKILL) and checks that the
# store always holds one complete version. Also: restart and export keep all identities.
#   bash host/check_kill.sh [path/to/fmir-store] [rounds]
set -euo pipefail
bin=$(realpath "${1:-bin/fmir-store}")
rounds=${2:-40}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat >"$d/a.hmir" <<'T'
func @user(%0: u8, %1: u8) -> u8 {
  %2: u8 = call @min(%0, %1)
  ret %2
}

func @min(%0: u8, %1: u8) -> u8 {
  %2: bool = ult %0, %1
  %3: u8 = if %2 {
    yield %0
  } else {
    yield %1
  }
  ret %3
}
T
sed 's/ult %0, %1/ule %0, %1/' "$d/a.hmir" >"$d/b.hmir"
"$bin" put "$d/s.db" main "$d/a.hmir"; "$bin" ids "$d/s.db" main >"$d/a.ids"
"$bin" put "$d/s.db" main "$d/b.hmir"; "$bin" ids "$d/s.db" main >"$d/b.ids"
[ "$(cut -d' ' -f1,2 "$d/a.ids")" = "$(cut -d' ' -f1,2 "$d/b.ids")" ] || { echo "FAIL: the specs must be equal"; exit 1; }
! cmp -s "$d/a.ids" "$d/b.ids" || { echo "FAIL: the instances must differ"; exit 1; }
hot=0
for i in $(seq "$rounds"); do
  "$bin" swap "$d/s.db" main "$d/a.hmir" "$d/b.hmir" &
  pid=$!
  sleep "0.0$((RANDOM % 60 + 10))"
  kill -9 "$pid"
  wait "$pid" 2>/dev/null || true
  [ ! -s "$d/s.db-journal" ] || hot=$((hot + 1)) # killed inside a transaction
  "$bin" text "$d/s.db" main >"$d/now.hmir" || { echo "FAIL: round $i: the store is not readable"; exit 1; }
  cmp -s "$d/now.hmir" "$d/a.hmir" || cmp -s "$d/now.hmir" "$d/b.hmir" || { echo "FAIL: round $i: mixed version"; exit 1; }
done
"$bin" ids "$d/s.db" main >"$d/1.ids"
"$bin" copy "$d/s.db" main "$d/new.db"
"$bin" ids "$d/new.db" main | cmp - "$d/1.ids" || { echo "FAIL: the export changed an identity"; exit 1; }
echo "PASS kill test: $rounds kills, $hot inside a transaction"
