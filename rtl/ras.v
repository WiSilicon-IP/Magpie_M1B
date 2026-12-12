// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// ras.v — Return Address Stack (8-entry circular, saturating count)
// -----------------------------------------------------------------------------
// 設計：
//   - 8 個槽位的環狀儲存；ptr 為下一個寫入槽（3-bit，自然 wrap），
//     count 為有效項數（0..8，飽和），兩者分開記錄。
//   - Push：EX 偵測到 JAL ra 時 push 返回位址（pc+4 或 C.JAL 的 pc+2）。
//   - Pop：IF pre-decode 偵測到 RET 且 ras_valid 時 pop。
//   - ras_valid = (count != 0)。呼叫端以 ras_valid 判斷能否預測，不再用
//     ras_top != 0（舊作法會把合法的零位址當成空）。
//
// 行為：
//   - Reset：ptr = 0、count = 0（空）。
//   - Push：stack[ptr] ← push_val；ptr ← ptr+1；count ← min(count+1, 8)。
//     滿時覆寫最舊的一項，top 仍是剛 push 的值（修正舊版缺陷：3-bit ptr
//     在第 8 次 push 後回到 0，整個 stack 看起來是空的）。
//   - Pop：count != 0 時 ptr ← ptr-1、count ← count-1；空時 no-op。
//   - 同拍 push + pop：core 中 push 來自 EX（較舊的 JAL ra），pop 來自
//     IF（較新的 RET），程式順序是「先 push 再 pop」，淨效果為 stack 不變
//     （ptr、count、內容都不動）。舊版的「取代 top」會蓋掉呼叫者的返回位址。
//     這一拍 RET 用的是舊 top，預測錯會由 EX/MEM 的一般恢復路徑修正。
//
// 已知限制（效能，非正確性）：IF 的 pop 可能發生在錯路徑上，沒有回復機制；
// 預測錯誤由 MEM redirect 修正，只影響效能。
// =============================================================================

`include "def.vh"

module ras (
    input             clk,
    input             resetn,

    // ---- Predict read (combinational) ----
    output     [31:0] ras_top,         // 目前 stack top（ras_valid=0 時為 0）
    output            ras_valid,       // stack 非空

    // ---- Push/Pop control (synchronous) ----
    input             push,            // 1 = end of this cycle push
    input      [31:0] push_val,
    input             pop              // 1 = end of this cycle pop
);

    localparam DEPTH    = 8;
    localparam PTR_BITS = 3;
    localparam CNT_BITS = 4;

    reg [31:0]         stack [0:DEPTH-1];
    reg [PTR_BITS-1:0] ptr;            // 下一個寫入槽
    reg [CNT_BITS-1:0] count;          // 有效項數，0..DEPTH

    wire [PTR_BITS-1:0] top_idx = ptr - 3'd1;
    assign ras_valid = (count != {CNT_BITS{1'b0}});
    assign ras_top   = ras_valid ? stack[top_idx] : 32'h0;

    integer i;
    always @(posedge clk) begin
        if (!resetn) begin
            ptr   <= {PTR_BITS{1'b0}};
            count <= {CNT_BITS{1'b0}};
            for (i = 0; i < DEPTH; i = i + 1) stack[i] <= 32'h0;
        end else if (push && !pop) begin
            stack[ptr] <= push_val;
            ptr        <= ptr + 3'd1;                        // wrap：滿時覆寫最舊項
            if (count != DEPTH[CNT_BITS-1:0]) count <= count + 4'd1;
        end else if (pop && !push) begin
            if (ras_valid) begin
                ptr   <= ptr - 3'd1;
                count <= count - 4'd1;
            end
        end
        // push && pop：先 push 再 pop，stack 不變
    end

endmodule
