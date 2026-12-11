// Common CIMIntMacroWrapper unit-test harness code
// Include this inside a generated test module after defining the localparams below:
// CASE_NAME, CH_IN, CH_OUT, NUM_SETS, A_WIDTH, B_WIDTH, C_WIDTH, WRITE_CH_IN,
// MAC_LATENCY, INST_MODE, INST_IMPL, A_SIGNED, B_SIGNED_MASK, IS_SERIAL, NUM_ITERS,
// CCLK_PERIOD, WCLK_PERIOD, and TEST_KIND

import CIMExceptionPkg::*;

`include "cim_tb_helpers.svh"

localparam int unsigned TEST_NORMAL = 0;
localparam int unsigned TEST_EXCEPTION = 1;
localparam int unsigned ILLEGAL_SUITE_EXPECTED_EXCEPTION_COUNT = 5;
logic                  wclk;
logic                  cclk;
logic [A_WIDTH-1:0]    a [CH_IN];
logic [B_WIDTH-1:0]    b [WRITE_CH_IN][CH_OUT];
logic                  wen;
logic                  cen;
logic                  init;
logic                  a_signed;
logic                  b_signed [CH_OUT];
logic [BITS_CH_IN-1:0] write_ch_in_idx;
logic [BITS_SET-1:0]   wset;
logic [BITS_SET-1:0]   cset;
logic [C_WIDTH-1:0]    c [CH_OUT];

// Reference state used by the self-checker. Sets start invalid and become
// usable only after the write scheduler has completed all write groups for that set
logic [B_WIDTH-1:0] model_b [NUM_SETS][CH_IN][CH_OUT];
logic [C_WIDTH-1:0] expected [NUM_ITERS][CH_OUT];
int expected_set [NUM_ITERS];
bit set_valid [NUM_SETS];
int pending_results_per_set [NUM_SETS];

// Event scheduler state for independent cclk/wclk periods. The two clocks may
// be equal, divisible, or relatively prime depending on the generated case
time tb_now;
time next_c_edge;
time next_w_edge;
int active_wset;
int write_base;
int completed_set_updates;
int writes_during_compute;
int parallel_init_noise_events;
string waveform_path;

localparam int unsigned BITS_A_COUNT = (A_WIDTH <= 1) ? 1 : $clog2(A_WIDTH + 1);
localparam int unsigned C_VALID_DELAY = (MAC_LATENCY <= 1) ? 0 : MAC_LATENCY - 1;

logic [BITS_A_COUNT-1:0] checker_serial_bits_seen = '0;
logic checker_serial_result_input_valid;
logic checker_result_input_valid;
logic checker_result_valid = 1'b0;

CIMIntMacroWrapper #(
    .CH_IN(CH_IN),
    .CH_OUT(CH_OUT),
    .NUM_SETS(NUM_SETS),
    .A_WIDTH(A_WIDTH),
    .B_WIDTH(B_WIDTH),
    .C_WIDTH(C_WIDTH),
    .WRITE_CH_IN(WRITE_CH_IN),
    .MAC_LATENCY(MAC_LATENCY),
    .MODE(INST_MODE),
    .IMPL(INST_IMPL)
) dut (
    .wclk(wclk),
    .cclk(cclk),
    .a(a),
    .b(b),
    .wen(wen),
    .cen(cen),
    .init(init),
    .a_signed(a_signed),
    .b_signed(b_signed),
    .write_ch_in_idx(write_ch_in_idx),
    .wset(wset),
    .cset(cset),
    .c(c)
);

// Track the static result timing expected from the public macro wrapper protocol
always_comb begin
  checker_serial_result_input_valid = 1'b0;
  if (cen) begin
    if (init) begin
      checker_serial_result_input_valid = (A_WIDTH == 1);
    end else begin
      checker_serial_result_input_valid = (checker_serial_bits_seen == BITS_A_COUNT'(A_WIDTH - 1));
    end
  end
end

assign checker_result_input_valid = IS_SERIAL ? checker_serial_result_input_valid : cen;

always_ff @(posedge cclk) begin
  if (cen) begin
    if (init || (checker_serial_bits_seen == BITS_A_COUNT'(A_WIDTH))) begin
      checker_serial_bits_seen <= BITS_A_COUNT'(1);
    end else begin
      checker_serial_bits_seen <= checker_serial_bits_seen + BITS_A_COUNT'(1);
    end
  end
end

generate
  if (C_VALID_DELAY == 0) begin : gen_checker_valid_no_delay
    always_ff @(posedge cclk) begin
      checker_result_valid <= checker_result_input_valid;
    end
  end else begin : gen_checker_valid_pipe
    logic checker_result_valid_pipe [C_VALID_DELAY] = '{default: 1'b0};

    always_ff @(posedge cclk) begin
      checker_result_valid_pipe[0] <= checker_result_input_valid;
      for (int stage = 1; stage < C_VALID_DELAY; stage++) begin
        checker_result_valid_pipe[stage] <= checker_result_valid_pipe[stage-1];
      end
      checker_result_valid <= checker_result_valid_pipe[C_VALID_DELAY-1];
    end
  end
endgenerate

// Start VCD dumping when the runner supplies a waveform path
task automatic start_waveform_dump;
  begin
    if ($value$plusargs("waveform=%s", waveform_path)) begin
      $dumpfile(waveform_path);
      $dumpvars(0);
    end
  end
endtask

// Interpret an A value according to the generated A signedness
function automatic longint signed decode_a(input logic [A_WIDTH-1:0] value);
  logic signed [A_WIDTH-1:0] signed_value;
  begin
    signed_value = value;
    decode_a = A_SIGNED ? longint'(signed_value) : longint'(value);
  end
endfunction

// Interpret a stored B value according to this output channel's signedness
function automatic longint signed decode_b(input logic [B_WIDTH-1:0] value, input int cho);
  logic signed [B_WIDTH-1:0] signed_value;
  begin
    signed_value = value;
    decode_b = B_SIGNED_MASK[cho] ? longint'(signed_value) : longint'(value);
  end
endfunction

// Reset all driven signals and scoreboard state before loading B
task automatic drive_defaults;
  begin
    wclk = 1'b0;
    cclk = 1'b0;
    wen = 1'b0;
    cen = 1'b0;
    init = 1'b0;
    a_signed = A_SIGNED;
    write_ch_in_idx = '0;
    wset = '0;
    cset = '0;
    init_rng_from_plusarg();
    tb_now = 0;
    next_c_edge = 0;
    next_w_edge = 0;
    active_wset = -1;
    write_base = 0;
    completed_set_updates = 0;
    writes_during_compute = 0;
    parallel_init_noise_events = 0;

    for (int set_idx = 0; set_idx < NUM_SETS; set_idx++) begin
      set_valid[set_idx] = 1'b0;
      pending_results_per_set[set_idx] = 0;
    end
    for (int cho = 0; cho < CH_OUT; cho++) begin
      b_signed[cho] = B_SIGNED_MASK[cho];
    end
    for (int chi = 0; chi < CH_IN; chi++) begin
      a[chi] = '0;
    end
    for (int ch_offset = 0; ch_offset < WRITE_CH_IN; ch_offset++) begin
      for (int cho = 0; cho < CH_OUT; cho++) begin
        b[ch_offset][cho] = '0;
      end
    end
    #1;
  end
endtask

// Reject generated parameters that would make the harness scheduler ambiguous
task automatic check_test_params;
  begin
    check_common_test_params();
  end
endtask

// Pulse cclk once during blocking setup phases such as init assertion
task automatic tick_cclk_blocking;
  begin
    #1 cclk = 1'b1;
    #1 cclk = 1'b0;
    #1;
  end
endtask

// Pulse wclk once during blocking setup phases such as collision injection
task automatic tick_wclk_blocking;
  begin
    #1 wclk = 1'b1;
    #1 wclk = 1'b0;
    #1;
  end
endtask

// Require one runtime DUT exception type collected by the illegal suite
task automatic require_illegal_suite_exception(input string exception_type, input string reason);
  begin
    if (!exception_type_seen(exception_type)) begin
      $fatal(1, "%s: expected DUT exception did not fire: %s (%s)",
             CASE_NAME, reason, exception_type);
    end
  end
endtask

// Verify exactly the runtime exception types this suite intentionally triggers
task automatic check_illegal_suite_exceptions;
  begin
    require_illegal_suite_exception(EXCEPTION_TYPE_SERIAL_INIT_WITHOUT_COMPUTE,
                                    "serial init asserted without cen");
    require_illegal_suite_exception(EXCEPTION_TYPE_SERIAL_COMPUTE_DROP,
                                    "partial A window resumed without init");
    require_illegal_suite_exception(EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION,
                                    "write and compute target the same B set");
    require_illegal_suite_exception(EXCEPTION_TYPE_WRITE_RANGE,
                                    "last input channel plus write width exceeds CH_IN");
    require_illegal_suite_exception(EXCEPTION_TYPE_WRITE_ALIGNMENT,
                                    "in-range start is between write-block boundaries");

    if (collected_exception_count() != ILLEGAL_SUITE_EXPECTED_EXCEPTION_COUNT) begin
      $fatal(1, "%s: collected %0d DUT exception(s), expected %0d",
             CASE_NAME, collected_exception_count(), ILLEGAL_SUITE_EXPECTED_EXCEPTION_COUNT);
    end
    if (collected_unknown_exception_type_count() != 0) begin
      $fatal(1, "%s: %0d unknown DUT exception type(s) fired",
             CASE_NAME, collected_unknown_exception_type_count());
    end
  end
endtask

// Drive one WRITE_CH_IN-wide write group of random B values for a set and base channel
task automatic drive_random_b_group(input int set_idx, input int base);
  int unsigned value;
  begin
    wset = BITS_SET'(set_idx);
    write_ch_in_idx = BITS_CH_IN'(base);
    for (int ch_offset = 0; ch_offset < WRITE_CH_IN; ch_offset++) begin
      for (int cho = 0; cho < CH_OUT; cho++) begin
        rng_next(value);
        b[ch_offset][cho] = B_WIDTH'(value);
      end
    end
    wen = 1'b1;
  end
endtask

// Mirror a completed DUT write group into the reference model
task automatic commit_b_group(input int set_idx, input int base);
  begin
    for (int ch_offset = 0; ch_offset < WRITE_CH_IN; ch_offset++) begin
      for (int cho = 0; cho < CH_OUT; cho++) begin
        model_b[set_idx][base + ch_offset][cho] = b[ch_offset][cho];
      end
    end
  end
endtask

// Compute the expected output for the current A vector and B set
task automatic record_expected(input int slot, input int set_idx);
  longint signed acc;
  begin
    // The scoreboard is sized to NUM_ITERS, so launching beyond that is a harness bug
    if (slot >= NUM_ITERS) begin
      $fatal(1, "%s: expected slot %0d is outside NUM_ITERS=%0d", CASE_NAME, slot, NUM_ITERS);
    end

    expected_set[slot] = set_idx;

    for (int cho = 0; cho < CH_OUT; cho++) begin
      acc = 0;
      for (int chi = 0; chi < CH_IN; chi++) begin
        acc += decode_a(a[chi]) * decode_b(model_b[set_idx][chi][cho], cho);
      end
      expected[slot][cho] = C_WIDTH'(acc);
    end
  end
endtask

// Choose a set with valid B data for the next MAC. Pending MACs do
// not block more MACs to the same set; they only block background writes
function automatic int choose_cset;
  static int next_cset;
  int candidate;
  begin
    choose_cset = -1;
    for (int attempt = 0; attempt < NUM_SETS; attempt++) begin
      candidate = (next_cset + attempt) % NUM_SETS;
      // A set may be used by MAC only after all write groups of its latest write completed
      if (set_valid[candidate]) begin
        // Advance the round-robin cursor only after this call claims a usable set
        next_cset = (candidate + 1) % NUM_SETS;
        return candidate;
      end
    end
  end
endfunction

// Start a background set write when possible. This may initialize a previously
// invalid set or refresh a valid set, but never while a MAC still depends on it
task automatic maybe_start_write(input int avoid_set);
  static int next_wset;
  int candidate;
  begin
    // A non-negative active_wset means a set write is already in progress
    if (active_wset >= 0) begin
      return;
    end

    for (int attempt = 0; attempt < NUM_SETS; attempt++) begin
      candidate = (next_wset + attempt) % NUM_SETS;
      // The writer can take any set that is not the current compute set and has no
      // in-flight MAC result depending on its old B values
      if ((candidate != avoid_set) && (pending_results_per_set[candidate] == 0)) begin
        active_wset = candidate;
        write_base = 0;
        set_valid[candidate] = 1'b0;
        next_wset = (candidate + 1) % NUM_SETS;
        return;
      end
    end
  end
endtask

// Drive the write port for the next wclk edge. This prepares one WRITE_CH_IN
// write group; finish_write_for_event commits it to the reference model after the edge
task automatic setup_write_for_event(input int avoid_set);
  begin
    wen = 1'b0;

    maybe_start_write(avoid_set);
    // If a safe background set is reserved, drive the next write group for this wclk edge
    if ((active_wset >= 0) && (active_wset != avoid_set)) begin
      drive_random_b_group(active_wset, write_base);
    end
  end
endtask

// Complete the bookkeeping for a prepared wclk edge and mark the set valid once
// all write groups have been written
task automatic finish_write_for_event;
  begin
    // Only commit to the reference model when setup_write_for_event drove wen
    if (wen) begin
      commit_b_group(active_wset, write_base);
      write_base += WRITE_CH_IN;
      // Revalidate the set once the final channel group has reached both models
      if (write_base >= CH_IN) begin
        set_valid[active_wset] = 1'b1;
        active_wset = -1;
        write_base = 0;
        completed_set_updates++;
      end
    end
    wen = 1'b0;
  end
endtask

// Initialize the event scheduler from the current simulation time
task automatic init_scheduler;
  begin
    tb_now = $time;
    next_c_edge = tb_now + time'(CCLK_PERIOD);
    next_w_edge = tb_now + time'(WCLK_PERIOD);
  end
endtask

// Find the next scheduled clock edge. If both clocks land on the same time, the
// event raises both edges together
task automatic peek_next_event(output bit c_edge, output bit w_edge, output time event_time);
  begin
    event_time = (next_c_edge <= next_w_edge) ? next_c_edge : next_w_edge;
    c_edge = (next_c_edge == event_time);
    w_edge = (next_w_edge == event_time);
  end
endtask

// Advance simulation time, pulse the selected clock edge(s), check any MAC
// result, then schedule the next edge for each clock that fired
task automatic finish_prepared_event(
    input bit c_edge,
    input bit w_edge,
    input time event_time,
    input int launched,
    inout int seen,
    inout int event_count
);
  begin
    // Skip zero-delay waits when the next event is already at the tracked time
    if (event_time > tb_now) begin
      #(event_time - tb_now);
      tb_now = event_time;
    end

    // Raise cclk only for events whose next edge is the current event time
    if (c_edge) begin
      cclk = 1'b1;
    end
    // Raise wclk only for events whose next edge is the current event time
    if (w_edge) begin
      wclk = 1'b1;
    end

    // Leave the edge high for one tick so sequential updates and checker timing settle
    // before the checker samples outputs
    #1;
    tb_now = event_time + 1;

    // Both ports accepted work on the same edge, using different B sets.
    if (w_edge && c_edge && wen && cen && (wset != cset)) begin
      writes_during_compute++;
    end

    // A prepared write is considered complete after the wclk edge has fired
    if (w_edge) begin
      finish_write_for_event();
    end

    // MAC outputs are sampled only on cclk events, matching the DUT output domain
    if (c_edge) begin
      event_count++;
      // Static result timing marks when the next expected result must match the DUT output bus
      if (checker_result_valid) begin
        // Seeing more valid outputs than launched MACs indicates bogus result timing
        if (seen >= launched) begin
          $fatal(1, "%s: unexpected extra result at event %0d", CASE_NAME, event_count);
        end

        for (int cho = 0; cho < CH_OUT; cho++) begin
          // Each output channel is checked independently against the scoreboard slot
          if (c[cho] !== expected[seen][cho]) begin
            $fatal(1,
                   "%s: op %0d channel %0d event %0d got 0x%0h expected 0x%0h",
                   CASE_NAME, seen, cho, event_count, c[cho], expected[seen][cho]);
          end
        end
        // The result leaving the pipeline releases its set for future writes
        if (pending_results_per_set[expected_set[seen]] <= 0) begin
          $fatal(1, "%s: set %0d has no pending MAC result to release",
                 CASE_NAME, expected_set[seen]);
        end
        pending_results_per_set[expected_set[seen]]--;
        seen++;
      end else if ((INST_IMPL == CIM_MACRO_WRAPPER_IMPL_CIM_MACRO_1) && (seen > 0)) begin
        if (c !== expected[seen - 1]) begin
          $fatal(1, "%s: vanilla C changed between completed words at event %0d", CASE_NAME, event_count);
        end
      end
    end

    // Lower cclk and schedule its next rising edge after an cclk event
    if (c_edge) begin
      cclk = 1'b0;
      next_c_edge += time'(CCLK_PERIOD);
    end
    // Lower wclk and schedule its next rising edge after a wclk event
    if (w_edge) begin
      wclk = 1'b0;
      next_w_edge += time'(WCLK_PERIOD);
    end
  end
endtask

// Consume scheduler events without launching a MAC; background writes may still
// progress on wclk edges
task automatic run_idle_event(input int launched, inout int seen, inout int event_count);
  bit c_edge;
  bit w_edge;
  time event_time;
  begin
    peek_next_event(c_edge, w_edge, event_time);
    cen = 1'b0;
    init = 1'b0;
    // Even while MAC is idle, a wclk event can advance a safe background rewrite
    if (w_edge) begin
      setup_write_for_event(-1);
    end else begin
      wen = 1'b0;
    end
    finish_prepared_event(c_edge, w_edge, event_time, launched, seen, event_count);
  end
endtask

// For a multi-set case, fill a B set and launch the first operation on a shared
// rising edge. The write driver selects a different set on that same edge.
task automatic start_compute_traffic(inout int seen, inout int event_count);
  init_scheduler();
  if (NUM_SETS > 1) begin
    while ((completed_set_updates == 0) || (next_c_edge != next_w_edge)) begin
      run_idle_event(0, seen, event_count);
    end
  end
endtask

// Bit-parallel mode can launch a new MAC on every cclk edge when a valid set is
// available. Background writes continue on safe sets in parallel
task automatic run_parallel;
  int launched;
  int seen;
  int event_count;
  int selected_cset;
  int unsigned noise_value;
  bit c_edge;
  bit w_edge;
  time event_time;
  begin
    launched = 0;
    seen = 0;
    event_count = 0;
    start_compute_traffic(seen, event_count);

    while ((launched < NUM_ITERS) || (seen < launched)) begin
      // Find what is the next event
      peek_next_event(c_edge, w_edge, event_time);
      cen = 1'b0;
      wen = 1'b0;
      selected_cset = -1;
      rng_next(noise_value);
      init = noise_value[0] || (parallel_init_noise_events == 0);
      if (init) begin
        parallel_init_noise_events++;
      end

      // A parallel MAC can be launched only on cclk and only while work remains
      if (c_edge && (launched < NUM_ITERS)) begin
        selected_cset = choose_cset();
        // If all sets are being rewritten, skip this cclk edge rather than using stale data
        if (selected_cset >= 0) begin
          randomize_a();
          cset = BITS_SET'(selected_cset);
          cen = 1'b1;
          record_expected(launched, selected_cset);
          pending_results_per_set[selected_cset]++;
          launched++;
        end
      end

      // A wclk event may rewrite a set, but setup_write_for_event avoids selected_cset
      if (w_edge) begin
        setup_write_for_event(selected_cset);
      end

      finish_prepared_event(c_edge, w_edge, event_time, launched, seen, event_count);
    end
  end
endtask

// Drive illegal structural and protocol coverage in one collected failure run
task automatic run_illegal_suite;
  begin
    check_test_params();
    #2;

    cen = 1'b0;
    init = 1'b1;
    tick_cclk_blocking();
    init = 1'b0;

    randomize_a();
    cset = '0;
    cen = 1'b1;
    init = 1'b1;
    tick_cclk_blocking();
    init = 1'b0;
    repeat (A_WIDTH) tick_cclk_blocking();  // Interrupt the second window.
    cen = 1'b0;
    tick_cclk_blocking();
    cen = 1'b1;
    tick_cclk_blocking();  // Continuing the interrupted window is illegal.

    randomize_a();
    drive_random_b_group(0, 0);
    cset = '0;
    cen = 1'b1;
    init = 1'b0;
    tick_wclk_blocking();
    wen = 1'b0;
    cen = 1'b0;

    // The last aligned block is legal. The next two writes violate alignment and range respectively.
    drive_random_b_group(0, CH_IN - WRITE_CH_IN);
    tick_wclk_blocking();
    drive_random_b_group(0, 1);
    tick_wclk_blocking();
    drive_random_b_group(0, CH_IN - 1);
    tick_wclk_blocking();
    wen = 1'b0;

    check_illegal_suite_exceptions();
    $display("[pass] %s illegal suite captured expected DUT exception types", CASE_NAME);
    $finish;
  end
endtask

// Exercise the native word boundary and single-set write/compute conflict.
task automatic check_vanilla_exceptions;
  tick_cclk_blocking();
  cen = 1'b1;
  init = 1'b1;
  tick_cclk_blocking();
  init = 1'b0;
  repeat (A_WIDTH - 1) tick_cclk_blocking();
  if (collected_exception_count() != 0) $fatal(1, "%s: a legal word was rejected", CASE_NAME);
  tick_cclk_blocking();
  require_illegal_suite_exception(EXCEPTION_TYPE_VANILLA_INIT_PHASE, "missing init at the next native word");
  if (collected_exception_count() != 1) $fatal(1, "%s: expected one boundary violation", CASE_NAME);
  drive_random_b_group(0, 0);
  fork
    tick_cclk_blocking();
    tick_wclk_blocking();
  join
  require_illegal_suite_exception(EXCEPTION_TYPE_SET_WRITE_COMPUTE_COLLISION, "write and compute select set zero");
  if (collected_exception_count() != 2) $fatal(1, "%s: expected one additional collision", CASE_NAME);
  $finish;
endtask

// Bit-serial mode holds one A vector and B set for A_WIDTH cclk edges, while
// still allowing safe background writes between and during those cycles
task automatic run_serial;
  int launched;
  int seen;
  int event_count;
  int selected_cset;
  int c_edges_seen;
  bit c_edge;
  bit w_edge;
  time event_time;
  begin
    launched = 0;
    seen = 0;
    event_count = 0;
    start_compute_traffic(seen, event_count);

    for (int op = 0; op < NUM_ITERS; op++) begin
      selected_cset = choose_cset();
      while (selected_cset < 0) begin
        run_idle_event(launched, seen, event_count);
        selected_cset = choose_cset();
      end

      randomize_a();
      cset = BITS_SET'(selected_cset);
      record_expected(launched, selected_cset);
      pending_results_per_set[selected_cset]++;

      launched++;
      c_edges_seen = 0;
      while (c_edges_seen < A_WIDTH) begin
        peek_next_event(c_edge, w_edge, event_time);
        cen = 1'b1;
        init = (c_edges_seen == 0);
        // While serial MAC is active, background writes must avoid the compute set
        if (w_edge) begin
          setup_write_for_event(selected_cset);
        end else begin
          wen = 1'b0;
        end
        finish_prepared_event(c_edge, w_edge, event_time, launched, seen, event_count);
        // Count only cclk edges toward the A_WIDTH bit-serial MAC duration
        if (c_edge) begin
          c_edges_seen++;
        end
      end

      // Launch the second word on the very next cclk edge, while the first result can still be in flight.
      if ((op == 0) && (NUM_ITERS > 1)) continue;

      cen = 1'b0;
      while (seen < launched) begin
        peek_next_event(c_edge, w_edge, event_time);
        cen = 1'b0;
        init = 1'b0;
        // While draining the MAC pipeline, safe background writes can continue
        if (w_edge) begin
          setup_write_for_event(selected_cset);
        end else begin
          wen = 1'b0;
        end
        finish_prepared_event(c_edge, w_edge, event_time, launched, seen, event_count);
      end
    end
  end
endtask

// Multi-set cases are expected to exercise the intended stress path: at least
// one complete set rewrite and at least one write edge while MAC is active
task automatic check_stress_coverage;
  begin
    // Parallel cases intentionally toggle init as ignored noise
    if (!IS_SERIAL && (parallel_init_noise_events == 0)) begin
      $fatal(1, "%s: no parallel init noise was injected", CASE_NAME);
    end
    // Single-set cases allow writes only when no MAC result is pending, so they
    // do not need the multi-set overlap coverage requirement
    if (NUM_SETS > 1) begin
      // A passing multi-set test should have completed at least one full set update
      if (completed_set_updates == 0) begin
        $fatal(1, "%s: no background set updates completed", CASE_NAME);
      end
      // A passing multi-set test should include true write/MAC overlap
      if (writes_during_compute == 0) begin
        $fatal(1, "%s: no coincident write and compute edges on different B sets", CASE_NAME);
      end
    end
  end
endtask

initial begin
  start_waveform_dump();
  drive_defaults();
  if (TEST_KIND == TEST_EXCEPTION) begin
    if (INST_IMPL == CIM_MACRO_WRAPPER_IMPL_CIM_MACRO_1) check_vanilla_exceptions();
    else run_illegal_suite();
  end else begin
    check_test_params();
    // Dispatch to the mode-specific driver because serial and parallel launch rules differ
    if (IS_SERIAL) begin
      run_serial();
    end else begin
      run_parallel();
    end

    check_stress_coverage();
    $display("[pass] %s", CASE_NAME);
    $finish;
  end
end
