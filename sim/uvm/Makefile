# UVM regression for commercial simulators.
#
#   make questa TEST=refresh_stress_test SEED=5
#   make vcs    TEST=self_refresh_test
#   make xrun   TEST=full_random_test
#   make regress SIM=questa              run every test with SEEDS seeds
#   make questa TEST=smoke_test BUG=4    negative run with an injected design bug
#   make vcs    TEST=self_refresh_test UPF=1    power aware run (VCS NLP, needs a license)
#
# UVM comes from the simulator install (-uvm / -ntb_opts uvm-1.2 / -uvm).

ROOT  := ../..
TEST  ?= smoke_test
SEED  ?= 1
BUG   ?= 0
SEEDS ?= 3
SIM   ?= questa
UPF   ?= 0

TESTS := smoke_test page_hit_test bank_conflict_test bank_parallel_test turnaround_test \
         refresh_stress_test power_down_test self_refresh_test freq_change_test full_random_test \
         corner_test backpressure_test all_features_test

DEFS  := +define+MEMCTRL_UVM +define+BUG_ID=$(BUG)
INCS  := +incdir+$(ROOT)/tb/common +incdir+$(ROOT)/tb/uvm
FLIST := -f $(ROOT)/sim/uvm/uvm.f
LOG   := logs/$(TEST)_s$(SEED)_b$(BUG).log

logs:
	mkdir -p logs

questa: logs
	vlib work
	mkdir -p cov && vlog -sv -timescale 1ns/1ps $(DEFS) $(INCS) $(FLIST)
	vsim -c -voptargs=+acc tb_top +UVM_TESTNAME=$(TEST) -sv_seed $(SEED) \
	     -coverage -do "coverage save -onexit cov/$(TEST)_s$(SEED).ucdb; run -all; quit -f" | tee $(LOG)

vcs: logs
	vcs -full64 -sverilog -ntb_opts uvm-1.2 -timescale=1ns/1ps $(DEFS) $(INCS) $(FLIST) \
	    -top tb_top -cm line+cond+fsm+tgl+assert $(if $(filter 1,$(UPF)),-upf $(ROOT)/upf/memctrl.upf -power_top memctrl_top,) \
	    -o simv_$(TEST)
	./simv_$(TEST) +UVM_TESTNAME=$(TEST) +ntb_random_seed=$(SEED) -cm line+cond+fsm+tgl+assert \
	    -cm_name $(TEST)_s$(SEED) | tee $(LOG)

xrun: logs
	xrun -sv -uvm -timescale 1ns/1ps $(DEFS) $(INCS) $(FLIST) -top tb_top \
	     +UVM_TESTNAME=$(TEST) -svseed $(SEED) -coverage all | tee $(LOG)

regress: logs
	@for t in $(TESTS); do \
	  for s in $$(seq 1 $(SEEDS)); do \
	    $(MAKE) --no-print-directory $(SIM) TEST=$$t SEED=$$s > /dev/null 2>&1; \
	    if grep -q "TEST PASSED" logs/$${t}_s$${s}_b$(BUG).log; then echo "PASS $$t seed $$s"; \
	    else echo "FAIL $$t seed $$s"; fi; \
	  done; \
	done

clean:
	rm -rf work logs cov simv* csrc *.daidir ucli.key vc_hdrs.h xcelium.d xrun.* *.vcd transcript

.PHONY: questa vcs xrun regress clean
