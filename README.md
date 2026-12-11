# Voyager CIM SystemVerilog model

These SystemVerilog models simulate compute-in-memory (CIM) macros that multiply an A vector by a B matrix.

For a detailed specification of the model and its interface, see the
[Voyager CIM model documentation](doc/cim-model.md).

## Design hierarchy

1. **Wrapper.** `CIMIntMacroWrapper` defines the ports, parameters, and signaling rules that all macro implementations share.
2. **Macro model.** `CIMIntMacroModel` supports bit-parallel and bit-serial computation. `CIMVanillaMacro` is an example that models a bit-serial CIM macro.
3. **Adaptor.** `CIMVanillaMacroAdapter` translates between the wrapper interface and the SRAM macro's pins.
4. **CIM element.** `CIMIntElement` adapts the widths of operands A and B and returns C. Each input lane maps to one macro input channel. An output lane combines as many macro output channels as one B value needs.

Each B set is a `CH_IN × CH_OUT` matrix. `wset` selects the matrix to update. A write starts at the input channel selected by `write_ch_in_idx` and covers `WRITE_CH_IN` consecutive input channels across all output channels. `WRITE_CH_IN` must divide `CH_IN`, and the starting input channel must be a multiple of `WRITE_CH_IN`. The whole write must fit within `CH_IN`. `cset` selects the matrix multiplied by A. A simultaneous write and computation must select different sets.

The vanilla adapter supports unsigned bit-serial computation with one B set,
one input channel per write, and a shared clock. Each native A word takes
`A_WIDTH` consecutive compute edges, with `init` high only on the first edge.
The native macro publishes the result on the next edge. Wrapper C follows
`DOUT` directly, giving `MAC_LATENCY = 2` when counted from the final bit
inclusively. The next word can start on that edge or after any number of idle
edges. `DOUT` holds the result until the next completed word.
The element can combine separately initialized words into a wider A result.
A vanilla accumulation slice must fit in one native word.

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
