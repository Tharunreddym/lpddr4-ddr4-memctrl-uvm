#!/usr/bin/env python3
"""Parse and elaborate the full UVM testbench with slang (pip install pyslang).

This is a compile check only. It catches syntax, type and elaboration errors in the
RTL, SVA, interfaces and every UVM class, without a commercial simulator.

usage: scripts/elab_uvm.py <path to uvm-core/src>
"""
import os
import sys
from pyslang.driver import Driver

uvm_src = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("UVM_SRC", "uvm-core/src")
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)

files = [l.strip() for l in open("rtl/rtl.f") if l.strip()]
files += [
    "tb/model/dram_model.sv",
    "tb/sva/dram_protocol_checker.sv",
    "tb/sva/memctrl_bind.sv",
    f"{uvm_src}/uvm_pkg.sv",
    "tb/uvm/if/axi_if.sv",
    "tb/uvm/if/lp_if.sv",
    "tb/uvm/if/dram_if.sv",
    "tb/uvm/memctrl_uvm_pkg.sv",
    "tb/uvm/tb_top.sv",
]
args = (f"slang -I{uvm_src} -Itb/common -Itb/uvm -DMEMCTRL_UVM --top tb_top "
        f"--timescale 1ns/1ps -Wno-unknown-escape-code " + " ".join(files))

d = Driver()
d.addStandardArgs()
if not (d.parseCommandLine(args) and d.processOptions() and d.parseAllSources()):
    sys.exit("slang: failed to parse sources")
comp = d.createCompilation()
d.reportCompilation(comp, True)
errors = [x for x in comp.getAllDiagnostics() if x.isError()]
print(f"elaboration errors: {len(errors)}")
sys.exit(1 if errors else 0)
