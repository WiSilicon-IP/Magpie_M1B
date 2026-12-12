// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// bus_sb_pkg.sv -- reference model, stimulus generator, scoreboard and
//                  functional coverage for the bus-line testbenches
// -----------------------------------------------------------------------------
// The model knows the system address map (region table). Every region is
// either a memory (axi_mem_slave, optional SLVERR window) or an APB window
// behind axi2apb (16 x 4 KB slots, NSLV populated, offset >= 0xF00 SLVERR).
// Unmapped -> DECERR. Stimulus runs in phases: inside a phase no word written
// by one transaction is touched by any other, so the expected data is fixed
// when the transaction is generated, whatever the interconnect ordering.
// =============================================================================
`ifndef BUS_SB_PKG_SV
`define BUS_SB_PKG_SV

package bus_sb_pkg;
    import axi_tb_pkg::*;

    typedef enum { R_MEM, R_APB } rkind_e;

    class region_t;
        string       name;
        rkind_e      kind;
        logic [31:0] base;
        logic [31:0] size;
        logic [31:0] err_lo, err_hi;   // R_MEM SLVERR window (absolute)
        int          nslv;             // R_APB populated slots
        int          weight;
        int          idx;              // slave index (coverage)
        function new(string n, rkind_e k, logic [31:0] b, logic [31:0] s, int w, int i,
                     logic [31:0] elo = 32'hFFFF_FFFF, logic [31:0] ehi = 0, int ns = 0);
            name = n; kind = k; base = b; size = s; weight = w; idx = i;
            err_lo = elo; err_hi = ehi; nslv = ns;
        endfunction
        function bit hit(logic [31:0] a);
            return (a >= base) && (a - base < size);
        endfunction
    endclass

    class bus_model;
        region_t     regions[$];
        logic [31:0] holes[$];          // unmapped addresses used for DECERR tests
        int          hole_weight = 4;
        logic [7:0]  shadow[logic [31:0]];
        bit          wr_words[logic [31:0]], rd_words[logic [31:0]];
        int          n_mst = 1;
        // per-master reachable slave indices (region.idx bits); absent = all
        bit [31:0]   conn[int];
        int          id_max = 3;
        int          max_len = 255;
        int unsigned n_checked = 0, n_fail = 0, n_beats = 0;

        // ----- coverage sample variables -----
        bit          cv_wr;
        int          cv_burst, cv_size, cv_len, cv_resp, cv_slave, cv_mst, cv_lat;

        covergroup cg_txn(int nsb, int nm);
            option.per_instance = 1;
            dir:   coverpoint cv_wr    { bins rd = {0}; bins wr = {1}; }
            burst: coverpoint cv_burst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; }
            size:  coverpoint cv_size  { bins b1 = {0}; bins b2 = {1}; bins b4 = {2}; }
            len:   coverpoint cv_len   { bins single = {0}; bins l2_4 = {[1:3]};
                                         bins l5_8 = {[4:7]}; bins l9_16 = {[8:15]};
                                         bins long = {[16:255]}; }
            resp:  coverpoint cv_resp  { bins okay = {0}; bins slverr = {2}; bins decerr = {3}; }
            slave: coverpoint cv_slave { bins s[] = {[-1:nsb-1]}; }
            mst:   coverpoint cv_mst   { bins m[] = {[0:nm-1]}; }
            dir_x_burst_x_len: cross dir, burst, len {
                // FIXED is limited to 16 beats, WRAP to 2/4/8/16
                ignore_bins fixed_long = binsof(burst.fixed) && binsof(len.long);
                ignore_bins wrap_single = binsof(burst.wrap) && binsof(len.single);
                ignore_bins wrap_long   = binsof(burst.wrap) && binsof(len.long);
            }
            dir_x_size:  cross dir, size;
            dir_x_resp:  cross dir, resp;
            mst_x_slave: cross mst, slave;
        endgroup

        // nsb: number of slave-coverage bins (region idx + APB slot), nm: masters
        function new(int nsb = 1, int nm = 1);
            n_mst  = nm;
            cg_txn = new(nsb, nm);
        endfunction

        // ---------------- address map queries ----------------
        function region_t find(logic [31:0] a);
            foreach (regions[i]) if (regions[i].hit(a)) return regions[i];
            return null;
        endfunction

        function logic [1:0] beat_resp(logic [31:0] a);
            region_t r = find(a);
            if (r == null) return DECERR;
            if (r.kind == R_APB) begin
                if (((a - r.base) >> 12) >= r.nslv) return DECERR;
                if (a[11:0] >= 12'hF00)             return SLVERR;
                return OKAY;
            end
            if (a >= r.err_lo && a <= r.err_hi)     return SLVERR;
            return OKAY;
        endfunction

        function logic [7:0] rd_byte(logic [31:0] a);
            return shadow.exists(a) ? shadow[a] : default_byte(a);
        endfunction

        // ---------------- stimulus ----------------
        function void new_phase();
            wr_words.delete();
            rd_words.delete();
        endfunction

        function bit words_free(axi_txn t);
            for (int i = 0; i <= t.len; i++) begin
                logic [31:0] w = beat_addr(t.addr, t.len, t.size, t.burst, i) & ~32'h3;
                if (wr_words.exists(w)) return 0;
                if (t.is_wr && rd_words.exists(w)) return 0;
            end
            return 1;
        endfunction

        function void mark_words(axi_txn t);
            for (int i = 0; i <= t.len; i++) begin
                logic [31:0] w = beat_addr(t.addr, t.len, t.size, t.burst, i) & ~32'h3;
                if (t.is_wr) wr_words[w] = 1; else rd_words[w] = 1;
            end
        endfunction

        // >= 0: every address of the current phase goes to this region
        // (stresses same-target outstanding limit and arbitration)
        int only_region = -1;

        function logic [31:0] region_addr(region_t g);
            logic [31:0] span = (g.kind == R_APB) ? 32'h1000 * (g.nslv + 1) : g.size;
            if (span > g.size) span = g.size;
            // bias towards the first 512 bytes of a 4 KB page and the
            // SLVERR window so that collisions and errors both happen
            case ($urandom_range(3))
                0: return g.base + $urandom_range(span - 1);
                1: return g.base + ($urandom_range((span >> 12) - 1) << 12) + $urandom_range(511);
                2: return g.base + ($urandom_range((span >> 12) - 1) << 12) + 12'hEE0 + $urandom_range(12'h11F);
                default: return g.base + $urandom_range((span < 4096 ? span : 4096) - 1);
            endcase
        endfunction

        function logic [31:0] pick_addr();
            int tot = hole_weight, r, acc;
            if (only_region >= 0) return region_addr(regions[only_region]);
            foreach (regions[i]) tot += regions[i].weight;
            r = $urandom_range(tot - 1);
            acc = 0;
            foreach (regions[i]) begin
                acc += regions[i].weight;
                if (r < acc) return region_addr(regions[i]);
            end
            return holes[$urandom_range(holes.size() - 1)] + $urandom_range(255);
        endfunction

        function axi_txn gen(int mst, bit force_dir = 0, bit dir = 0);
            axi_txn t;
            for (int tries = 0; tries < 200; tries++) begin
                int lsel;
                logic [31:0] first, last_b, nbytes;
                t = new();
                t.mst   = mst;
                t.is_wr = force_dir ? dir : $urandom_range(1);
                t.id    = $urandom_range(id_max);
                t.prot  = $urandom_range(7);
                t.size  = $urandom_range(2);
                case ($urandom_range(9))
                    0, 1:    t.burst = FIXED;
                    2, 3, 4: t.burst = WRAP;
                    default: t.burst = INCR;
                endcase
                lsel = $urandom_range(19);
                if (lsel < 6)        t.len = 0;
                else if (lsel < 11)  t.len = $urandom_range(3, 1);
                else if (lsel < 15)  t.len = $urandom_range(7, 4);
                else if (lsel < 18)  t.len = $urandom_range(15, 8);
                else                 t.len = $urandom_range(max_len < 16 ? 15 : max_len, 16);
                if (t.burst == FIXED && t.len > 15) t.len = 15;
                if (t.burst == WRAP) begin
                    case ($urandom_range(3)) 0: t.len = 1; 1: t.len = 3; 2: t.len = 7; default: t.len = 15; endcase
                end
                t.addr = pick_addr();
                nbytes = 32'd1 << t.size;
                if (t.burst == WRAP) t.addr = t.addr & ~(nbytes - 1);
                if (t.burst == INCR) begin
                    first  = t.addr & ~(nbytes - 1);
                    last_b = first + nbytes * (t.len + 1) - 1;
                    if ((first >> 12) != (last_b >> 12))
                        t.len = ((32'h1000 - (first & 32'hFFF)) / nbytes) - 1;
                end
                if (words_free(t)) break;
                t = null;
            end
            if (t == null) return null;
            mark_words(t);
            // write data / strobes
            if (t.is_wr) begin
                for (int i = 0; i <= t.len; i++) begin
                    logic [31:0] ba = beat_addr(t.addr, t.len, t.size, t.burst, i);
                    logic [3:0] lanes = beat_lanes(ba, t.size);
                    logic [3:0] s = lanes;
                    if ($urandom_range(7) == 0) s = lanes & 4'($urandom());
                    t.wdata.push_back($urandom());
                    t.wstrb.push_back(s);
                end
            end
            expect_txn(t);
            return t;
        endfunction

        // ---------------- expectation (updates the shadow for writes) ------
        function void expect_txn(axi_txn t);
            logic [1:0] worst = OKAY;
            region_t r0 = find(t.addr);
            bit dec = (beat_resp(t.addr) == DECERR) ||
                      (r0 != null && conn.exists(t.mst) && !conn[t.mst][r0.idx]);
            for (int i = 0; i <= t.len; i++) begin
                logic [31:0] ba = beat_addr(t.addr, t.len, t.size, t.burst, i);
                logic [1:0]  br = dec ? DECERR : beat_resp(ba);
                if (t.is_wr) begin
                    if (br == OKAY) begin
                        for (int b = 0; b < 4; b++)
                            if (t.wstrb[i][b]) shadow[{ba[31:2], 2'b00} + b] = t.wdata[i][8*b +: 8];
                    end
                    if (br == DECERR || (br == SLVERR && worst != DECERR)) worst = br;
                end else begin
                    logic [31:0] d;
                    for (int b = 0; b < 4; b++) d[8*b +: 8] = rd_byte({ba[31:2], 2'b00} + b);
                    t.exp_rdata.push_back(d);
                    t.exp_rmask.push_back(br == OKAY ? beat_lanes(ba, t.size) : 4'b0000);
                    t.exp_rresp.push_back(br);
                end
            end
            t.exp_bresp = worst;
        endfunction

        // ---------------- check + coverage ----------------
        function void check(axi_txn t, int lat_cycles = 0);
            bit ok = 1;
            string msg = "";
            region_t r = find(t.addr);
            n_checked++;
            if (t.is_wr) begin
                if (t.bresp !== t.exp_bresp) begin
                    ok = 0;
                    msg = $sformatf("BRESP %s exp %s", resp_s(t.bresp), resp_s(t.exp_bresp));
                end
            end else begin
                for (int i = 0; i <= t.len; i++) begin
                    n_beats++;
                    if (t.rresp[i] !== t.exp_rresp[i]) begin
                        ok = 0;
                        msg = {msg, $sformatf(" beat%0d RRESP %s exp %s", i,
                                              resp_s(t.rresp[i]), resp_s(t.exp_rresp[i]))};
                    end
                    for (int b = 0; b < 4; b++)
                        if (t.exp_rmask[i][b] && t.rdata[i][8*b +: 8] !== t.exp_rdata[i][8*b +: 8]) begin
                            ok = 0;
                            msg = {msg, $sformatf(" beat%0d lane%0d got %02h exp %02h", i, b,
                                                  t.rdata[i][8*b +: 8], t.exp_rdata[i][8*b +: 8])};
                        end
                end
            end
            if (!ok) begin
                n_fail++;
                $error("SCOREBOARD %s :%s", t.sprint(), msg);
            end
            // coverage
            cv_wr    = t.is_wr;
            cv_burst = t.burst;
            cv_size  = t.size;
            cv_len   = t.len;
            cv_resp  = t.is_wr ? t.exp_bresp : t.exp_rresp[0];
            cv_slave = (r == null) ? -1 :
                       (r.kind == R_APB) ? r.idx + int'((t.addr - r.base) >> 12) : r.idx;
            cv_mst   = t.mst;
            cv_lat   = lat_cycles;
            cg_txn.sample();
        endfunction
    endclass

endpackage

`endif
