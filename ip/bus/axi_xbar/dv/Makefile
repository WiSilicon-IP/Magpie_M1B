# =============================================================================
# axi_xbar / bus-system testbench (VCS)
#   make sim            crossbar with 5 memory slaves                (PARITY=0)
#   make sim_apb        crossbar + axi2apb + 8 APB completers        (PARITY=0)
#   make sim_par        system bus with PARITY=2 / APB_PARITY=1 + 31-fault campaign
#   make regress        SEEDS x {xbar, sys PCLKDIV 1/2/3, par PCLKDIV 1/2}
#   make cov            coverage reports (HTML) in work/urgReport_*
# Every build compares the DUT cycle by cycle with the pre-R11 RTL (REF_REV),
# extracted from git and renamed *_ref (HSR-BUS-09).
# Variables: SEED=<n> NTXN=<n> PCLKDIV=<n> REF_REV=<git rev>
# Requires: source flow/lib/env.sh  (VCS_ARCH_OVERRIDE=linux, -full64)
# =============================================================================
ROOT    := $(abspath ../../..)
BUS     := $(ROOT)/bus
WORK    := work
SEED    ?= 1
NTXN    ?= 3000
PCLKDIV ?= 1
SEEDS   ?= 1 2 3 4 5 6 7 8
REF_REV ?= 2b3a2ea
REF     := $(WORK)/ref

VCS      = vcs -full64 -sverilog -timescale=1ns/1ps -assert svaext -lca \
           -cm line+cond+fsm+tgl+branch+assert \
           -cm_hier cm_hier.cfg +lint=TFIPC-L -j12 -l $(WORK)/$@.compile.log +define+REFCMP -debug_access+f
RUN_CM   = -cm line+cond+fsm+tgl+branch+assert

SRCS    := $(BUS)/axi_xbar/dv/bfm/axi_tb_pkg.sv \
           $(BUS)/axi_xbar/dv/bfm/bus_sb_pkg.sv \
           $(BUS)/axi_xbar/dv/bfm/axi_master_bfm.sv \
           $(BUS)/axi_xbar/dv/bfm/axi_mem_slave.sv \
           $(BUS)/axi2apb/dv/apb_mem_slave.sv \
           $(BUS)/axi_xbar/sva/axi4_checker.sv \
           $(BUS)/axi2apb/sva/apb4_checker.sv \
           $(BUS)/axi_xbar/rtl/axi_par_lib.v \
           $(BUS)/axi_xbar/rtl/axi_par_gen.v \
           $(BUS)/axi_xbar/rtl/axi_par_term.v \
           $(BUS)/axi_xbar/rtl/axi_xbar_decerr.v \
           $(BUS)/axi_xbar/rtl/axi_xbar.v \
           $(BUS)/axi2apb/rtl/axi2apb.v \
           $(REF)/axi_xbar_decerr_ref.v $(REF)/axi_xbar_ref.v $(REF)/axi2apb_ref.v \
           $(BUS)/axi_xbar/dv/tb_axi_xbar.sv

.PHONY: sim sim_apb sim_par build build_apb build_par regress cov clean ref

$(WORK):
	mkdir -p $(WORK)

ref: | $(WORK)
	mkdir -p $(REF)
	cd $(ROOT)/.. && git show $(REF_REV):ip/bus/axi_xbar/rtl/axi_xbar_decerr.v | \
	  sed 's/\baxi_xbar_decerr\b/axi_xbar_decerr_ref/g' > $(abspath $(REF))/axi_xbar_decerr_ref.v
	cd $(ROOT)/.. && git show $(REF_REV):ip/bus/axi_xbar/rtl/axi_xbar.v | \
	  sed 's/\baxi_xbar_decerr\b/axi_xbar_decerr_ref/g; s/\baxi_xbar\b/axi_xbar_ref/g' > $(abspath $(REF))/axi_xbar_ref.v
	cd $(ROOT)/.. && git show $(REF_REV):ip/bus/axi2apb/rtl/axi2apb.v | \
	  sed 's/\baxi2apb\b/axi2apb_ref/g' > $(abspath $(REF))/axi2apb_ref.v

build: ref
	$(VCS) -cm_dir $(WORK)/cov_xbar.vdb -top tb_axi_xbar -o $(WORK)/simv_xbar $(SRCS)

build_apb: ref
	$(VCS) -cm_dir $(WORK)/cov_sys.vdb +define+USE_APB -top tb_axi_xbar -o $(WORK)/simv_sys $(SRCS)

build_par: ref
	$(VCS) -cm_dir $(WORK)/cov_par.vdb +define+USE_APB +define+PAR -top tb_axi_xbar -o $(WORK)/simv_par $(SRCS)

sim: build
	$(WORK)/simv_xbar +ntb_random_seed=$(SEED) +NTXN=$(NTXN) $(RUN_CM) -cm_name xbar_s$(SEED) -l $(WORK)/xbar_s$(SEED).log

sim_apb: build_apb
	$(WORK)/simv_sys +ntb_random_seed=$(SEED) +NTXN=$(NTXN) +PCLKDIV=$(PCLKDIV) $(RUN_CM) \
	  -cm_name sys_s$(SEED)_d$(PCLKDIV) -l $(WORK)/sys_s$(SEED)_d$(PCLKDIV).log

sim_par: build_par
	$(WORK)/simv_par +ntb_random_seed=$(SEED) +NTXN=$(NTXN) +PCLKDIV=$(PCLKDIV) $(RUN_CM) \
	  -cm_name par_s$(SEED)_d$(PCLKDIV) -l $(WORK)/par_s$(SEED)_d$(PCLKDIV).log

regress: build build_apb build_par
	@for s in $(SEEDS); do \
	  $(WORK)/simv_xbar +ntb_random_seed=$$s +NTXN=$(NTXN) $(RUN_CM) -cm_name xbar_s$$s \
	    -l $(WORK)/xbar_s$$s.log > /dev/null & \
	  for d in 1 2 3; do \
	    $(WORK)/simv_sys +ntb_random_seed=$$s +NTXN=$(NTXN) +PCLKDIV=$$d $(RUN_CM) \
	      -cm_name sys_s$${s}_d$$d -l $(WORK)/sys_s$${s}_d$$d.log > /dev/null & \
	  done; \
	  for d in 1 2; do \
	    $(WORK)/simv_par +ntb_random_seed=$$s +NTXN=$(NTXN) +PCLKDIV=$$d $(RUN_CM) \
	      -cm_name par_s$${s}_d$$d -l $(WORK)/par_s$${s}_d$$d.log > /dev/null & \
	  done; \
	  wait; \
	done
	@grep -H -E "TEST (PASSED|FAILED)" $(WORK)/xbar_s*.log $(WORK)/sys_s*.log $(WORK)/par_s*.log | sort

cov:
	urg -full64 -dir $(WORK)/cov_xbar.vdb -report $(WORK)/urgReport_xbar -format both -log $(WORK)/urg_xbar.log
	urg -full64 -dir $(WORK)/cov_sys.vdb  -report $(WORK)/urgReport_sys  -format both -log $(WORK)/urg_sys.log
	urg -full64 -dir $(WORK)/cov_par.vdb  -report $(WORK)/urgReport_par  -format both -log $(WORK)/urg_par.log

clean:
	rm -rf $(WORK) csrc ucli.key vc_hdrs.h
