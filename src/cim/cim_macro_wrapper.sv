// CIM macro wrapper and behavioral implementations for stored-B matrix-vector MAC operations
//
// The model is intentionally resetless to match the physical macro.
// The public CIMIntMacroWrapper interface stays canonical while implementations sit behind it

`include "cim_typedefs.svh"

`ifndef SYNTHESIS
// CIMExceptionPkg records simulation-only DUT exception types for self-checking illegal tests
package CIMExceptionPkg;
  localparam string EXCEPTION_TYPE_SERIAL_INIT_WITHOUT_COMPUTE = "SERIAL_INIT_WITHOUT_COMPUTE";
  localparam string EXCEPTION_TYPE_SERIAL_COMPUTE_DROP = "SERIAL_COMPUTE_DROP";
  localparam string EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION = "SET_WRITE_COMPUTE_COLLISION";
  localparam string EXCEPTION_TYPE_WRITE_RANGE = "WRITE_RANGE";
  localparam string EXCEPTION_TYPE_WRITE_ALIGNMENT = "WRITE_ALIGNMENT";

  bit seen_serial_init_without_compute;
  bit seen_serial_compute_drop;
  bit seen_set_write_compute_collision;
  bit seen_write_range;
  bit seen_write_alignment;
  int unsigned exception_count;
  int unsigned unknown_exception_type_count;

  // Record one collected exception type and keep the simulator running
  task automatic collect_exception(input string exception_type, input string message);
    begin
      exception_count++;
      if (exception_type == EXCEPTION_TYPE_SERIAL_INIT_WITHOUT_COMPUTE) begin
        seen_serial_init_without_compute = 1'b1;
      end else if (exception_type == EXCEPTION_TYPE_SERIAL_COMPUTE_DROP) begin
        seen_serial_compute_drop = 1'b1;
      end else if (exception_type == EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION) begin
        seen_set_write_compute_collision = 1'b1;
      end else if (exception_type == EXCEPTION_TYPE_WRITE_RANGE) begin
        seen_write_range = 1'b1;
      end else if (exception_type == EXCEPTION_TYPE_WRITE_ALIGNMENT) begin
        seen_write_alignment = 1'b1;
      end else begin
        unknown_exception_type_count++;
      end
      $display("[exception:%s] %s", exception_type, message);
    end
  endtask

  // Report macro protocol violations as fatal unless a collection test asks to log and keep going
  task automatic report_macro_violation(input string exception_type, input string message);
    begin
      if ($test$plusargs("collect_exception_types")) begin
        collect_exception(exception_type, message);
      end else begin
        $fatal(1, "%s", message);
      end
    end
  endtask

  // Return whether a collected exception type was observed
  function automatic bit exception_type_seen(input string exception_type);
    begin
      if (exception_type == EXCEPTION_TYPE_SERIAL_INIT_WITHOUT_COMPUTE) begin
        exception_type_seen = seen_serial_init_without_compute;
      end else if (exception_type == EXCEPTION_TYPE_SERIAL_COMPUTE_DROP) begin
        exception_type_seen = seen_serial_compute_drop;
      end else if (exception_type == EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION) begin
        exception_type_seen = seen_set_write_compute_collision;
      end else if (exception_type == EXCEPTION_TYPE_WRITE_RANGE) begin
        exception_type_seen = seen_write_range;
      end else if (exception_type == EXCEPTION_TYPE_WRITE_ALIGNMENT) begin
        exception_type_seen = seen_write_alignment;
      end else begin
        exception_type_seen = 1'b0;
      end
    end
  endfunction

  // Return the number of collected exceptions
  function automatic int unsigned collected_exception_count();
    begin
      collected_exception_count = exception_count;
    end
  endfunction

  // Return the number of collected exception strings not recognized by the package
  function automatic int unsigned collected_unknown_exception_type_count();
    begin
      collected_unknown_exception_type_count = unknown_exception_type_count;
    end
  endfunction
endpackage
`endif

// CIMIntMacroWrapper keeps the macro wrapper interface stable while selecting an implementation
module CIMIntMacroWrapper #(
    parameter int unsigned CH_IN,
    parameter int unsigned CH_OUT,
    parameter int unsigned NUM_SETS,
    parameter int unsigned A_WIDTH,                  // Bit-width of A operand (the streaming operand)
    parameter int unsigned B_WIDTH,                  // Base bit-width of B operand (the stored operand)
    parameter int unsigned WRITE_CH_IN,                 // Number of consecutive input channels per B write
    parameter int unsigned C_WIDTH,                  // Bit-width of the output result; This determines the max supported precision for A
    // MAC_LATENCY counts cclk cycles for a parallel MAC or one bit of a serial MAC.
    // One A_WIDTH-bit serial MAC takes A_WIDTH + MAC_LATENCY - 1 cycles, counting the first input edge.
    parameter int unsigned MAC_LATENCY,
    parameter cim_mode_t MODE = CIM_MODE_BIT_SERIAL, // Select bit-parallel or bit-serial MAC behavior
    parameter cim_macro_wrapper_impl_t IMPL = CIM_MACRO_WRAPPER_IMPL_MODEL,     // Select the implementation behind this wrapper
    localparam int unsigned BITS_CH_IN = (CH_IN <= 1) ? 1 : $clog2(CH_IN),      // Number of bits in the starting input-channel index
    localparam int unsigned BITS_SET   = (NUM_SETS <= 1) ? 1 : $clog2(NUM_SETS)  // Number of bits needed to index the B sets
) (
    input  logic                  wclk,
    input  logic                  cclk,
    input  logic [A_WIDTH-1:0]    a [CH_IN],               // Operand A sampled while cen is high
    input  logic [B_WIDTH-1:0]    b [WRITE_CH_IN][CH_OUT],    // Row-major stored-operand block to be written
    input  logic                  wen,
    input  logic                  cen,                     // Compute enable: one MAC in parallel mode or one bit of A in serial mode
    input  logic                  init,                    // Bit-serial: marks the first partial result when cen is high; ignored by bit-parallel
    input  logic                  a_signed,
    input  logic                  b_signed [CH_OUT],       // Each output channel can have different signedness, which is needed to support wider signed B computation
    input  logic [BITS_CH_IN-1:0] write_ch_in_idx, // First input channel in the block, a multiple of WRITE_CH_IN
    input  logic [BITS_SET-1:0]   wset,                    // B set selected for writing
    input  logic [BITS_SET-1:0]   cset,                    // B set selected for computation
    output logic [C_WIDTH-1:0]    c [CH_OUT]
);
`ifndef SYNTHESIS
  // The complete write must fit, including for a non-power-of-two CH_IN.
  wire write_fits = int'(write_ch_in_idx) <= CH_IN - WRITE_CH_IN;
  wire write_aligned = (int'(write_ch_in_idx) % WRITE_CH_IN) == 0;
  wire sim_wen = wen && write_fits && write_aligned;
  import CIMExceptionPkg::*;
`endif

  generate
    if (IMPL == CIM_MACRO_WRAPPER_IMPL_MODEL) begin : gen_model_impl
      CIMIntMacroModel #(
          .CH_IN(CH_IN),
          .CH_OUT(CH_OUT),
          .NUM_SETS(NUM_SETS),
          .A_WIDTH(A_WIDTH),
          .B_WIDTH(B_WIDTH),
          .C_WIDTH(C_WIDTH),
          .WRITE_CH_IN(WRITE_CH_IN),
          .MAC_LATENCY(MAC_LATENCY),
          .MODE(MODE)
      ) model (
          .wclk(wclk),
          .cclk(cclk),
          .a(a),
          .b(b),
`ifdef SYNTHESIS
          .wen(wen),
`else
          .wen(sim_wen),
`endif
          .cen(cen),
          .init(init),
          .a_signed(a_signed),
          .b_signed(b_signed),
          .write_ch_in_idx(write_ch_in_idx),
          .wset(wset),
          .cset(cset),
          .c(c)
      );
    end else if (IMPL == CIM_MACRO_WRAPPER_IMPL_CIM_MACRO_1) begin : gen_cim_macro_1_impl
      CIMVanillaMacroAdapter #(
          .CH_IN(CH_IN),
          .CH_OUT(CH_OUT),
          .NUM_SETS(NUM_SETS),
          .A_WIDTH(A_WIDTH),
          .B_WIDTH(B_WIDTH),
          .C_WIDTH(C_WIDTH),
          .WRITE_CH_IN(WRITE_CH_IN),
          .MAC_LATENCY(MAC_LATENCY),
          .MODE(MODE)
      ) macro_1 (
          .wclk(wclk),
          .cclk(cclk),
          .a(a),
          .b(b),
`ifdef SYNTHESIS
          .wen(wen),
`else
          .wen(sim_wen),
`endif
          .cen(cen),
          .init(init),
          .a_signed(a_signed),
          .b_signed(b_signed),
          .write_ch_in_idx(write_ch_in_idx),
          .wset(wset),
          .cset(cset),
          .c(c)
      );
    end else begin : gen_unsupported_impl
      always_comb begin
        for (int cho = 0; cho < CH_OUT; cho++) begin
          c[cho] = '0;
        end
      end

`ifndef SYNTHESIS
      initial begin
        $fatal(1, "CIMIntMacroWrapper: unsupported macro wrapper implementation selector");
      end
`endif
    end
  endgenerate

  localparam int unsigned MACRO_SUM_GUARD_WIDTH = (CH_IN <= 1) ? 1 : $clog2(CH_IN);

  // Check static macro parameters during elaboration
  generate
    if (CH_IN == 0) begin : gen_invalid_ch_in
      $fatal(1, "CIMIntMacroWrapper: CH_IN must be positive");
    end
    if (CH_OUT == 0) begin : gen_invalid_ch_out
      $fatal(1, "CIMIntMacroWrapper: CH_OUT must be positive");
    end
    if (NUM_SETS == 0) begin : gen_invalid_num_sets
      $fatal(1, "CIMIntMacroWrapper: NUM_SETS must be positive");
    end
    if (A_WIDTH == 0) begin : gen_invalid_a_width
      $fatal(1, "CIMIntMacroWrapper: A_WIDTH must be positive");
    end
    if (B_WIDTH == 0) begin : gen_invalid_b_width
      $fatal(1, "CIMIntMacroWrapper: B_WIDTH must be positive");
    end
    if (C_WIDTH == 0) begin : gen_invalid_c_width
      $fatal(1, "CIMIntMacroWrapper: C_WIDTH must be positive");
    end
    if (WRITE_CH_IN == 0) begin : gen_invalid_write_bw
      $fatal(1, "CIMIntMacroWrapper: WRITE_CH_IN must be positive");
    end
    if (WRITE_CH_IN != 0) begin : gen_check_write_bw
      if ((CH_IN % WRITE_CH_IN) != 0) begin : gen_invalid_ch_in_write_bw
        $fatal(1, "CIMIntMacroWrapper: CH_IN must be divisible by WRITE_CH_IN");
      end
    end
    if (MAC_LATENCY == 0) begin : gen_invalid_mac_latency
      $fatal(1, "CIMIntMacroWrapper: MAC_LATENCY must be positive");
    end
    if (C_WIDTH < (A_WIDTH + B_WIDTH + MACRO_SUM_GUARD_WIDTH)) begin : gen_invalid_c_width_small
      $fatal(1, "CIMIntMacroWrapper: C_WIDTH is too small to hold results of the macro wrapper A/B operand width");
    end
  endgenerate

`ifndef SYNTHESIS
  always @(posedge wclk) begin
    if (wen && !write_fits) begin
      report_macro_violation(EXCEPTION_TYPE_WRITE_RANGE,
          $sformatf("CIMIntMacroWrapper: B write of %0d input channels starting at %0d exceeds CH_IN=%0d",
                    WRITE_CH_IN, write_ch_in_idx, CH_IN));
    end else if (wen && !write_aligned) begin
      report_macro_violation(EXCEPTION_TYPE_WRITE_ALIGNMENT,
          $sformatf("CIMIntMacroWrapper: write_ch_in_idx=%0d must be a multiple of WRITE_CH_IN=%0d",
                    write_ch_in_idx, WRITE_CH_IN));
    end else if (sim_wen && cen && (wset == cset)) begin
      report_macro_violation(EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION,
          $sformatf("CIMIntMacroWrapper: write and compute both select B set %0d", wset));
    end
  end

  // Internal debug-only completion marker for standalone macro simulation
  localparam int unsigned BITS_A_COUNT = (A_WIDTH <= 1) ? 1 : $clog2(A_WIDTH + 1);
  localparam int unsigned C_VALID_DELAY = (MAC_LATENCY <= 1) ? 0 : MAC_LATENCY - 1;

  logic c_valid;

  logic [BITS_A_COUNT-1:0] serial_bits_seen;
  logic serial_result_input_valid;
  logic result_input_valid;

  always_comb begin
    serial_result_input_valid = 1'b0;
    if (cen) begin
      if (init) begin
        serial_result_input_valid = (A_WIDTH == 1);
      end else begin
        serial_result_input_valid = (serial_bits_seen == BITS_A_COUNT'(A_WIDTH - 1));
      end
    end
  end

  assign result_input_valid = (MODE == CIM_MODE_BIT_SERIAL) ? serial_result_input_valid : cen;

  initial begin
    serial_bits_seen = '0;
  end

  always @(posedge cclk) begin
    if (cen) begin
      if (init || (serial_bits_seen == BITS_A_COUNT'(A_WIDTH))) begin
        serial_bits_seen <= BITS_A_COUNT'(1);
      end else begin
        serial_bits_seen <= serial_bits_seen + BITS_A_COUNT'(1);
      end
    end
  end

  generate
    if (C_VALID_DELAY == 0) begin : gen_debug_valid_no_delay
      initial begin
        c_valid = 1'b0;
      end

      always @(posedge cclk) begin
        c_valid <= result_input_valid;
      end
    end else begin : gen_debug_valid_pipe
      logic c_valid_pipe [C_VALID_DELAY];

      initial begin
        c_valid = 1'b0;
        for (int stage = 0; stage < C_VALID_DELAY; stage++) begin
          c_valid_pipe[stage] = 1'b0;
        end
      end

      always @(posedge cclk) begin
        c_valid_pipe[0] <= result_input_valid;
        for (int stage = 1; stage < C_VALID_DELAY; stage++) begin
          c_valid_pipe[stage] <= c_valid_pipe[stage-1];
        end
        c_valid <= c_valid_pipe[C_VALID_DELAY-1];
      end
    end

    if (MODE == CIM_MODE_BIT_SERIAL) begin : gen_serial_protocol_checker
      logic compute_checker_prev;
      logic compute_checker_active;
      int unsigned compute_checker_cycles_left;

      initial begin
        compute_checker_prev = 1'b0;
        compute_checker_active = 1'b0;
        compute_checker_cycles_left = 0;
      end

      // Bit-serial streams must present one consecutive compute cycle per A bit
      always @(posedge cclk) begin
        compute_checker_prev <= cen;

        if (init && cen) begin
          compute_checker_active <= (A_WIDTH > 1);
          compute_checker_cycles_left <= (A_WIDTH > 1) ? A_WIDTH - 1 : 0;
        end else if (compute_checker_active) begin
          if (!cen) begin
            report_macro_violation(EXCEPTION_TYPE_SERIAL_COMPUTE_DROP, $sformatf("CIMIntMacroWrapper bit-serial protocol violation: cen deasserted before A_WIDTH (%0d) consecutive cycles completed", A_WIDTH));
            compute_checker_active <= 1'b0;
            compute_checker_cycles_left <= 0;
          end else if (compute_checker_cycles_left <= 1) begin
            compute_checker_active <= 1'b0;
            compute_checker_cycles_left <= 0;
          end else begin
            compute_checker_cycles_left <= compute_checker_cycles_left - 1;
          end
        end else if (cen && !compute_checker_prev) begin
          compute_checker_active <= (A_WIDTH > 1);
          compute_checker_cycles_left <= (A_WIDTH > 1) ? A_WIDTH - 1 : 0;
        end
      end
    end
  endgenerate

  // init is a marker attached to a valid MAC input, not a standalone reset
  always @(posedge cclk) begin
    if ((MODE == CIM_MODE_BIT_SERIAL) && init && !cen) begin
      report_macro_violation(EXCEPTION_TYPE_SERIAL_INIT_WITHOUT_COMPUTE, "CIMIntMacroWrapper protocol violation: init asserted while cen is low");
    end
  end
`endif
endmodule
