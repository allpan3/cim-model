// CIM macro 1 implementation and adapter for CIMIntMacroWrapper
`include "cim_typedefs.svh"

/* verilator lint_off WIDTHEXPAND */
/* verilator lint_off WIDTHTRUNC */
// CIMVanillaMacro models the concrete bit-serial SRAM-backed macro used by CIM macro 1
module CIMVanillaMacro #(
    parameter int unsigned CIN  = 256,      //MAC input dimension
    parameter int unsigned COUT = 64,       //MAC output dimension
    parameter int unsigned W_BITS        = 4,
    parameter int unsigned A_BITS        = 4,
    parameter int unsigned DIN_BITS     = COUT*W_BITS,
    parameter int unsigned ADD_BITS     = $clog2(CIN) + W_BITS,
    parameter int unsigned PSUM_BITS    = ADD_BITS + A_BITS,
    parameter int unsigned DOUT_BITS    = PSUM_BITS * COUT
)(
    input wire [CIN-1:0] IN,      //bit-serial input activations
    input wire [DIN_BITS-1:0] DIN,     //SRAM write bit-width
    input wire [$clog2(CIN)-1:0]   WADDR,
    input wire CLK,
    input wire WEN,               //Write enable, low active
    input wire CEN,               //Compute enable, low active
    output reg [DOUT_BITS-1:0] DOUT
);
// synthesis translate_off
    logic [$clog2(A_BITS+1)-1:0] bit_cnt = '0;

    logic [DIN_BITS-1:0] WSRAM [CIN];
    logic [DOUT_BITS-1:0] PSUM;
    always @ (posedge CLK) begin
        if (~WEN) begin
            WSRAM[WADDR] <= DIN;
        end
    end

    always @ (posedge CLK) begin
        if (~CEN) begin
            bit_cnt <= (bit_cnt == A_BITS)? 1: bit_cnt + 1;
        end
        else begin
            bit_cnt <= '0;
        end
    end

    logic [ADD_BITS-1:0] ADD_RES [COUT];
    genvar gv_i;
    generate
    for (gv_i = 0; gv_i < COUT; gv_i++) begin : g_add
        always_comb begin
            ADD_RES[gv_i] = '0;
            for (int k = 0; k < CIN; k++) begin
                if (IN[k]) begin
                    ADD_RES[gv_i] += WSRAM[k][gv_i*W_BITS +: W_BITS];   //assume unsigned addition for simplicity
                end
            end
        end
    end
    endgenerate

    generate
    for (gv_i = 0; gv_i < COUT; gv_i++) begin : g_dout
        always @ (posedge CLK) begin
            if (~CEN) begin
                PSUM[gv_i*PSUM_BITS +: PSUM_BITS] <=
                    ((bit_cnt == 0) || (bit_cnt == A_BITS))?
                        ADD_RES[gv_i] << (A_BITS-1):
                        (ADD_RES[gv_i] << (A_BITS-1)) +
                        (PSUM[gv_i*PSUM_BITS +: PSUM_BITS] >> 1);
            end
			DOUT[gv_i*PSUM_BITS +: PSUM_BITS] <= (bit_cnt == A_BITS)? PSUM[gv_i*PSUM_BITS +: PSUM_BITS]: DOUT[gv_i*PSUM_BITS +: PSUM_BITS];
        end
    end
    endgenerate
// synthesis translate_on
endmodule
/* verilator lint_on WIDTHTRUNC */
/* verilator lint_on WIDTHEXPAND */


// CIMVanillaMacroAdapter maps the canonical wrapper interface toward a generic real macro shape
module CIMVanillaMacroAdapter #(
    parameter int unsigned CH_IN = 64,
    parameter int unsigned CH_OUT = 8,
    parameter int unsigned NUM_SETS = 1,
    parameter int unsigned A_WIDTH = 4,
    parameter int unsigned B_WIDTH = 4,
    parameter int unsigned C_WIDTH = 20,
    parameter int unsigned WRITE_CH_IN = 1,
    parameter int unsigned MAC_LATENCY = 2,
    parameter cim_mode_t MODE = CIM_MODE_BIT_SERIAL,
    localparam int unsigned BITS_CH_IN = (CH_IN <= 1) ? 1 : $clog2(CH_IN),
    localparam int unsigned BITS_SET = (NUM_SETS <= 1) ? 1 : $clog2(NUM_SETS)
) (
    input  logic                  wclk,
    input  logic                  cclk,
    input  logic [A_WIDTH-1:0]    a [CH_IN],
    input  logic [B_WIDTH-1:0]    b [WRITE_CH_IN][CH_OUT],
    input  logic                  wen,
    input  logic                  cen,
    input  logic                  init,
    input  logic                  a_signed,
    input  logic                  b_signed [CH_OUT],
    input  logic [BITS_CH_IN-1:0] write_ch_in_idx,
    input  logic [BITS_SET-1:0]   wset,
    input  logic [BITS_SET-1:0]   cset,
    output logic [C_WIDTH-1:0]    c [CH_OUT]
);

  localparam int unsigned GENERIC_DIN_BITS = CH_OUT * B_WIDTH;
  localparam int unsigned GENERIC_ADD_BITS = $clog2(CH_IN) + B_WIDTH;
  localparam int unsigned GENERIC_PSUM_BITS = GENERIC_ADD_BITS + A_WIDTH;
  localparam int unsigned GENERIC_DOUT_BITS = GENERIC_PSUM_BITS * CH_OUT;
  localparam int unsigned BITS_A_BIT_IDX = (A_WIDTH <= 1) ? 1 : $clog2(A_WIDTH);
  localparam logic [BITS_A_BIT_IDX-1:0] A_LAST_IDX = BITS_A_BIT_IDX'(A_WIDTH - 1);

  logic [BITS_A_BIT_IDX-1:0] bit_idx = '0;
  logic [CH_IN-1:0] generic_in;
  logic [GENERIC_DIN_BITS-1:0] generic_din;
  logic [GENERIC_DOUT_BITS-1:0] generic_dout;
  logic [BITS_CH_IN-1:0] generic_write_ch_in_idx;
  logic generic_clk;
  logic generic_wen_n;
  logic generic_cen_n;

  assign generic_clk = cclk | wclk;  // Vanilla macro has one shared write/compute clock
  assign generic_write_ch_in_idx = write_ch_in_idx;
  assign generic_wen_n = ~wen;
  assign generic_cen_n = ~cen;

  always_ff @(posedge cclk) begin
    if (!cen || (bit_idx == A_LAST_IDX)) begin
      bit_idx <= '0;
    end else begin
      bit_idx <= bit_idx + BITS_A_BIT_IDX'(1);
    end
  end

  always_comb begin
    generic_in = '0;
    for (int chi = 0; chi < CH_IN; chi++) begin
      if (cen) begin
        generic_in[chi] = a[chi][bit_idx];
      end
    end
  end

  always_comb begin
    generic_din = '0;
    for (int cho = 0; cho < CH_OUT; cho++) begin
      generic_din[cho*B_WIDTH +: B_WIDTH] = b[0][cho];
    end
  end

  CIMVanillaMacro #(
      .CIN(CH_IN),
      .COUT(CH_OUT),
      .W_BITS(B_WIDTH),
      .A_BITS(A_WIDTH)
  ) cim_macro (
      .IN(generic_in),
      .DIN(generic_din),
      .WADDR(generic_write_ch_in_idx),
      .CLK(generic_clk),
      .WEN(generic_wen_n),
      .CEN(generic_cen_n),
      .DOUT(generic_dout)
  );

  // The native macro updates DOUT one clock after the last A bit.
  for (genvar cho = 0; cho < CH_OUT; cho++) begin : gen_c
    assign c[cho] = C_WIDTH'(generic_dout[cho*GENERIC_PSUM_BITS +: GENERIC_PSUM_BITS]);
  end

  generate
    if (CH_IN <= 1) begin : gen_invalid_ch_in
      $fatal(1, "CIMVanillaMacroAdapter: native WADDR requires CH_IN > 1");
    end
    if (NUM_SETS != 1) begin : gen_invalid_num_sets
      $fatal(1, "CIMVanillaMacroAdapter: CIM macro 1 adapter requires NUM_SETS == 1");
    end
    if (WRITE_CH_IN != 1) begin : gen_invalid_write_ch_in
      $fatal(1, "CIMVanillaMacroAdapter: CIM macro 1 adapter requires WRITE_CH_IN == 1");
    end
    if (MODE != CIM_MODE_BIT_SERIAL) begin : gen_invalid_mode
      $fatal(1, "CIMVanillaMacroAdapter: CIM macro 1 adapter requires bit-serial mode");
    end
    if (MAC_LATENCY != 2) begin : gen_invalid_mac_latency
      $fatal(1, "CIMVanillaMacroAdapter: requires MAC_LATENCY == 2");
    end
  endgenerate

`ifndef SYNTHESIS
  // The native macro has no init pin. Each accepted word must start at its
  // native boundary, including when two words arrive back to back.
  import CIMExceptionPkg::*;
  always @(posedge cclk) begin
    if (cen && (init != (bit_idx == '0))) begin
      report_macro_violation(EXCEPTION_TYPE_VANILLA_INIT_PHASE,
          $sformatf("CIMVanillaMacroAdapter: init must mark the start of each A_WIDTH-bit native word (bit index %0d)", bit_idx));
    end
  end

  // Signed canonical controls are unsupported by the generic macro shape
  always @(posedge cclk) begin
    if (cen && a_signed) begin
      $error("CIMVanillaMacroAdapter: a_signed must stay low");
    end
    for (int cho = 0; cho < CH_OUT; cho++) begin
      if (cen && b_signed[cho]) begin
        $error("CIMVanillaMacroAdapter: b_signed[%0d] must stay low", cho);
      end
    end
    if (cen && (cset != '0)) begin
      $error("CIMVanillaMacroAdapter: cset must stay zero because the vanilla macro has a single B set");
    end
  end

  // The generic macro has one CLK, so write traffic is assumed synchronous to cclk
  always @(posedge wclk) begin
    if (wen && (wset != '0)) begin
      $error("CIMVanillaMacroAdapter: wset must stay zero because the vanilla macro has a single B set");
    end
  end
`endif

endmodule
