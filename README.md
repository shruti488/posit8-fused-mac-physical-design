# 8-bit Fused Posit MAC — RTL-to-GDS Physical Design

Complete RTL-to-GDS implementation of a pipelined **posit⟨8,1⟩ fused multiply-accumulate (MAC)** unit using the open-source **OpenROAD** flow (OpenROAD-flow-scripts) on the **Nangate 45 nm** academic library.

The fused MAC computes `result = A × B + C` with a single rounding step, using a wide-mantissa multiplier and a 2-stage pipelined adder.

## Flow

```
RTL (Verilog) → Synthesis (Yosys) → Floorplan → Power grid → Placement
→ Clock Tree Synthesis → Global + Detailed Routing → Fill → GDS (KLayout)
```

## Final Results (2.0 ns clock)

| Metric | Result |
|---|---|
| Max frequency | **500 MHz** |
| Worst slack / TNS | +0.01 ns / 0.00 |
| Cell area | 2,848 µm² (46% utilization) |
| Total power | 1.77 mW |
| IR drop | 0.08% |
| DRC violations | 0 |
| Antenna violations | 0 |
| Cells | 1,242 logic + 112 flip-flops + 258 buffers |

## Frequency Sweep

| Clock | Frequency | Worst Slack | Status |
|---|---|---|---|
| 5.0 ns | 200 MHz | +1.90 ns | ✅ |
| 3.2 ns | 312 MHz | +0.45 ns | ✅ |
| 2.8 ns | 357 MHz | +0.28 ns | ✅ |
| 2.5 ns | 400 MHz | +0.16 ns | ✅ |
| 2.3 ns | 435 MHz | +0.12 ns | ✅ |
| **2.0 ns** | **500 MHz** | **+0.01 ns** | ✅ max |
| 1.9 ns | 526 MHz | −0.01 ns | ❌ |

**Observations**
- Tightening from 200 to 500 MHz grew area by **13%** (2,522 → 2,848 µm²), from 207 extra timing-repair buffers and cell upsizing.
- Power rose **2.6×** (0.68 → 1.77 mW): ~2.5× from frequency, the rest from larger cells.
- Flip-flop count stayed at 112. Going beyond 500 MHz needs RTL pipelining, not just PD optimization.

## Layout

| Floorplan | Placement |
|---|---|
| ![](images/floorplan.png) | ![](images/placement.png) |

| CTS | Final (routed) |
|---|---|
| ![](images/cts.png) | ![](images/final.png) |

## Repository Structure

```
rtl/          Verilog source
constraints/  config.mk (ORFS settings) and constraint.sdc (timing)
reports/      Synthesis statistics and final timing/power report
gds/          Final GDSII layout
images/       Layout screenshots
```

## How to Run

Requires [OpenROAD-flow-scripts](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts).

```bash
# copy rtl/ to flow/designs/src/mydesign/
# copy constraints/ to flow/designs/nangate45/mydesign/
cd OpenROAD-flow-scripts/flow
source ../env.sh
make DESIGN_CONFIG=./designs/nangate45/mydesign/config.mk
make DESIGN_CONFIG=./designs/nangate45/mydesign/config.mk gui_final
```

## Tools

Yosys · OpenROAD · OpenSTA · TritonRoute · KLayout · Verilog · Tcl
