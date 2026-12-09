# Verilator smoke regression (free tools)
#   make            build and run the clean design
#   make BUG=3      build and run with an injected bug (checkers should fail)
#   make SEED=7     pick a random seed
ROOT  := ../..
BUG   ?= 0
SEED  ?= 1
OBJ   := obj_bug$(BUG)
SRCS  := $(shell sed 's|^|$(ROOT)/|' $(ROOT)/rtl/rtl.f) \
         $(ROOT)/tb/model/dram_model.sv \
         $(ROOT)/tb/sva/dram_protocol_checker.sv \
         $(ROOT)/tb/sva/memctrl_bind.sv \
         $(ROOT)/tb/smoke/tb_smoke.sv

VFLAGS := --binary --timing --assert -j 0 -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/1ps \
          +incdir+$(ROOT)/tb/common --top-module tb_smoke -DBUG_ID=$(BUG) --Mdir $(OBJ)

all: run

build: $(OBJ)/Vtb_smoke

$(OBJ)/Vtb_smoke: $(SRCS)
	verilator $(VFLAGS) $(SRCS)

run: build
	./$(OBJ)/Vtb_smoke +seed=$(SEED) | tee run_bug$(BUG)_seed$(SEED).log

clean:
	rm -rf obj_bug* *.log

.PHONY: all build run clean
