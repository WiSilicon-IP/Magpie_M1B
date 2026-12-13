// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Free requests, comparator outcomes, reset, backpressure and test mode.
module fv_guard #(parameter integer OFFSET=2)(
    input wire clk, rst_free, active, compare_en, divergence, req, checked_req, bus_gnt,
    input wire [68:0] payload, checked_payload
);
    reg init=1;
    wire resetn=!init && rst_free;
    wire cpu_gnt, bus_req, fault, blocked;
    wire [68:0] bus_payload;
    m1b_dcls_guard #(.OFFSET(OFFSET)) dut (.*);
    reg outstanding, denied, previous_hold;
    reg [68:0] approved, last;
    reg [OFFSET:0] history;
    reg [68:0] snapshot;
    always @(posedge clk) begin
        init <= 0;
        if (!resetn) begin
            outstanding <= 0;
            denied <= 0;
            previous_hold <= 0;
            history <= 0;
        end else begin
            history <= {history[OFFSET-1:0], dut.state==0 && active && req && !denied && !divergence};
            if (dut.state==0 && active && req) snapshot <= payload;
            if (history[OFFSET] && compare_en && checked_req && req &&
                checked_payload==snapshot && payload==snapshot && !divergence && !denied) begin
                outstanding <= 1;
                approved <= checked_payload;
            end
            if (bus_req && bus_gnt) outstanding <= 0;
            if (divergence || fault) denied <= 1;
            previous_hold <= bus_req && !bus_gnt;
            last <= bus_payload;
            G01: assert(bus_req == outstanding);
            G02: assert(!bus_req || bus_payload==approved);
            G03: assert(!previous_hold || (bus_req && bus_payload==last));
            G04: assert(!denied || blocked);
            G05: assert(!denied || !bus_req || previous_hold);
            G06: assert(cpu_gnt == (bus_req && bus_gnt));
            G07: assert(!dut.checking || history[OFFSET]);
            G08: assert(!dut.checking || req && checked_req &&
                        payload==snapshot && checked_payload==snapshot || fault);
            C01: cover(previous_hold && cpu_gnt);
            C02: cover(denied && blocked && !bus_req);
            C03: cover(dut.checking && !divergence && fault);
            C04: cover(cpu_gnt && bus_payload[36]);
            C05: cover(cpu_gnt && !bus_payload[36]);
        end
        G09: assert(resetn || !(bus_req || cpu_gnt));
    end
endmodule
