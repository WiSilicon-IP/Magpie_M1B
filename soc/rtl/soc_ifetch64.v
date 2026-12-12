// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// One pipelined read for local wide memory, two ordered reads elsewhere.
// A granted block always completes, including after a CPU redirect.
module soc_ifetch64 #(
    parameter NATIVE = 0,
    parameter FLASH_XIP = 0,
    parameter [31:0] ROM_MASK = 32'hffffc000,
    parameter [31:0] SRAM_MASK = 32'hfffe0000
) (
    input clk, resetn,
    input req, input [31:0] addr,
    output gnt, valid, output [63:0] data, output [1:0] err,
    output bus_req, output [31:0] bus_addr,
    input bus_gnt, bus_valid, bus_err,
    input [31:0] bus_data, rom_hi, ram_hi
);
    localparam IDLE=3'd0, LOW=3'd1, HIGH_REQ=3'd2, HIGH=3'd3, DENY=3'd4;
    reg [2:0] state;
    reg [31:0] upper_addr, lower;
    reg lower_error, ram_q;
    wire rom = (addr & ROM_MASK) == 0;
    wire ram = (addr & SRAM_MASK) == 32'h20000000;
    wire allowed = rom || ram || (FLASH_XIP != 0 && addr[31:24] == 8'h30);
    wire wide = NATIVE != 0 && (rom || ram);
    assign bus_req = (state == IDLE && req && allowed) || state == HIGH_REQ;
    assign bus_addr = state == HIGH_REQ ? upper_addr : addr;
    assign gnt = state == IDLE && req && (!allowed || bus_gnt);
    // Native responses return the next cycle, including on the cycle a new
    // slow or denied request is accepted. No slow transaction can overtake.
    assign valid = state == DENY || ((state == IDLE || state == HIGH) && bus_valid);
    assign err = state == DENY ? 2'b11 : state == HIGH ?
                 {bus_err,lower_error} : {2{bus_err}};
    assign data = state == HIGH ? {bus_data,lower} :
                  {ram_q ? ram_hi : rom_hi,bus_data};
    always @(posedge clk) begin
        if (!resetn) begin
            state <= IDLE;
            ram_q <= 0;
        end else case (state)
            IDLE: if (gnt) begin
                ram_q <= ram;
                if (!allowed) state <= DENY;
                else if (!wide) begin
                    upper_addr <= addr + 32'd4;
                    state <= LOW;
                end
            end
            LOW: if (bus_valid) begin
                lower <= bus_data;
                lower_error <= bus_err;
                state <= HIGH_REQ;
            end
            HIGH_REQ: if (bus_gnt) state <= HIGH;
            HIGH: if (bus_valid) state <= IDLE;
            default: state <= IDLE;
        endcase
    end
endmodule
