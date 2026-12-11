# Voyager CIM model

The Voyager compute-in-memory (CIM) model multiplies a streamed input vector A by
a stored weight matrix B to produce an output vector C.
[`CIMIntMacroWrapper`](../src/cim/cim_macro_wrapper.sv) defines the canonical
SystemVerilog interface—its parameters, ports, and timing contract—for both the
generic behavioral model ([`CIMIntMacroModel`](../src/cim/cim_macro_model.sv))
and physical macros. For a physical macro, an adapter bridges its native pins to
the wrapper interface.

## Operands and configuration

A CIM macro is characterized by `CH_IN` input channels and `CH_OUT` output
channels. The input-channel dimension is the **reduction dimension**
(accumulated into each output), and the output-channel dimension is the
**parallel dimension** (evaluated simultaneously across outputs):

- **Input vector A**: `CH_IN` elements, one per input channel `i`.
- **Output vector C**: `CH_OUT` elements, one per output channel `j`.
- **Weight matrix B**: `CH_IN × CH_OUT` stored weights `B[i][j]`.

Each computation evaluates the vector-matrix product `C = A × B`, reducing
across input channels to form one dot product in parallel for every output
channel:

$$
C[j] = \sum_{i=0}^{\mathrm{CH\_IN} - 1} A[i] \times B[i][j]
$$

To increase in-memory weight capacity, the macro provides `NUM_SETS` storage
**sets**, each holding one `CH_IN × CH_OUT` matrix B. At every `(i, j)`
position, the `NUM_SETS` weights—one from each set—share the same
multiply-accumulate (MAC) compute logic, so `NUM_SETS` acts as a storage sharing
factor over the MAC array. During operation, separate write and compute set
selectors (`wset` and `cset`) choose which set a write updates and which resident
set supplies B for the dot products
($C[j] = \sum_i A[i] \times B[\mathrm{cset}][i][j]$). When `NUM_SETS > 1`, writes
and computations can operate simultaneously on different sets (`wset != cset`).

### Parameters

| Wrapper parameter | Description |
| --- | --- |
| `CH_IN` | Number of input channels (length of A and reduction dimension of B). |
| `CH_OUT` | Number of output channels (length of C and parallel dimension of B). |
| `NUM_SETS` | Number of resident `CH_IN × CH_OUT` B matrices sharing the MAC logic. |
| `WRITE_CH_IN` | Number of consecutive input channels written per cycle. |
| `A_WIDTH` | Bit-width of each element in the streamed input vector A. |
| `B_WIDTH` | Bit-width of each stored weight in B. |
| `C_WIDTH` | Bit-width of each element in the output vector C. |
| `MODE` | `CIM_MODE_BIT_SERIAL` (default) or `CIM_MODE_BIT_PARALLEL`. |
| `MAC_LATENCY` | Cycles for one parallel MAC or one serial bit. |
| `IMPL` | Implementation selector; defaults to `CIM_MACRO_WRAPPER_IMPL_MODEL` (`CIMIntMacroModel`). |

Parameters and their elaboration-time checks live in
[`CIMIntMacroWrapper`](../src/cim/cim_macro_wrapper.sv).

### Input and output signals

`CIMIntMacroWrapper` exposes separate write and compute interfaces along with
a shared result bus. It intentionally omits reset and flow-control (`ready` /
`valid`) ports.

| Signal | Direction | Width / Shape | Description |
| --- | --- | --- | --- |
| `wclk` | Input | 1 bit | Write clock; samples weight-write inputs on its rising edge. |
| `cclk` | Input | 1 bit | Compute clock; samples compute inputs on its rising edge and advances the compute pipeline. |
| `wen` | Input | 1 bit | Active-high write enable for B. |
| `wset` | Input | `BITS_SET` bits | B set index selected for writing. |
| `write_ch_in_idx` | Input | `BITS_CH_IN` bits | Starting input-channel index for a weight write (a multiple of `WRITE_CH_IN`). |
| `b` | Input | `[WRITE_CH_IN][CH_OUT]` × `B_WIDTH` bits | Weight block written across `WRITE_CH_IN` input channels and all `CH_OUT` output channels. |
| `cen` | Input | 1 bit | Active-high compute enable (one vector per cycle in parallel mode, or one bit per cycle in serial mode). |
| `init` | Input | 1 bit | Serial mode: marks the first bit of a fresh sum when `cen = 1` (ignored in parallel mode). |
| `cset` | Input | `BITS_SET` bits | B set index selected for computation. |
| `a` | Input | `[CH_IN]` × `A_WIDTH` bits | Input vector sampled on each rising `cclk` edge with `cen = 1`. |
| `a_signed` | Input | 1 bit | Interprets `a` as two's-complement signed when high. |
| `b_signed` | Input | `[CH_OUT]` × 1 bit | Per-output-channel signedness for B weights. |
| `c` | Output | `[CH_OUT]` × `C_WIDTH` bits | Output dot-product vector; `c[j]` is signed when `a_signed \|\| b_signed[j]` is high. |

The sections below explain the wrapper's operation in detail.

## Writing B

The wrapper has no reset port, so callers must initialize each B set before
using it. Stored weights persist until overwritten.

To write weights, present `wset`, `write_ch_in_idx`, and `b` before a rising
`wclk` edge with `wen = 1`. Each write updates `WRITE_CH_IN` consecutive input
channels across all output channels, writing `b[r][j]` to
`B[wset][write_ch_in_idx + r][j]`.

Write addressing must obey two rules:

- `WRITE_CH_IN` must divide `CH_IN`.
- `write_ch_in_idx` must be a multiple of `WRITE_CH_IN` such that the entire
  `WRITE_CH_IN`-channel write stays within `CH_IN` (for example, `0` and `2`
  when `CH_IN = 4` and `WRITE_CH_IN = 2`).

## Operand widths and minimum `C_WIDTH`

`A_WIDTH`, `B_WIDTH`, and `C_WIDTH` set the native operand and output widths at
the wrapper ports. To hold any `CH_IN`-term dot product without overflow,
`CIMIntMacroWrapper` enforces at elaboration time:

```text
C_WIDTH ≥ A_WIDTH + B_WIDTH + G,   where G = max(1, ceil(log2(CH_IN)))
```

Computing on wider or mixed-precision operands is covered in
[Mixed precision and wider operands](#mixed-precision-and-wider-operands).

## Compute modes, `MAC_LATENCY`, and capturing C

The macro samples compute inputs on each rising `cclk` edge with `cen = 1`.
Because the wrapper provides no `ready`, `valid`, or backpressure port, callers
issue inputs and capture results strictly by cycle count.

### Bit-parallel vs. bit-serial (`MODE`)

- **Bit-parallel (`CIM_MODE_BIT_PARALLEL`)**: The macro consumes an entire
  `A_WIDTH`-bit input vector `a` on a single rising `cclk` edge with
  `cen = 1` (`init` is ignored). Inputs `a`, `cset`, `a_signed`, and
  `b_signed` need only be valid on that accepting edge and may change on the
  very next cycle, giving a minimum issue interval of **1 cycle**.
- **Bit-serial (`CIM_MODE_BIT_SERIAL`)**: Port `a` still carries the full
  `A_WIDTH`-bit word per input channel, but the macro consumes only one bit per
  cycle across `A_WIDTH` consecutive rising `cclk` edges, giving a minimum issue
  interval of **`A_WIDTH` cycles**. Assert `init = 1` on the first edge of a
  fresh sum and `init = 0` on the remaining edges, keeping `cen = 1` and
  holding `a`, `cset`, `a_signed`, and `b_signed` stable across the entire word.

In bit-serial mode, the wrapper ports do not latch a word-level command upfront;
every control and data signal governs only the single bit sampled on that rising
`cclk` edge. Internally, the macro steps a bit counter across `cen = 1` edges
and feeds a shifter-and-accumulator: `init = 1` starts a fresh sum on
the first bit, whereas keeping `init = 0` on later bits folds each bit into the
running total (with no explicit "stop" signal—callers read the result on the
scheduled cycle). Because `a` is consumed one bit per cycle, `cen` and the
inputs must stay held across every bit edge; once the final bit enters, the
pipeline drains independently of those port controls.

In [`CIMIntMacroModel`](../src/cim/cim_macro_model.sv), each serial word is
scanned most-significant bit first, shifting and accumulating one bit's partial
sum per cycle. Physical macros may scan serial bits in a different order (for
example, least-significant bit first) as long as they deliver the matching dot
product on the scheduled cycle.

### Signedness controls

`CIMIntMacroModel` treats A as two's complement when `a_signed` is high and B
weights on output channel `j` as two's complement when `b_signed[j]` is high
(otherwise unsigned). Unsigned-only physical macros require `a_signed` and
`b_signed` to stay low, and `c[j]` is signed whenever `a_signed || b_signed[j]`
is high. Keeping signedness as compute-time controls—with `b_signed` specified
independently per output channel—supports wider and mixed-precision A and B
operands, as detailed in
[Signedness for wider and mixed-precision operands](#signedness-for-wider-and-mixed-precision-operands).
