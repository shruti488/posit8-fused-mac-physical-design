export DESIGN_NAME   = mydesign
export PLATFORM      = nangate45
export VERILOG_FILES = $(DESIGN_HOME)/src/mydesign/mydesign.v
export SDC_FILE      = $(DESIGN_HOME)/$(PLATFORM)/mydesign/constraint.sdc

export CORE_UTILIZATION = 40
export PLACE_DENSITY    = 0.60
