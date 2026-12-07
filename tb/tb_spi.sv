`timescale 1ns/1ps

module tb;
    parameter WIDTH   = 8;
    parameter CLK_DIV = 4;
    parameter N_RANDOM = 1500;

    localparam W  = WIDTH;
    localparam D  = CLK_DIV;
    localparam T  = 10;                       // clk period in ns
    localparam HP = 20;                       // half sclk period of the bit-banged master (ns)
    localparam QN = 8192;

    //--------------------------------------------------------------------------
    // M/S pair
    //--------------------------------------------------------------------------
    reg              clk = 1'b0;
    reg              rst = 1'b0;               // starts low, pulsed high: gives async resets a real edge
    reg              start = 1'b0, cpol = 1'b0, cpha = 1'b0;
    reg  [W-1:0]     m_tx = 0, s_tx = 0;
    wire [W-1:0]     m_rx, s_rx;
    wire             busy, done, sclk, mosi, miso, cs_n, s_valid;
    always #(T/2) clk = ~clk;

    spi_master #(.WIDTH(W), .CLK_DIV(D)) m (
        .clk(clk), .rst(rst), .start(start), .cpol(cpol), .cpha(cpha), .tx_data(m_tx),
        .rx_data(m_rx), .busy(busy), .done(done), .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n));

    spi_slave #(.WIDTH(W)) s (
        .rst(rst), .sclk(sclk), .cpol(cpol), .cpha(cpha), .mosi(mosi), .miso(miso), .cs_n(cs_n),
        .rx_data(s_rx), .tx_data(s_tx), .data_valid(s_valid));

    //--------------------------------------------------------------------------
    // Bit-banged bench slave (SB)
    //--------------------------------------------------------------------------
    reg          b_sclk = 1'b0, b_mosi = 1'b0, b_cs_n = 1'b1, b_cpol = 1'b0, b_cpha = 1'b0;
    reg  [W-1:0] b_tx = 0;
    wire         b_miso, b_valid;
    wire [W-1:0] b_rx;
    spi_slave #(.WIDTH(W)) sb (
        .rst(rst), .sclk(b_sclk), .cpol(b_cpol), .cpha(b_cpha), .mosi(b_mosi), .miso(b_miso),
        .cs_n(b_cs_n), .rx_data(b_rx), .tx_data(b_tx), .data_valid(b_valid));

    //--------------------------------------------------------------------------
    // Bookkeeping
    //--------------------------------------------------------------------------
    integer errors = 0, checks = 0, seed = 1, wave = -1;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    task fail(input [8*80-1:0] msg);
        begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t %0s", $time, msg); end
    endtask

    // xorshift32 driven by tasks (each call is its own statement: same sequence in every simulator)
    reg [31:0] xs = 32'h2545F491;
    integer    rv;
    reg [31:0] rv32;
    task rn(input integer n);   begin xs = xs ^ (xs << 13); xs = xs ^ (xs >> 17); xs = xs ^ (xs << 5); rv = xs % n; end endtask
    task rn32;                  begin xs = xs ^ (xs << 13); xs = xs ^ (xs >> 17); xs = xs ^ (xs << 5); rv32 = xs; end endtask

    //--------------------------------------------------------------------------
    // Expectation queue + frame counters
    //--------------------------------------------------------------------------
    reg [W-1:0] q_m [0:QN-1];                  // byte the master sends  (slave must receive)
    reg [W-1:0] q_s [0:QN-1];                  // byte the slave sends   (master must receive)
    integer q_wr = 0, q_mon = 0, q_chk = 0;
    integer n_frames [0:3];
    integer n_pend = 0, n_chain = 0, n_midchg = 0, n_aborts [0:3], n_extra = 0, n_bb_full = 0;
    integer min_cs_gap = 1000000;
    initial begin n_frames[0]=0; n_frames[1]=0; n_frames[2]=0; n_frames[3]=0; n_aborts[0]=0; n_aborts[1]=0; n_aborts[2]=0; n_aborts[3]=0; end

    task push_exp(input [W-1:0] mtx, input [W-1:0] stx);
        begin q_m[q_wr % QN] = mtx; q_s[q_wr % QN] = stx; q_wr = q_wr + 1; end
    endtask

    //--------------------------------------------------------------------------
    // Independent protocol monitor on the M/S wires
    //--------------------------------------------------------------------------
    reg          rst_gap_skip = 1'b0;
    reg          mon_armed = 1'b0, frame_on = 1'b0, mon_abort_ok = 1'b0, mon_en = 1'b0, have_rise = 1'b0;
    reg  [W-1:0] mon_m2s = 0, mon_s2m = 0;
    integer      mon_edges = 0, mon_samples = 0, snap_samples = 0;
    time         t_cs_fall = 0, t_cs_rise = 0, t_last_edge = 0, t_mosi_chg = 0, t_miso_chg = 0, t_mode_chg = 0, prev_ev = 0;
    reg          leading, is_sample, samp_rising;

    always @(cpol or cpha) t_mode_chg = $time;
    always @(mosi) t_mosi_chg = $time;
    always @(miso) t_miso_chg = $time;

    always @(negedge cs_n) if (mon_armed) begin
        t_cs_fall = $time; frame_on = 1'b1; mon_edges = 0; mon_samples = 0;
        if (have_rise && !rst_gap_skip) begin
            if (($time - t_cs_rise) < D*T) fail("cs_n high time shorter than half an sclk period");
            if (($time - t_cs_rise) < min_cs_gap) min_cs_gap = $time - t_cs_rise;
        end
        n_frames[{cpol, cpha}] = n_frames[{cpol, cpha}] + 1;
        if (q_mon >= q_wr) begin mon_en = 1'b0; fail("frame started with no scheduled transfer"); end
        else begin mon_en = 1'b1; mon_m2s = q_m[q_mon % QN]; mon_s2m = q_s[q_mon % QN]; q_mon = q_mon + 1; end
    end

    always @(posedge cs_n) if (mon_armed && frame_on) begin
        frame_on = 1'b0; t_cs_rise = $time; have_rise = 1'b1; rst_gap_skip = mon_abort_ok; snap_samples = mon_samples;
        if (!mon_abort_ok) begin
            checks = checks + 3;
            if (mon_edges != 2*W)                          fail("frame did not contain exactly 2*WIDTH sclk edges");
            if (($time - t_last_edge) < D*T)               fail("cs_n rose less than a half period after the last edge");
            if (($time - t_cs_fall) != (2*W + 2)*D*T)      fail("cs_n low time != (2*WIDTH+2) half periods");
        end
    end

    always @(sclk) if (mon_armed) begin
        if (cs_n) begin
            checks = checks + 1;
            if (($time - t_mode_chg) > 4*T && !mon_abort_ok) fail("sclk edge while cs_n is high");
        end else if (frame_on) begin
            checks = checks + 4;
            if (mon_edges == 0) begin
                if (($time - t_cs_fall) < 2*D*T) fail("first sclk edge less than one sclk period after cs_n fell");
                if (sclk !== ~cpol)              fail("leading edge is not away from the CPOL idle level");
            end else begin
                if (($time - t_last_edge) != D*T) fail("sclk edge spacing != half period");
            end
            leading     = (mon_edges % 2 == 0);
            is_sample   = (leading == !cpha);
            samp_rising = ~(cpol ^ cpha);                       // the mode table, derived independently of the RTL
            if (is_sample !== ((sclk === 1'b1) == samp_rising)) fail("sample-edge polarity differs from the mode table");
            if (is_sample) begin
                prev_ev = (mon_edges == 0) ? t_cs_fall : t_last_edge;
                if (t_mosi_chg > prev_ev) fail("MOSI changed after the shift edge (unstable at sample edge)");
                if (t_miso_chg > prev_ev) fail("MISO changed after the shift edge (unstable at sample edge)");
                if (mon_en && mon_samples < W) begin
                    checks = checks + 2;
                    if (mosi !== mon_m2s[W-1-mon_samples]) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t MOSI bit %0d = %b, expected %b (mode %0d)", $time, mon_samples, mosi, mon_m2s[W-1-mon_samples], {cpol,cpha}); end
                    if (miso !== mon_s2m[W-1-mon_samples]) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t MISO bit %0d = %b, expected %b (mode %0d)", $time, mon_samples, miso, mon_s2m[W-1-mon_samples], {cpol,cpha}); end
                end
                mon_samples = mon_samples + 1;
            end
            mon_edges = mon_edges + 1; t_last_edge = $time;
        end
    end

    // master-side handshake monitor + per-frame result checker (sampled at the clock edge)
    reg done_q = 1'b0;
    always @(posedge clk) if (mon_armed) begin
        checks = checks + 3;
        if (done && done_q)  fail("done is longer than one clock");
        if (done && busy)    fail("done and busy are both high");
        if (!busy && !cs_n)  fail("cs_n low while master is not busy");
        if (!busy && !done && q_chk < q_mon && !mon_abort_ok) fail("busy dropped before done while a frame is outstanding");
        if (done) begin
            checks = checks + 3;
            if (q_chk >= q_wr) fail("done with no scheduled transfer");
            else begin
                if (m_rx !== q_s[q_chk % QN]) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t master rx_data = %h, expected %h (mode %0d)", $time, m_rx, q_s[q_chk % QN], {cpol,cpha}); end
                if (s_rx !== q_m[q_chk % QN]) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t slave  rx_data = %h, expected %h (mode %0d)", $time, s_rx, q_m[q_chk % QN], {cpol,cpha}); end
                if (s_valid !== 1'b1)         fail("slave data_valid not set after a complete frame");
                q_chk = q_chk + 1;
            end
        end
        done_q <= done;
    end

    // idle level of sclk (cs_n high, mode settled)
    always @(posedge clk) if (mon_armed && cs_n && ($time - t_mode_chg) > 4*T && !busy && !mon_abort_ok) begin
        checks = checks + 1;
        if (sclk !== cpol) fail("sclk is not at the CPOL idle level while idle");
    end

    //--------------------------------------------------------------------------
    // Drivers
    //--------------------------------------------------------------------------
    task do_reset;
        begin
            @(negedge clk); rst = 1'b1; repeat (3) @(negedge clk); rst = 1'b0; repeat (2) @(negedge clk);
        end
    endtask

    task set_mode(input [1:0] md);                // {CPOL, CPHA}; only when idle
        begin
            while (busy) @(negedge clk);
            @(negedge clk); {cpol, cpha} = md; t_mode_chg = $time; repeat (4) @(negedge clk);
        end
    endtask

    task start_pulse;
        begin start = 1'b1; @(negedge clk); start = 1'b0; end
    endtask

    task wait_done;                               // returns at the negedge after the done pulse
        integer c;
        begin
            c = 0; @(posedge clk);
            while (!done) begin
                @(posedge clk); c = c + 1;
                if (c > (2*W + 12) * D * 8 + 400) begin fail("timeout waiting for done"); $finish; end
            end
            @(negedge clk);
        end
    endtask

    task xfer(input [W-1:0] mtx, input [W-1:0] stx);          // one complete transfer from idle
        begin
            while (busy) @(negedge clk);
            m_tx = mtx; s_tx = stx; push_exp(mtx, stx);
            start_pulse; wait_done;
        end
    endtask

    // patterns that exercise every bit position and both bit orders
    function [W-1:0] pat(input integer i);
        reg [W-1:0] a;
        begin
            a = {(W/8 + 1){8'hA5}};
            case (i)
                0: pat = a;
                1: pat = ~a;
                2: pat = {W{1'b0}};
                3: pat = {W{1'b1}};
                4: pat = {{(W-1){1'b0}}, 1'b1};                  // only LSB set
                5: pat = {1'b1, {(W-1){1'b0}}};                  // only MSB set
                6: pat = {(W/2 + 1){2'b01}};
                default: pat = {(W/2 + 1){2'b10}};
            endcase
        end
    endfunction

    //--------------------------------------------------------------------------
    // Bit-banged master driving SB (clock-less slave test)
    //--------------------------------------------------------------------------
    // Runs one frame with `nedges` sclk edges, then raises cs_n. Checks, with the slave
    // seeing NO clock other than sclk: MISO bit at every sample edge, data_valid timing,
    // and after cs_n rises: rx_data / data_valid for complete vs partial frames.
    task bb_frame(input [1:0] md, input [W-1:0] mbyte, input [W-1:0] sbyte, input integer nedges);
        integer e, samples, launched;
        reg [W-1:0] prev_rx;
        reg lead;
        begin
            prev_rx = b_rx;
            {b_cpol, b_cpha} = md; b_sclk = b_cpol; b_tx = sbyte; b_mosi = 1'b0;
            #60;                                                  // mode settles while cs_n is high
            if (!b_cpha) b_mosi = mbyte[W-1];                     // CPHA=0: MSB on MOSI before the first edge
            b_cs_n = 1'b0;
            #1; checks = checks + 1;
            if (b_valid !== 1'b0) fail("SB: data_valid not cleared at frame start");
            #(3*HP);                                              // >= one sclk period of setup
            samples = 0; launched = (!b_cpha) ? 1 : 0;
            for (e = 0; e < nedges; e = e + 1) begin
                b_sclk = ~b_sclk;
                lead = (e % 2 == 0);
                if (lead == !b_cpha) begin                        // sample edge
                    checks = checks + 1;
                    if (samples < W && b_miso !== sbyte[W-1-samples]) begin
                        errors = errors + 1;
                        $display("  [TB-CHECK FAIL] @%0t SB MISO bit %0d = %b expected %b (mode %0d)", $time, samples, b_miso, sbyte[W-1-samples], md);
                    end
                    samples = samples + 1;
                    #1; checks = checks + 1;
                    if (b_valid !== (samples >= W)) begin
                        errors = errors + 1;
                        $display("  [TB-CHECK FAIL] @%0t SB data_valid=%b after %0d samples (mode %0d)", $time, b_valid, samples, md);
                    end
                    #(HP - 1);
                end else begin                                    // shift edge: master launches the next bit
                    if (launched < W) begin b_mosi = mbyte[W-1-launched]; launched = launched + 1; end
                    #HP;
                end
            end
            b_cs_n = 1'b1;                                        // <- abrupt (or normal) end of frame
            #5;
            checks = checks + 2;
            if (samples >= W) begin
                if (b_valid !== 1'b1) fail("SB: complete frame lost its data_valid after cs_n rose");
                if (b_rx !== mbyte)   begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t SB rx_data = %h expected %h (mode %0d, %0d edges)", $time, b_rx, mbyte, md, nedges); end
            end else begin
                if (b_valid !== 1'b0) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t SB data_valid=1 for a PARTIAL frame (mode %0d, %0d edges)", $time, md, nedges); end
                if (b_rx !== prev_rx) begin errors = errors + 1; $display("  [TB-CHECK FAIL] @%0t SB rx_data changed to %h by a PARTIAL frame (mode %0d, %0d edges, was %h)", $time, b_rx, md, nedges, prev_rx); end
            end
            #20; b_sclk = b_cpol; #HP;                            // sclk back to idle
        end
    endtask

    //--------------------------------------------------------------------------
    // Test sequence
    //--------------------------------------------------------------------------
    integer e0, i, j, k, md, n, len, style, r2, gap, off;
    reg [W-1:0] a_m, a_s, last_m;
    integer q_save;

    task test_header(input [8*100-1:0] name);
        begin $display("---- %0s", name); end
    endtask

    initial begin
        if ($value$plusargs("seed=%d", seed)) ;
        xs = 32'h2545F491 ^ (seed * 32'h9E3779B1); if (xs == 0) xs = 1;
        if ($value$plusargs("wave=%d", wave)) ;
        $display("==== tb_spi : WIDTH=%0d CLK_DIV=%0d (f_sclk = f_clk/%0d) seed=%0d ====", W, D, 2*D, seed);
        if (wave >= 0) begin
            $dumpfile($sformatf("sim/spi_mode%0d.vcd", wave)); $dumpvars(0, tb);
        end
        #3; rst = 1'b1; repeat (3) @(negedge clk); rst = 1'b0; repeat (3) @(negedge clk);
        mon_armed = 1'b1;

        if (wave >= 0) begin
            set_mode(wave[1:0]);
            xfer(pat(0), ~pat(0) ^ {W{1'b1}} ^ 8'h96);             // labelled transfer: master A5.., slave different
            repeat (6) @(negedge clk);
            $display("waveform written: sim/spi_mode%0d.vcd (CPOL=%0d CPHA=%0d)", wave, wave[1], wave[0]);
            $finish;
        end

        // T0 ------------------------------------------------------------------
        test_header("T0  reset state: cs_n high, sclk idle, not busy, no done");
        e0 = errors; checks = checks + 5;
        if (cs_n !== 1'b1 || sclk !== cpol || busy !== 1'b0 || done !== 1'b0 || mosi !== 1'b0) fail("reset state wrong");
        $display("     %s", (errors == e0) ? "PASS" : "FAIL");

        // T1..T4: one labelled test per mode --------------------------------------
        for (md = 0; md < 4; md = md + 1) begin
            case (md)
                0: test_header("T1  MODE 0  (CPOL=0, CPHA=0): idle low,  sample rising,  shift falling");
                1: test_header("T2  MODE 1  (CPOL=0, CPHA=1): idle low,  shift rising,   sample falling");
                2: test_header("T3  MODE 2  (CPOL=1, CPHA=0): idle high, sample falling, shift rising");
                3: test_header("T4  MODE 3  (CPOL=1, CPHA=1): idle high, shift falling,  sample rising");
            endcase
            e0 = errors;
            set_mode(md);
            for (i = 0; i < 8; i = i + 1) xfer(pat(i), pat(7 - i));
            for (i = 0; i < 12; i = i + 1) begin rn32; a_m = rv32; rn32; a_s = rv32; xfer(a_m, a_s); end
            $display("     %s  (%0d frames, all bytes both directions, monitor clean)", (errors == e0) ? "PASS" : "FAIL", 20);
        end

        // T5 ------------------------------------------------------------------
        test_header("T5  runtime mode switching on the SAME instance (no reset between modes)");
        e0 = errors;
        for (i = 0; i < 40; i = i + 1) begin
            rn(4); set_mode(rv); rn32; a_m = rv32; rn32; a_s = rv32; xfer(a_m, a_s);
        end
        $display("     %s", (errors == e0) ? "PASS" : "FAIL");

        // T6 ------------------------------------------------------------------
        for (style = 0; style < 2; style = style + 1) begin
            if (style == 0) test_header("T6a back-to-back: next start in the SAME cycle the done pulse is visible");
            else            test_header("T6b back-to-back: next start issued WHILE BUSY (pending start)");
            e0 = errors;
            for (md = 0; md < 4; md = md + 1) begin
                set_mode(md);
                if (style == 0) begin
                    rn32; a_m = rv32; rn32; a_s = rv32;
                    m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s); start_pulse;
                    for (i = 0; i < 12; i = i + 1) begin
                        while (!done) @(negedge clk);                      // done visible: start in this very cycle
                        rn32; a_m = rv32; rn32; a_s = rv32;
                        m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s);
                        start = 1'b1; @(negedge clk); start = 1'b0; n_chain = n_chain + 1;
                    end
                    wait_done;
                end else begin
                    rn32; a_m = rv32; rn32; a_s = rv32;
                    m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s); start_pulse;
                    for (i = 0; i < 12; i = i + 1) begin
                        while (!(busy && !m.pend)) @(negedge clk);        // frame running, pending slot free
                        repeat (2) @(negedge clk);
                        rn32; a_m = rv32; rn32; a_s = rv32;
                        m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s); start_pulse; n_pend = n_pend + 1;
                        m_tx = ~a_m;                                       // changing it afterwards must not matter
                    end
                    while (busy || m.pend) @(negedge clk);
                    wait_done_if_pending;
                end
            end
            $display("     %s  (min cs_n high time seen: %0d ns, half period = %0d ns)", (errors == e0) ? "PASS" : "FAIL", min_cs_gap, D*T);
        end

        // T6c ------------------------------------------------------------------
        test_header("T6c start issued in the GAP state (cs_n already high, done not yet pulsed) is accepted");
        e0 = errors;
        for (md = 0; md < 4; md = md + 1) begin
            set_mode(md);
            for (i = 0; i < 6; i = i + 1) begin
                rn32; a_m = rv32; rn32; a_s = rv32;
                m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s); start_pulse;
                while (m.state != 3'd4) @(negedge clk);                  // S_GAP
                rn32; a_m = rv32; rn32; a_s = rv32;
                m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s); start_pulse; n_pend = n_pend + 1;
                while (busy) @(negedge clk);
                repeat (2) @(negedge clk);
                while (busy) @(negedge clk);
            end
        end
        $display("     %s", (errors == e0) ? "PASS" : "FAIL");

        // T7 ------------------------------------------------------------------
        test_header("T7  tx_data changed MID-transfer (master AND slave): byte in flight unaffected");
        e0 = errors;
        for (md = 0; md < 4; md = md + 1) begin
            set_mode(md);
            for (off = 0; off < (2*W + 3)*D - 3; off = off + ((D > 1) ? D/2 + 1 : 1)) begin
                rn32; a_m = rv32; rn32; a_s = rv32;
                while (busy) @(negedge clk);
                m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s);
                start_pulse;
                repeat (off) @(negedge clk);
                m_tx = ~a_m ^ 8'h5A; s_tx = ~a_s ^ 8'hC3; n_midchg = n_midchg + 1;   // new values appear mid-frame
                wait_done;
            end
            // and the NEXT frame picks the new values up
            xfer(m_tx, s_tx);
        end
        $display("     %s  (%0d mid-frame changes)", (errors == e0) ? "PASS" : "FAIL", n_midchg);

        // T8 ------------------------------------------------------------------
        test_header("T8  cs_n deasserted ABRUPTLY mid-transfer: slave discards the partial byte");
        e0 = errors;
        for (md = 0; md < 4; md = md + 1) begin
            for (len = 0; len < 2*W; len = len + 1) begin          // every possible partial edge count
                rn32; a_m = rv32; rn32; a_s = rv32;
                if (a_m == b_rx) a_m = ~a_m;                       // make sure a bad latch would be visible
                bb_frame(md, a_m, a_s, len);                       // aborted frame
                n_aborts[md] = n_aborts[md] + 1;
                rn32; a_m = rv32; rn32; a_s = rv32;
                bb_frame(md, a_m, a_s, 2*W);                       // next frame must be perfectly normal
                n_bb_full = n_bb_full + 1;
            end
        end
        $display("     %s  (%0d aborted frames: every edge count 0..%0d in every mode, each followed by a good frame)", (errors == e0) ? "PASS" : "FAIL", n_aborts[0]+n_aborts[1]+n_aborts[2]+n_aborts[3], 2*W-1);

        // T8b ----------------------------------------------------------------
        test_header("T8b master reset (rst) in the middle of a frame at every phase");
        e0 = errors;
        for (md = 0; md < 4; md = md + 1) begin
            set_mode(md);
            for (off = 1; off < (2*W + 3)*D; off = off + ((D > 1) ? D - 1 : 2)) begin
                rn32; a_m = rv32; rn32; a_s = rv32;
                while (busy) @(negedge clk);
                last_m = s_rx;
                m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s);
                mon_abort_ok = 1'b1; q_save = q_wr;
                start_pulse; repeat (off) @(negedge clk);
                rst = 1'b1; @(negedge clk); rst = 1'b0;               // abort
                repeat (3) @(negedge clk);
                checks = checks + 4;
                if (cs_n !== 1'b1 || busy !== 1'b0 || sclk !== cpol) fail("master not idle after reset mid-frame");
                // rst is shared with the slave: its async reset clears rx_data and data_valid
                if (s_valid !== 1'b0) fail("slave data_valid set after a reset-aborted frame");
                if (s_rx !== {W{1'b0}}) fail("slave rx_data not cleared by reset");
                q_chk = q_mon;                                          // aborted frame consumed its expectation
                mon_abort_ok = 1'b0;
                repeat (2) @(negedge clk);
                rn32; a_m = rv32; rn32; a_s = rv32; xfer(a_m, a_s);     // and the next frame is normal
            end
        end
        $display("     %s", (errors == e0) ? "PASS" : "FAIL");

        // T9 ------------------------------------------------------------------
        test_header("T9  extra sclk edges beyond WIDTH inside one frame are ignored");
        e0 = errors;
        for (md = 0; md < 4; md = md + 1) begin
            rn32; a_m = rv32; rn32; a_s = rv32;
            bb_frame(md, a_m, a_s, 6*W + 2); n_extra = n_extra + 1;
        end
        $display("     %s", (errors == e0) ? "PASS" : "FAIL");

        // T10 -----------------------------------------------------------------
        test_header("T10 constrained-random: modes, start styles, idle gaps, mid-frame tx changes");
        e0 = errors;
        for (n = 0; n < N_RANDOM; n = n + 1) begin
            rn(4); set_mode(rv);
            rn32; a_m = rv32; rn32; a_s = rv32;
            while (busy) @(negedge clk);
            m_tx = a_m; s_tx = a_s; push_exp(a_m, a_s);
            start_pulse;
            rn(100);
            if (rv < 30) begin rn((2*W + 3)*D); repeat (rv) @(negedge clk); rn32; m_tx = rv32; rn32; s_tx = rv32; n_midchg = n_midchg + 1; end
            wait_done;
            rn(100); if (rv < 40) begin rn(20); repeat (rv) @(negedge clk); end
        end
        $display("     %s  (%0d random frames)", (errors == e0) ? "PASS" : "FAIL", N_RANDOM);

        // final ---------------------------------------------------------------
        repeat (10) @(negedge clk);
        checks = checks + 1;
        if (q_chk != q_wr || q_mon != q_wr) begin errors = errors + 1; $display("  [TB-CHECK FAIL] scheduled=%0d seen_by_monitor=%0d completed=%0d", q_wr, q_mon, q_chk); end

        $display("---- coverage / statistics");
        $display("     frames per mode (0,1,2,3)      : %0d / %0d / %0d / %0d", n_frames[0], n_frames[1], n_frames[2], n_frames[3]);
        $display("     aborted frames per mode        : %0d / %0d / %0d / %0d", n_aborts[0], n_aborts[1], n_aborts[2], n_aborts[3]);
        $display("     start-in-done-cycle chains     : %0d   pending (start-while-busy) : %0d", n_chain, n_pend);
        $display("     mid-frame tx_data changes      : %0d   extra-edge frames          : %0d", n_midchg, n_extra);
        $display("     min cs_n high gap observed     : %0d ns (spec: >= half sclk period = %0d ns)", min_cs_gap, D*T);
        $display("     frame = (2*WIDTH+3)*CLK_DIV = %0d clk from start to done; sclk = clk/%0d", (2*W+3)*D, 2*D);
        if (n_frames[0] == 0 || n_frames[1] == 0 || n_frames[2] == 0 || n_frames[3] == 0 || n_pend == 0 || n_chain == 0) begin
            errors = errors + 1; $display("  [TB-CHECK FAIL] a coverage bin was never hit");
        end
        $display("====================================================================");
        $display(" checks executed : %0d", checks);
        $display(" errors          : %0d", errors);
        if (errors == 0) $display(" RESULT: ALL TESTS PASSED");
        else             $display(" RESULT: FAILED");
        $display("====================================================================");
        $finish;
    end

    // after the pending-start chain: let the last frame finish
    task wait_done_if_pending;
        begin
            repeat (2) @(negedge clk);
            while (busy) @(negedge clk);
        end
    endtask

    initial begin
        #(2_000_000_000);
        $display("  [TB-CHECK FAIL] watchdog timeout");
        $finish;
    end
endmodule
