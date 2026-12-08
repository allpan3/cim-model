# Voyager CIM SystemVerilog model

The compute-in-memory (CIM) macro multiplies an activation vector by a matrix
of resident weights. Each output lane returns the dot product of the vector
with one column of weights.
[CIMIntElement](src/cim/cim_element.sv) instantiates the macro wrapper and
supports wider operands by splitting them into slices and accumulating the
partial results. The same file defines
`CIMIntElementPacked` for callers that use packed ports.

## Hardware design

1. **Wrapper.** `CIMIntMacroWrapper` defines the weight-write and compute
   interfaces. To load weights, assert `wen` on a rising `wclk` edge and
   supply `b`, the destination `write_set`, and the starting row
   `write_input_index`. To compute, assert `mac` on a rising `mclk` edge
   with activation vector `a` and weight set `compute_set`.
   In bit-serial mode, hold `a` and `compute_set` stable and keep `mac` high for
   `A_WIDTH` consecutive edges, with `init` high on the first edge.
   [Wrapper RTL](src/cim/cim_macro_wrapper.sv)

2. **Adapter.** Selecting `CIM_MACRO_WRAPPER_IMPL_CIM_MACRO_1` instantiates
   `CIMVanillaMacroAdapter`. It packs one row of weights into `DIN`, drives
   the macro's active-low enables, and sends one activation bit per input
   lane on each compute cycle, least significant bit first. The adapter
   assumes synchronous write and compute clocks because the macro has one
   clock input. [Adapter RTL](src/cim/cim_macro_1.sv)

3. **Macro model.** `CIMVanillaMacro` computes unsigned dot products using
   one weight set stored in SRAM. Each high bit on `IN` selects a row. For each output lane, the
   macro sums the selected weights and combines the sum with the partial
   result from earlier bits. The adapter supplies a final compute edge to
   transfer the completed dot products to `DOUT`, then maps them onto the
   wrapper's output lanes `c`. [Macro RTL](src/cim/cim_macro_1.sv)

The wrapper's default selection, `CIM_MACRO_WRAPPER_IMPL_MODEL`, instantiates
`CIMIntMacroModel` directly. This behavioral model supports multiple weight
sets, bit-parallel and bit-serial computation, and independently configurable
signedness for the activation vector and each output lane's weights.
[Behavioral model RTL](src/cim/cim_macro_model.sv)

## Install the test tools

Verilator generates C++ from the SystemVerilog testbench. GNU Make and a C++
compiler build the simulator. The Python test runners use only the standard
library.

With Conda installed, run these commands from the repository root to install
the tools in a local environment. In a new shell, repeat the activation step.

```sh
conda create --prefix ./.conda --override-channels -c conda-forge \
    'verilator>=5.052,<6' make cxx-compiler python=3.12
conda activate ./.conda
```

## Run the tests

Run both suites from the repository root with the environment active.

```sh
make -C test/unittest test-verilog TEST_ARGS='--jobs 4'
```

The macro suite checks arithmetic and protocol violations. The element suite
checks operand slicing, result timing, and reset during an operation. To run
one case and save its waveform, use the suite script directly.

```sh
python3 test/unittest/verilog/test_cim_element.py \
    --case generic_element_parallel_base_unsigned --init-seed-count 1 --waveform
```

The runners write build products, simulation logs, and requested VCD waveforms
under `test/unittest/build/verilog/`.
