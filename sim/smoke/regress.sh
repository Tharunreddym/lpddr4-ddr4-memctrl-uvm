#!/usr/bin/env bash
# Smoke regression: clean design over many seeds, then each injected bug must be caught.
set -u
SEEDS=${SEEDS:-10}
fail=0
make build BUG=0 >/dev/null 2>&1 || { echo "build failed"; exit 1; }
for s in $(seq 1 "$SEEDS"); do
  if ./obj_bug0/Vtb_smoke +seed=$s 2>&1 | grep -q "TEST PASSED"; then
    echo "clean seed $s: PASS"
  else
    echo "clean seed $s: FAIL"; fail=1
  fi
done
for b in 1 2 3 4 5; do
  make build BUG=$b >/dev/null 2>&1 || { echo "build bug $b failed"; exit 1; }
  out=$(./obj_bug$b/Vtb_smoke +seed=1 2>&1)
  if echo "$out" | grep -q "TEST PASSED"; then
    echo "bug $b: NOT DETECTED"; fail=1
  else
    echo "bug $b: detected by $(echo "$out" | grep -o 'in TOP[^:]*' | head -1 | sed 's/in TOP\.//')"
  fi
done
exit $fail
