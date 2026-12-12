# =============================================================================
# axi2apb standalone testbench (VCS)
#   make sim       one seed (SEED, NTXN, PCLKDIV)
#   make regress   SEEDS x PCLKDIV {1,2,3,5}
#   make cov       coverage report (HTML) in work/urgReport
# Requires: source flow/lib/env.sh
# =============================================================================
ROOT    := $(abspath ../../..)
BUS     := $(ROOT)/bus
WORK    := work
SEED    ?= 1
NTXN    ?= 4000
PCLKDIV ?= 1
SEEDS   ?= 1 2 3 4 5 6 7 8

VCS     := vcs -full64 -sverilog -timescale=1ns/1ps -assert svaext -lca \
           -cm line+cond+fsm+tgl+branch+assert -cm_dir $(WORK)/cov.vdb \
           -cm_hier cm_hier.cfg +lint=TFIPC-L -j12 -l $(WORK)/build.compile.log

SRCS    := $(BUS)/axi_xbar/dv/bfm/axi_tb_pkg.sv \
           $(BUS)/axi_xbar/dv/bfm/bus_sb_pkg.sv \
           $(BUS)/axi_xbar/dv/bfm/axi_master_bfm.sv \
           $(BUS)/axi2apb/dv/apb_mem_slave.sv \
           $(BUS)/axi_xbar/sva/axi4_checker.sv \
           $(BUS)/axi2apb/sva/apb4_checker.sv \
           $(BUS)/axi2apb/rtl/axi2apb.v \
           $(BUS)/axi2apb/dv/tb_axi2apb.sv

.PHONY: sim build regress cov clean

$(WORK):
	mkdir -p $(WORK)

build: | $(WORK)
	$(VCS) -top tb_axi2apb -o $(WORK)/simv $(SRCS)

sim: build
	$(WORK)/simv +ntb_random_seed=$(SEED) +NTXN=$(NTXN) +PCLKDIV=$(PCLKDIV) \
	  -cm line+cond+fsm+tgl+branch+assert -cm_name s$(SEED)_d$(PCLKDIV) \
	  -l $(WORK)/s$(SEED)_d$(PCLKDIV).log

regress: build
	@for s in $(SEEDS); do \
	  for d in 1 2 3 5; do \
	    $(WORK)/simv +ntb_random_seed=$$s +NTXN=$(NTXN) +PCLKDIV=$$d \
	      -cm line+cond+fsm+tgl+branch+assert -cm_name s$${s}_d$$d \
	      -l $(WORK)/s$${s}_d$$d.log > /dev/null & \
	  done; \
	  wait; \
	done
	@grep -H -E "TEST (PASSED|FAILED)" $(WORK)/s*_d*.log | sort

cov:
	urg -full64 -dir $(WORK)/cov.vdb -report $(WORK)/urgReport -format both -log $(WORK)/urg.log

clean:
	rm -rf $(WORK) csrc ucli.key vc_hdrs.h
