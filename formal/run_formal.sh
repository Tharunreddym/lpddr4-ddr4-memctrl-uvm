#!/usr/bin/env bash
# Formal flow: sv2v -> yosys -> SymbiYosys.
#   ./run_formal.sh                 bmc, cover and prove on the clean design
#   ./run_formal.sh bmc             one task
#   BUG=2 ./run_formal.sh bmc       negative control with an injected bug (must FAIL)
# Needs sv2v, yosys (with abc), sby and z3 on PATH.
set -euo pipefail
cd "$(dirname "$0")"
BUG=${BUG:-0}
TASKS=${*:-bmc cover prove}
mkdir -p build
sv2v -DSYNTHESIS -DMEMCTRL_FORMAL -DBUG_ID=$BUG -E Assert \
     $(sed 's|^|../|' ../rtl/rtl.f) memctrl_formal_top.sv |
  sed -E '/posedge|negedge/! s/always @\(.*\) begin/always @(*) begin/' > memctrl_formal.v
# sv2v writes always_comb sensitivity lists with part selects that yosys rejects; @(*) is equivalent.
for t in $TASKS; do
  sby -f -d "build/${t}_bug${BUG}" memctrl.sby "$t" >/dev/null 2>&1 || true
  st=$(cat "build/${t}_bug${BUG}/status" 2>/dev/null || echo ERROR)
  # name the failing assertion: sv2v keeps each label as "begin : <label>" just above the assert
  ln=$(grep -m1 "Assert failed in" "build/${t}_bug${BUG}/logfile.txt" | grep -oE "memctrl_formal.v:[0-9]+" | head -1 | grep -oE "[0-9]+$" || true)
  lbl=""
  if [ -n "$ln" ] && [ "${st%% *}" = "FAIL" ]; then
    lbl=$(head -n "$ln" memctrl_formal.v | grep -oE "begin : a_[a-z0-9_]+" | tail -1 | sed 's/begin : //') || true
  fi
  echo "$t bug=$BUG: $st ${lbl:+(failed $lbl)}"
done
