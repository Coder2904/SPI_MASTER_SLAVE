`timescale 1ns/1ps
`default_nettype none

module spi_master #(
    parameter WIDTH   = 8,
    parameter CLK_DIV = 4
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             start,
    input  wire             cpol,
    input  wire             cpha,
    input  wire [WIDTH-1:0] tx_data,
    output reg  [WIDTH-1:0] rx_data,
    output wire             busy,
    output reg              done,
    output reg              sclk,
    output reg              mosi,
    input  wire             miso,
    output reg              cs_n
);
    localparam DW = (CLK_DIV > 1) ? $clog2(CLK_DIV) : 1;
    localparam BW = $clog2(WIDTH) + 1;
    localparam EW = $clog2(2*WIDTH) + 1;

    initial begin
        if (WIDTH < 2 || CLK_DIV < 1) begin
            $display("spi_master: need WIDTH >= 2 and CLK_DIV >= 1");
            $finish;
        end
    end

    localparam [2:0] S_IDLE = 3'd0,    // waiting for start; sclk idles at CPOL, cs_n high
                     S_SETUP = 3'd1,   // cs_n low, wait one half period (=> one full period before 1st edge)
                     S_XFER  = 3'd2,   // 2*WIDTH sclk edges
                     S_HOLD  = 3'd3,   // one half period after the last edge, cs_n still low
                     S_GAP   = 3'd4;   // cs_n high for one half period, then done

    reg [2:0]       state;
    reg [DW-1:0]    div_cnt;
    localparam [31:0] DIV_LAST = CLK_DIV - 1;
    wire            tick = (div_cnt == DIV_LAST[DW-1:0]);       // one pulse per half sclk period
 
    reg             pend;                                   // one remembered start
    reg [WIDTH-1:0] pend_data;
    reg             cpha_q;                                 // CPHA, frozen for the frame (CPOL is implicit in the sclk level)
    reg [WIDTH-1:0] tx_frame;                               // the byte being sent (latched copy)
    reg [BW-1:0]    tx_idx;                                 // next bit of tx_frame to launch
    reg [WIDTH-1:0] rx_shift;
    reg [EW-1:0]    edge_cnt;

    wire            go        = pend | start;
    wire [WIDTH-1:0] load_data = pend ? pend_data : tx_data;
    assign busy = (state != S_IDLE);

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            state    <= S_IDLE;
            div_cnt  <= {DW{1'b0}};
            // mid-frame reset: raise cs_n FIRST; sclk returns to idle one cycle later (S_IDLE),
            // so the slave never sees a clock edge coincide with the cs_n rise
            if (!(state == S_SETUP || state == S_XFER || state == S_HOLD || state == S_GAP)) sclk <= cpol;
            mosi     <= 1'b0;
            cs_n     <= 1'b1;
            rx_data  <= {WIDTH{1'b0}};
            rx_shift <= {WIDTH{1'b0}};
            tx_frame <= {WIDTH{1'b0}};
            tx_idx   <= {BW{1'b0}};
            edge_cnt <= {EW{1'b0}};
            pend     <= 1'b0;
            pend_data<= {WIDTH{1'b0}};
            cpha_q   <= 1'b0;
        end else begin
            if (start && busy) begin                        // remember ONE start that arrives mid-frame
                pend      <= 1'b1;
                pend_data <= tx_data;
            end

            if (state == S_IDLE) div_cnt <= {DW{1'b0}};
            else                 div_cnt <= tick ? {DW{1'b0}} : div_cnt + 1'b1;

            case (state)
            //------------------------------------------------------------------
            S_IDLE: begin
                sclk <= cpol;                               // idle level follows CPOL while idle
                if (go) begin
                    pend     <= 1'b0;
                    cpha_q   <= cpha;
                    tx_frame <= load_data;                  // latch: later tx_data changes are ignored
                    rx_shift <= {WIDTH{1'b0}};
                    edge_cnt <= {EW{1'b0}};
                    cs_n     <= 1'b0;
                    if (!cpha) begin                        // CPHA=0: MSB must be on MOSI before edge 0
                        mosi   <= load_data[WIDTH-1];
                        tx_idx <= 1;
                    end else begin                          // CPHA=1: first bit is launched by edge 0
                        mosi   <= 1'b0;
                        tx_idx <= 0;
                    end
                    state <= S_SETUP;
                end
            end
            //------------------------------------------------------------------
            S_SETUP: if (tick) state <= S_XFER;
            //------------------------------------------------------------------
            S_XFER: if (tick) begin
                sclk     <= ~sclk;
                edge_cnt <= edge_cnt + 1'b1;
                if (!edge_cnt[0]) begin                     // ---- leading edge
                    if (!cpha_q) rx_shift <= {rx_shift[WIDTH-2:0], miso};   // CPHA=0: sample
                    else begin                                              // CPHA=1: launch
                        mosi   <= tx_frame[WIDTH-1-tx_idx];
                        tx_idx <= tx_idx + 1'b1;
                    end
                end else begin                              // ---- trailing edge
                    if (cpha_q) rx_shift <= {rx_shift[WIDTH-2:0], miso};    // CPHA=1: sample
                    else if (edge_cnt != 2*WIDTH - 1) begin                 // CPHA=0: launch next bit
                        mosi   <= tx_frame[WIDTH-1-tx_idx];
                        tx_idx <= tx_idx + 1'b1;
                    end
                end
                if (edge_cnt == 2*WIDTH - 1) state <= S_HOLD;
            end
            //------------------------------------------------------------------
            S_HOLD: if (tick) begin
                cs_n    <= 1'b1;                            // only now, a half period after the last edge
                rx_data <= rx_shift;
                state   <= S_GAP;
            end
            //------------------------------------------------------------------
            S_GAP: if (tick) begin
                state <= S_IDLE;
                done  <= 1'b1;
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
