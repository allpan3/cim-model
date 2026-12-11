# Voyager CIM SystemVerilog model

These SystemVerilog models simulate compute-in-memory (CIM) macros that multiply an A vector by a B matrix.

For a detailed specification of the model and its interface, see the
[Voyager CIM model documentation](doc/cim-model.md).

## Design hierarchy

1. **Wrapper.** [`src/cim/cim_macro_wrapper.sv`](src/cim/cim_macro_wrapper.sv) defines the ports, parameters, and signaling rules that all macro implementations share.
2. **Macro model.** [`src/cim/cim_macro_model.sv`](src/cim/cim_macro_model.sv) supports bit-parallel and bit-serial computation; [`src/cim/cim_macro_1.sv`](src/cim/cim_macro_1.sv) models an example bit-serial physical macro.
3. **Adapter.** [`src/cim/cim_macro_1.sv`](src/cim/cim_macro_1.sv) also translates between the wrapper interface and a physical macro's ports, configurations, and signaling requirements.
4. **CIM element.** [`src/cim/cim_element.sv`](src/cim/cim_element.sv) adapts the widths of operands A and B and returns C. Each input lane maps to one macro input channel. An output lane combines as many macro output channels as one B value needs.

## Install the test tools

- GNU Make and a C++ compiler
- Verilator 5.052 or later in the 5.x series
- Python 3.12 or later

If you'd like to manage the dependencies locally, from the repository root, create and activate a local Conda environment.

```sh
conda create --prefix ./.conda --override-channels -c conda-forge \
    'verilator>=5.052,<6' make cxx-compiler python=3.12
conda activate ./.conda
```

## Run the tests

With the environment active, run both suites from the repository root.

```sh
make -C test/unittest test-verilog TEST_ARGS='--jobs 4'
```

The macro suite checks arithmetic results and verifies that the wrapper and model report protocol violations. The element
suite checks operand slicing, result timing, and reset during computation.
To capture a VCD waveform for one element test, run the case with a single seed.

```sh
python3 test/unittest/verilog/test_cim_element.py \
    --case generic_element_parallel_base_unsigned --init-seed-count 1 --waveform
```

Each case writes its build files, logs, and optional waveforms under
`test/unittest/build/verilog/<suite>/<case>/`.
