`timescale 1ns/1ps
`default_nettype none

module spi_slave #(
    parameter WIDTH = 8
) (
    input  wire             rst,
    input  wire             sclk,
    input  wire             cpol,
    input  wire             cpha,
    input  wire             mosi,
    output wire             miso,
    input  wire             cs_n,
    output reg  [WIDTH-1:0] rx_data,
    input  wire [WIDTH-1:0] tx_data,
    output wire             data_valid
);
    localparam CW = $clog2(WIDTH + 1);              // counters run 0 .. WIDTH

    initial begin
        if (WIDTH < 2) begin $display("spi_slave: need WIDTH >= 2"); $finish; end
    end

    wire samp_clk  = sclk ^ cpol ^ cpha;            // posedge = sample, negedge = shift
    wire frame_rst = rst | cs_n;                    // frame state is held in reset while cs_n is high

    //--------------------------------------------------------------------------
    // Receive: shift in on every sample edge until WIDTH bits are in
    //--------------------------------------------------------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    reg [WIDTH-1:0] rx_sh;                          // top bit is shifted out unused: rx_data takes {rx_sh[W-2:0], mosi}
    /* verilator lint_on UNUSEDSIGNAL */
    reg [CW-1:0]    rbit;                           // bits sampled in this frame (saturates at WIDTH)

    always @(posedge samp_clk or posedge frame_rst) begin
        if (frame_rst) begin
            rx_sh <= {WIDTH{1'b0}};
            rbit  <= {CW{1'b0}};
        end else if (rbit != WIDTH) begin
            rx_sh <= {rx_sh[WIDTH-2:0], mosi};
            rbit  <= rbit + 1'b1;
        end
    end

    // The byte is published only by the sample edge of its LAST bit
    reg set_tog;                                    // toggles once per completed byte
    always @(posedge samp_clk or posedge rst) begin
        if (rst) begin
            rx_data <= {WIDTH{1'b0}};
            set_tog <= 1'b0;
        end else if (!cs_n && rbit == WIDTH - 1) begin
            rx_data <= {rx_sh[WIDTH-2:0], mosi};
            set_tog <= ~set_tog;
        end
    end

    // data_valid = "a byte completed since the current frame started"
    reg snap;                                       // set_tog as it was when the frame started
    always @(negedge cs_n or posedge rst) begin
        if (rst) snap <= 1'b0;
        else     snap <= set_tog;
    end
    assign data_valid = (set_tog != snap);

    //--------------------------------------------------------------------------
    // Transmit: tx_data latched at frame start, one bit per shift edge
    //--------------------------------------------------------------------------
    reg [WIDTH-1:0] tx_hold;
    always @(negedge cs_n or posedge rst) begin
        if (rst) tx_hold <= {WIDTH{1'b0}};
        else     tx_hold <= tx_data;
    end

    reg [CW-1:0] tcnt;                              // shift edges seen in this frame (saturates)
    always @(negedge samp_clk or posedge frame_rst) begin
        if (frame_rst)           tcnt <= {CW{1'b0}};
        else if (tcnt != WIDTH)  tcnt <= tcnt + 1'b1;
    end

    // CPHA=0: bit k is on MISO after k shift edges (bit 0 right after cs_n falls).
    // CPHA=1: the first shift edge (leading edge) launches bit 0, so index = shifts-1.
    wire [CW-1:0] tidx_raw = cpha ? ((tcnt == 0) ? {CW{1'b0}} : tcnt - 1'b1) : tcnt;
    wire [CW-1:0] tidx     = (tidx_raw > WIDTH - 1) ? (WIDTH - 1) : tidx_raw;

    assign miso = cs_n ? 1'b0 : tx_hold[WIDTH-1-tidx];
endmodule

`default_nettype wire
