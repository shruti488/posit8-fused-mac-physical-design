`timescale 1ns/1ps
// ============================================================================
// PE_fused.v  —  TRUE FUSED POSIT MAC
// Converts PEnormal.v into a fused MAC:
//   Normal:  A×B → ROUND → N-bit → decode → +C → ROUND   (2 roundings)
//   Fused:   A×B → wide mantissa → align C → add → ROUND  (1 rounding)
//
// Key changes from PEnormal.v:
//   1. posit_mult  replaced by posit_mult_wide  (outputs wide mantissa, NO rounding)
//   2. posit_add   replaced by posit_add_wide   (aligns C, adds, rounds ONCE)
//   3. MANT_WIDTH = N-4  (confirmed by synthesis table)
//   4. posit_add_wide is 2-stage pipelined (fixes timing violation)
//   5. All helper modules kept exactly as in PEnormal.v
// ============================================================================

module mydesign #(
    parameter N  = 8,
    parameter es = 1
)(
    input              clk,
    input              reset,
    input              start,
    input  [N-1:0]     in1,      // multiplicand A
    input  [N-1:0]     in2,      // multiplier   B
    input  [N-1:0]     acc_in,   // accumulator  C
    output reg [N-1:0] result,
    output reg         done,
    output             inf,
    output             zero,
    output [1:0]       dbg_state
);

function [31:0] log2;
input reg [31:0] value;
    begin
    value = value-1;
    for (log2=0; value>0; log2=log2+1)
        value = value>>1;
    end
endfunction

parameter Bs         = log2(N);
parameter MANT_WIDTH = N - 4;          // confirmed by synthesis: N-4
parameter PROD_WIDTH = 2 * MANT_WIDTH;

// FSM states
localparam IDLE    = 2'b00;
localparam MULT    = 2'b01;
localparam ADD     = 2'b10;
localparam DONE_ST = 2'b11;

reg [1:0] state, next_state;

// Wide multiplier outputs (NO rounding)
wire [PROD_WIDTH-1:0]       mult_mant_wide;
wire signed [Bs+es+1:0]     mult_scale;
wire                         mult_sign;
wire                         mult_done;
wire                         mult_inf, mult_zero;
reg                          mult_start;

// Wide adder outputs (single rounding)
wire [N-1:0] add_out;
wire         add_done;
wire         add_inf, add_zero;
reg          add_start;

wire rst_n = ~reset;

// =========================================================================
// FUSED MULTIPLIER: outputs WIDE mantissa, NO rounding
// =========================================================================
posit_mult_wide #(.N(N), .es(es)) u_mult_wide (
    .clk       (clk),
    .rst_n     (rst_n),
    .in1       (in1),
    .in2       (in2),
    .start     (mult_start),
    .mant_out  (mult_mant_wide),
    .scale_out (mult_scale),
    .sign_out  (mult_sign),
    .inf       (mult_inf),
    .zero      (mult_zero),
    .done      (mult_done)
);

// =========================================================================
// FUSED ADDER: aligns C with wide mantissa, adds, rounds ONCE
// =========================================================================
posit_add_wide #(.N(N), .es(es)) u_add_wide (
    .clk        (clk),
    .rst_n      (rst_n),
    .prod_mant  (mult_mant_wide),
    .prod_scale (mult_scale),
    .prod_sign  (mult_sign),
    .acc_in     (acc_in),
    .start      (add_start),
    .out        (add_out),
    .inf        (add_inf),
    .zero       (add_zero),
    .done       (add_done)
);

// =========================================================================
// FSM sequential — identical structure to PEnormal.v
// =========================================================================
always @(posedge clk or posedge reset) begin
    if (reset) begin
        state      <= IDLE;
        result     <= {N{1'b0}};
        done       <= 1'b0;
        mult_start <= 1'b0;
        add_start  <= 1'b0;
    end else begin
        state <= next_state;
        case (state)
            IDLE: begin
                done       <= 1'b0;
                mult_start <= 1'b0;
                add_start  <= 1'b0;
                if (start) mult_start <= 1'b1;
            end
            MULT: begin
                mult_start <= 1'b0;
                if (mult_done) add_start <= 1'b1;
            end
            ADD: begin
                add_start <= 1'b0;
                if (add_done) result <= add_out;
            end
            DONE_ST: begin
                done <= 1'b1;
            end
        endcase
    end
end

// FSM next-state — identical to PEnormal.v
always @(*) begin
    case (state)
        IDLE:    next_state = start     ? MULT    : IDLE;
        MULT:    next_state = mult_done ? ADD     : MULT;
        ADD:     next_state = add_done  ? DONE_ST : ADD;
        DONE_ST: next_state = IDLE;
        default: next_state = IDLE;
    endcase
end

assign inf      = mult_inf | add_inf;
assign zero     = mult_zero & add_zero;
assign dbg_state = state;

endmodule


// =============================================================================
// POSIT_MULT_WIDE
// Same decode logic as posit_mult in PEnormal.v but:
//   - MANT_WIDTH = N-4  (not N-es+1)
//   - Outputs WIDE mantissa (PROD_WIDTH bits) instead of rounded N-bit posit
//   - No encoding/rounding at all — that is deferred to posit_add_wide
// =============================================================================
module posit_mult_wide #(
    parameter N  = 8,
    parameter es = 1
)(
    input  clk,
    input  rst_n,
    input  [N-1:0] in1, in2,
    input  start,
    output reg [2*(N-4)-1:0]          mant_out,   // WIDE: no rounding
    output reg signed [log2(N)+es+1:0] scale_out,
    output reg                          sign_out,
    output reg                          inf, zero,
    output reg                          done
);

function [31:0] log2;
input reg [31:0] value;
    begin
    value = value-1;
    for (log2=0; value>0; log2=log2+1)
        value = value>>1;
    end
endfunction

parameter Bs         = log2(N);
parameter MANT_WIDTH = N - 4;
parameter PROD_WIDTH = 2 * MANT_WIDTH;

// Input latching (same as PEnormal.v posit_mult)
reg [N-1:0] in1_latched, in2_latched;
reg inputs_ready;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        in1_latched  <= 0;
        in2_latched  <= 0;
        inputs_ready <= 0;
    end else begin
        if (start && !inputs_ready) begin
            in1_latched  <= in1;
            in2_latched  <= in2;
            inputs_ready <= 1;
        end else if (!start) begin
            inputs_ready <= 0;
        end
    end
end

wire [N-1:0] in1_use = in1_latched;
wire [N-1:0] in2_use = in2_latched;

wire s1 = in1_use[N-1];
wire s2 = in2_use[N-1];
wire zero_tmp1 = |in1_use[N-2:0];
wire zero_tmp2 = |in2_use[N-2:0];

wire inf1         = in1_use[N-1] & (~zero_tmp1);
wire inf2         = in2_use[N-1] & (~zero_tmp2);
wire zero1        = ~(in1_use[N-1] | zero_tmp1);
wire zero2        = ~(in2_use[N-1] | zero_tmp2);
wire special_case = inf1 | inf2 | zero1 | zero2;

// Data extraction (same modules as PEnormal.v)
wire rc1, rc2;
wire [Bs-1:0]  regime1, regime2;
wire [es-1:0]  e1, e2;
wire [N-es-1:0] mant1, mant2;
wire [N-1:0] xin1 = s1 ? -in1_use : in1_use;
wire [N-1:0] xin2 = s2 ? -in2_use : in2_use;

data_extract_v1 #(.N(N),.es(es)) uut_de1(
    .in(xin1),.rc(rc1),.regime(regime1),.exp(e1),.mant(mant1)
);
data_extract_v1 #(.N(N),.es(es)) uut_de2(
    .in(xin2),.rc(rc2),.regime(regime2),.exp(e2),.mant(mant2)
);

// CORRECTED mantissa width: N-4 bits + implicit bit
wire [MANT_WIDTH-1:0] m1 = {zero_tmp1, mant1[N-es-1:N-es-MANT_WIDTH]};
wire [MANT_WIDTH-1:0] m2 = {zero_tmp2, mant2[N-es-1:N-es-MANT_WIDTH]};

wire mult_s = s1 ^ s2;

// Mantissa multiplication via mantissa_mac_debug (same as PEnormal.v)
reg  mac_start_reg;
wire mac_done_wire;
wire [PROD_WIDTH-1:0] mult_m_wire;

reg [1:0]             mac_state;
reg [PROD_WIDTH-1:0]  mult_m_latched;
reg                   mult_m_valid;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mac_state      <= 0;
        mac_start_reg  <= 0;
        mult_m_latched <= 0;
        mult_m_valid   <= 0;
    end else begin
        case (mac_state)
            2'd0: begin
                mult_m_valid <= 0;
                if (inputs_ready && !special_case && !mult_m_valid) begin
                    mac_start_reg <= 1;
                    mac_state     <= 2'd1;
                end
            end
            2'd1: begin
                mac_start_reg <= 0;
                if (mac_done_wire) begin
                    mult_m_latched <= mult_m_wire;
                    mult_m_valid   <= 1;
                    mac_state      <= 2'd2;
                end
            end
            2'd2: begin
                if (done) begin
                    mac_state    <= 2'd0;
                    mult_m_valid <= 0;
                end
            end
        endcase
    end
end

wire [PROD_WIDTH-1:0] mult_m = mult_m_valid ? mult_m_latched : {PROD_WIDTH{1'b0}};

// Same mantissa_mac_debug as PEnormal.v, width corrected to MANT_WIDTH
mantissa_mac_debug #(.WIDTH(MANT_WIDTH)) mac_inst (
    .clk     (clk),
    .rst_n   (rst_n),
    .start   (mac_start_reg),
    .a       (m1),
    .b       (m2),
    .product (mult_m_wire),
    .done    (mac_done_wire)
);

// Scale computation (same as PEnormal.v posit_mult)
wire mult_m_ovf           = mult_m[PROD_WIDTH-1];
wire [PROD_WIDTH-1:0] mult_mN = mult_m_ovf ? mult_m : (mult_m << 1);

wire [Bs+1:0]    r1 = rc1 ? {2'b0,regime1} : -regime1;
wire [Bs+1:0]    r2 = rc2 ? {2'b0,regime2} : -regime2;
wire [Bs+es+1:0] mult_e;

add_N_Cin #(.N(Bs+es+1)) uut_add_exp ({r1,e1}, {r2,e2}, mult_m_ovf, mult_e);

// Output: WIDE mantissa + scale + sign  (NO encoding, NO rounding)
reg processing;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mant_out   <= 0;
        scale_out  <= 0;
        sign_out   <= 0;
        done       <= 0;
        inf        <= 0;
        zero       <= 0;
        processing <= 0;
    end else begin
        if (start && !processing && !done) begin
            processing <= 1;
        end

        if (processing && inputs_ready && special_case && !done) begin
            mant_out  <= 0;
            scale_out <= 0;
            sign_out  <= mult_s;
            inf       <= (inf1 | inf2);
            zero      <= (zero1 | zero2);
            done      <= 1;
            processing <= 0;
        end

        if (processing && mult_m_valid && !done) begin
            mant_out  <= mult_mN;    // WIDE — no rounding!
            scale_out <= mult_e;
            sign_out  <= mult_s;
            inf       <= (inf1 | inf2);
            zero      <= (mult_mN == 0);
            done      <= 1;
            processing <= 0;
        end

        if (!start && done) done <= 0;
    end
end

endmodule


// =============================================================================
// POSIT_ADD_WIDE  (2-stage pipelined for timing)
// Stage 1: decode acc_in + compute scale_diff + align + add  → register
// Stage 2: normalize + pack + regime_shift + SINGLE rounding → output
// =============================================================================
module posit_add_wide #(
    parameter N  = 8,
    parameter es = 1
)(
    input  clk,
    input  rst_n,
    input  [2*(N-4)-1:0]           prod_mant,
    input  signed [log2(N)+es+1:0] prod_scale,
    input                           prod_sign,
    input  [N-1:0]                  acc_in,
    input                           start,
    output reg [N-1:0]              out,
    output reg                      inf,
    output reg                      zero,
    output reg                      done
);

function [31:0] log2;
input reg [31:0] value;
    begin
    value = value-1;
    for (log2=0; value>0; log2=log2+1)
        value = value>>1;
    end
endfunction

parameter Bs         = log2(N);
parameter MANT_WIDTH = N - 4;
parameter PROD_WIDTH = 2 * MANT_WIDTH;

// -------------------------------------------------------------------
// Decode accumulator (combinational, same logic as posit_add PEnormal)
// -------------------------------------------------------------------
wire s_acc        = acc_in[N-1];
wire zero_tmp_acc = |acc_in[N-2:0];
wire inf_acc      = acc_in[N-1] & (~zero_tmp_acc);
wire zero_acc     = ~(acc_in[N-1] | zero_tmp_acc);

wire rc_acc;
wire [Bs-1:0]   regime_acc;
wire [es-1:0]   e_acc;
wire [N-es-1:0] mant_acc;
wire [N-1:0]    xin_acc = s_acc ? -acc_in : acc_in;

data_extract_v1 #(.N(N),.es(es)) uut_de_acc(
    .in(xin_acc),.rc(rc_acc),.regime(regime_acc),.exp(e_acc),.mant(mant_acc)
);

wire [MANT_WIDTH-1:0] m_acc = {zero_tmp_acc, mant_acc[N-es-1:N-es-MANT_WIDTH]};

wire signed [Bs+1:0]    k_acc     = rc_acc ? $signed({2'b0,regime_acc})
                                           : -$signed({2'b0,regime_acc});
wire signed [Bs+es+1:0] acc_scale = {k_acc, e_acc};

// -------------------------------------------------------------------
// STAGE 1 COMBINATIONAL: alignment + add/subtract
// -------------------------------------------------------------------
wire signed [Bs+es+1:0] scale_diff = prod_scale - acc_scale;

reg [PROD_WIDTH-1:0]   prod_aligned_c;
reg [PROD_WIDTH-1:0]   acc_aligned_c;
reg signed [Bs+es+1:0] final_scale_c;
reg                     fsign_prod_c, fsign_acc_c;

always @(*) begin
    if (scale_diff >= 0) begin
        final_scale_c  = prod_scale;
        prod_aligned_c = prod_mant;
        acc_aligned_c  = (scale_diff > PROD_WIDTH) ? 0
                       : ({m_acc,{MANT_WIDTH{1'b0}}}) >> scale_diff;
        fsign_prod_c   = prod_sign;
        fsign_acc_c    = s_acc;
    end else begin
        final_scale_c  = acc_scale;
        acc_aligned_c  = {m_acc,{MANT_WIDTH{1'b0}}};
        prod_aligned_c = (-scale_diff > PROD_WIDTH) ? 0
                       : prod_mant >> (-scale_diff);
        fsign_prod_c   = prod_sign;
        fsign_acc_c    = s_acc;
    end
end

reg [PROD_WIDTH:0] mac_result_c;
reg                mac_sign_c;

always @(*) begin
    if (fsign_prod_c == fsign_acc_c) begin
        mac_result_c = prod_aligned_c + acc_aligned_c;
        mac_sign_c   = fsign_prod_c;
    end else begin
        if (prod_aligned_c >= acc_aligned_c) begin
            mac_result_c = prod_aligned_c - acc_aligned_c;
            mac_sign_c   = fsign_prod_c;
        end else begin
            mac_result_c = acc_aligned_c - prod_aligned_c;
            mac_sign_c   = fsign_acc_c;
        end
    end
end

// -------------------------------------------------------------------
// STAGE 1 REGISTER  — cuts the critical path
// -------------------------------------------------------------------
reg [PROD_WIDTH:0]      mac_result_r;
reg                     mac_sign_r;
reg signed [Bs+es+1:0]  final_scale_r;
reg                     inf_acc_r, zero_acc_r;
reg                     stage1_valid;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mac_result_r   <= 0;
        mac_sign_r     <= 0;
        final_scale_r  <= 0;
        inf_acc_r      <= 0;
        zero_acc_r     <= 0;
        stage1_valid   <= 0;
    end else begin
        if (start && !stage1_valid) begin
            mac_result_r  <= mac_result_c;
            mac_sign_r    <= mac_sign_c;
            final_scale_r <= final_scale_c;
            inf_acc_r     <= inf_acc;
            zero_acc_r    <= zero_acc;
            stage1_valid  <= 1;
        end else if (!start) begin
            stage1_valid  <= 0;
        end
    end
end

// -------------------------------------------------------------------
// STAGE 2 COMBINATIONAL: normalize + pack + shift + SINGLE round
// -------------------------------------------------------------------
wire [Bs:0] lod_out;
LOD_N #(.N(PROD_WIDTH+1)) lod_norm (
    .in(mac_result_r), .out(lod_out)
);

wire [Bs:0]             shift_left  = PROD_WIDTH - lod_out;
wire [PROD_WIDTH:0]     mac_norm    = (mac_result_r == 0) ? 0 :
                                      (mac_result_r[PROD_WIDTH] ? mac_result_r
                                      : (mac_result_r << shift_left));
wire signed [Bs+es+1:0] mac_scale_n = (mac_result_r == 0) ? 0 :
                                      (mac_result_r[PROD_WIDTH]
                                          ? (final_scale_r + 1)
                                          : (final_scale_r - shift_left));

wire [es-1:0] exp_final;
wire [Bs:0]   regime_final;

reg_exp_op #(.es(es),.Bs(Bs)) regime_extract (
    .exp_o(mac_scale_n[es+Bs:0]),
    .e_o(exp_final),
    .r_o(regime_final)
);

wire [2*N-1+3:0] packed_val = {
    {N{~mac_scale_n[es+Bs+1]}},
    mac_scale_n[es+Bs+1],
    exp_final,
    mac_norm[PROD_WIDTH:PROD_WIDTH-(N-es-1)+1],
    mac_norm[PROD_WIDTH-(N-es-1):PROD_WIDTH-(N-es-1)-1],
    |mac_norm[PROD_WIDTH-(N-es-1)-2:0]
};

wire [3*N-1+3:0] shifted;
DSR_right_N_S #(.N(3*N+3),.S(Bs+1)) regime_shift (
    .a({packed_val,{N{1'b0}}}),
    .b(regime_final[Bs] ? {{Bs{1'b1}}} : regime_final[Bs:0]),
    .c(shifted)
);

// SINGLE Round-to-Nearest-Even (same logic as posit_add in PEnormal.v)
wire L   = shifted[N+4];
wire G   = shifted[N+3];
wire R   = shifted[N+2];
wire St  = |shifted[N+1:0];
wire ulp = (G & (R | St)) | (L & G & ~(R | St));

wire [N:0] rounded_sum;
add_N #(.N(N)) rounder (
    .a(shifted[2*N-1+3:N+3]),
    .b({{(N-1){1'b0}},ulp}),
    .c(rounded_sum)
);

wire [N-1:0] rounded_val  = (regime_final < N-es-2) ?
                             rounded_sum[N-1:0] : shifted[2*N-1+3:N+3];
wire [N-1:0] final_result = mac_sign_r ? -rounded_val : rounded_val;

// -------------------------------------------------------------------
// STAGE 2 REGISTER: output
// -------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        out  <= 0; inf <= 0; zero <= 0; done <= 0;
    end else begin
        if (stage1_valid && !done) begin
            if (inf_acc_r) begin
                out  <= {1'b1,{(N-1){1'b0}}};
                inf  <= 1; zero <= 0;
            end else if (zero_acc_r || mac_result_r == 0) begin
                out  <= 0; inf <= 0; zero <= 1;
            end else begin
                out  <= {mac_sign_r, final_result[N-1:1]};
                inf  <= 0; zero <= 0;
            end
            done <= 1;
        end else if (!start) begin
            done <= 0;
        end
    end
end

endmodule


// =============================================================================
// HELPER MODULES — copied exactly from PEnormal.v, unchanged
// =============================================================================

module mantissa_mac_debug #(
    parameter WIDTH = 4
)(
    input  wire             clk,
    input  wire             rst_n,
    input  wire             start,
    input  wire [WIDTH-1:0] a,
    input  wire [WIDTH-1:0] b,
    output reg [2*WIDTH-1:0] product,
    output reg               done
);
localparam NUM_NIBBLES = (WIDTH + 3) / 4;
reg [1:0]        state;
reg [3:0]        i, j;
reg [2*WIDTH-1:0] accumulator;

function [3:0] get_nibble;
    input [WIDTH-1:0] value;
    input integer     index;
    integer start_bit;
    reg [3:0] result;
    integer b;
    begin
        start_bit = index * 4;
        result = 4'b0;
        for (b = 0; b < 4; b = b + 1) begin
            if (start_bit + b < WIDTH) result[b] = value[start_bit + b];
            else                       result[b] = 1'b0;
        end
        get_nibble = result;
    end
endfunction

wire [7:0] partial;
assign partial = get_nibble(a, i) * get_nibble(b, j);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state <= 0; accumulator <= 0; product <= 0;
        done <= 0; i <= 0; j <= 0;
    end else begin
        case (state)
            2'd0: begin
                done <= 0;
                if (start) begin accumulator<=0; i<=0; j<=0; state<=2'd1; end
            end
            2'd1: begin
                accumulator <= accumulator + (partial << ((i+j)*4));
                if (j < NUM_NIBBLES-1) begin
                    j <= j + 1;
                end else begin
                    j <= 0;
                    if (i < NUM_NIBBLES-1) i <= i + 1;
                    else                   state <= 2'd2;
                end
            end
            2'd2: begin product <= accumulator; done <= 1; state <= 2'd0; end
        endcase
    end
end
endmodule

module data_extract_v1(in, rc, regime, exp, mant);
function [31:0] log2;
input reg [31:0] value;
    begin value=value-1;
    for(log2=0;value>0;log2=log2+1) value=value>>1; end
endfunction
parameter N=16; parameter Bs=log2(N); parameter es=2;
input [N-1:0] in; output rc;
output [Bs-1:0] regime; output [es-1:0] exp; output [N-es-1:0] mant;
wire [N-1:0] xin=in;
assign rc=xin[N-2];
wire [N-1:0] xin_r=rc?~xin:xin;
wire [Bs-1:0] k;
LOD_N #(.N(N)) xinst_k(.in({xin_r[N-2:0],rc^1'b0}),.out(k));
assign regime=rc?k-1:k;
wire [N-1:0] xin_tmp;
DSR_left_N_S #(.N(N),.S(Bs)) ls(.a({xin[N-3:0],2'b0}),.b(k),.c(xin_tmp));
assign exp=xin_tmp[N-1:N-es]; assign mant=xin_tmp[N-es-1:0];
endmodule

module add_N_Cin(a,b,cin,c);
parameter N=10; input [N:0] a,b; input cin; output [N:0] c;
assign c=a+b+cin; endmodule

module add_N(a,b,c);
parameter N=10; input [N-1:0] a,b; output [N:0] c;
assign c={1'b0,a}+{1'b0,b}; endmodule

module reg_exp_op(exp_o,e_o,r_o);
parameter es=3; parameter Bs=5;
input [es+Bs+1:0] exp_o; output [es-1:0] e_o; output [Bs:0] r_o;
assign e_o=exp_o[es-1:0];
wire [es+Bs:0] exp_oN_tmp;
conv_2c #(.N(es+Bs)) uut_conv_2c1(~exp_o[es+Bs:0],exp_oN_tmp);
wire [es+Bs:0] exp_oN=exp_o[es+Bs+1]?exp_oN_tmp[es+Bs:0]:exp_o[es+Bs:0];
assign r_o=(~exp_o[es+Bs+1]||(|(exp_oN[es-1:0])))?exp_oN[es+Bs:es]+1:exp_oN[es+Bs:es];
endmodule

module conv_2c(a,c);
parameter N=10; input [N:0] a; output [N:0] c;
assign c=a+1'b1; endmodule

module DSR_left_N_S(a,b,c);
parameter N=16; parameter S=4;
input [N-1:0] a; input [S-1:0] b; output [N-1:0] c;
wire [N-1:0] tmp [S-1:0];
assign tmp[0]=b[0]?a<<7'd1:a;
genvar i;
generate
    for(i=1;i<S;i=i+1) begin:loop_blk
        assign tmp[i]=b[i]?tmp[i-1]<<2**i:tmp[i-1];
    end
endgenerate
assign c=tmp[S-1]; endmodule

module DSR_right_N_S(a,b,c);
parameter N=16; parameter S=4;
input [N-1:0] a; input [S-1:0] b; output [N-1:0] c;
wire [N-1:0] tmp [S-1:0];
assign tmp[0]=b[0]?a>>7'd1:a;
genvar i;
generate
    for(i=1;i<S;i=i+1) begin:loop_blk
        assign tmp[i]=b[i]?tmp[i-1]>>2**i:tmp[i-1];
    end
endgenerate
assign c=tmp[S-1]; endmodule

module LOD_N(in,out);
function [31:0] log2;
    input reg [31:0] value;
    begin value=value-1;
    for(log2=0;value>0;log2=log2+1) value=value>>1; end
endfunction
parameter N=64; parameter S=log2(N);
input [N-1:0] in; output [S-1:0] out;
wire vld; LOD #(.N(N)) l1(in,out,vld);
endmodule

module LOD(in,out,vld);
function [31:0] log2;
    input reg [31:0] value;
    begin value=value-1;
    for(log2=0;value>0;log2=log2+1) value=value>>1; end
endfunction
parameter N=64; parameter S=log2(N);
input [N-1:0] in; output [S-1:0] out; output vld;
generate
    if(N==2) begin assign vld=|in; assign out=~in[1]&in[0]; end
    else if(N&(N-1)) LOD #(1<<S) LOD({in,{((1<<S)-N){1'b0}}},out,vld);
    else begin
        wire [S-2:0] out_l,out_h; wire out_vl,out_vh;
        LOD #(N>>1) l(in[(N>>1)-1:0],out_l,out_vl);
        LOD #(N>>1) h(in[N-1:N>>1],out_h,out_vh);
        assign vld=out_vl|out_vh;
        assign out=out_vh?{1'b0,out_h}:{out_vl,out_l};
    end
endgenerate
endmodule
