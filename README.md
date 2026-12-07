# Voyager CIM SystemVerilog model

The compute-in-memory (CIM) macro multiplies an input vector by a matrix of
resident weights. [CIMIntMacroWrapper](src/cim/cim_macro_wrapper.sv) selects
either the [parameterized behavioral model](src/cim/cim_macro_model.sv) or
the [bit-serial macro implementation](src/cim/cim_macro_1.sv).
[CIMIntElement](src/cim/cim_element.sv) supports wider operands by splitting
them into slices and accumulating the partial results. The same file defines
`CIMIntElementPacked` for callers that use packed ports.

## Run the tests

With Python 3, Verilator 5, GNU Make, and a C++ compiler on your path, run
both suites from the repository root.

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
