# P2a 雙指令 aligner

從 repository 根目錄執行：

```sh
dv/cpu/unit/align2/run.sh
```

腳本使用 Verilator 執行 `--lint-only -Wall`，再建置並執行 C++17 testbench。
lint、建置或比對失敗均傳回非零狀態。建置結果位於 `build/p2/align2/`。RTL 位於 `rtl/p2/align2.v`。

## 介面

| 訊號 | 約定 |
| --- | --- |
| `clk`, `resetn`, `flush` | 上升緣更新。低有效同步 reset 或 redirect 的 `flush` 清除 cursor 與 residue，並在當拍遮蔽輸入及輸出握手。 |
| `block_valid`, `block_ready` | 上升緣兩者同時成立時，fetch queue 移除 head。只要尚未握手或 flush，producer 就需保持有效 head 和所有 metadata 穩定，即使部分指令已被消費。 |
| `block_pc[31:3]`, `block_data[63:0]` | 8-byte 對齊位址的高 29 位元。slot 0 為 `block_data[15:0]`，之後依位址遞增。完整輸出 PC 為 byte address。 |
| `block_start[1:0]` | 第一個可用 halfword slot。一般循序區塊為 0，reset 後的第一個區塊、redirect 或預測目標區塊使用目標 PC 的 `[2:1]`。入口之前的預測 slot 會被略過。 |
| `block_pred_taken`, `block_pred_slot`, `block_pred_len32`, `block_pred_target` | 每區塊最多一筆預測，歸屬於涵蓋該 slot 的指令。目標為完整 byte address。BTB 的長度提示用於判斷預測跨界是否應有 tail，指令解碼長度由低半字 `[1:0]` 決定。 |
| `block_tail` | 預測跨界後的循序區塊，僅 slot 0 用於補齊，忽略該區塊的入口與預測。沒有 residue 時直接釋放 tail，以處理 BTB 長度過期而多取的 tail。 |
| `out_valid[1:0]`, `take_count[1:0]` | lane 0 較舊。每拍接受 valid 前綴中的 0、1 或 2 條，請求量超過 valid 數時取其上限。未被接受的指令會再提供，必要時由 lane 1 移到 lane 0。 |
| `out_pc{0,1}`, `out_raw{0,1}`, `out_is16`, `out_pred_taken`, `out_pred_target{0,1}` | 每 lane 的 PC、raw bits、長度與預測。16-bit 指令的 raw 高半字清零。僅在 lane valid 時使用指令欄位，且僅在 taken 時使用 prediction target。 |
| `out_bad_span[1:0]` | 該 lane 提供重取 PC，valid 為 0。先消費所有較舊指令，再對 fault PC 發出停用預測的重取及 flush。fault 成為最舊項目時會保留 head，等候 flush。 |

預測截斷涵蓋現有 `fetch.v` 的 `hi_v` 概念。taken 指令完成後，同一
block 的後續半字都被丟棄，lane 0 taken 時也會遮蔽 lane 1。一般跨界保留
slot 3 的低半字，從相鄰循序 block 的 slot 0 補齊，並可同拍輸出由 slot 1
開始的下一條指令。如果續半字所在 slot 0 有預測，該預測歸屬於跨界指令。
預測跨界則以 `block_tail` 銜接，並保留原區塊的 prediction target。

若 slot 3 是預測 taken 的 32-bit 指令，而 BTB 長度提示為 16-bit，就回報
`bad_span`。已有 residue 時，若下一個有效 entry 的位址或 tail metadata
不符合，亦回報 `bad_span`，避免從錯誤路徑拼接指令。相鄰位址以 32-bit
模數運算。等候下一個 entry 時允許輸入氣泡。

每拍的對齊視窗包含一個 queue head 和一個 residue。即使 lane 0 後已到
block 尾端，下一個區塊也要等 head 移除後才會提供。fetch queue 負責
predicted target 的取指順序、redirect 清除及過期 response 的處理。
由 `out_bad_span` 或對齊輸出產生的 redirect 需經暫存後回到 `flush`，
因為 `flush` 會在同拍遮蔽這些輸出。

## 驗證與時序

C++ 參考模型逐條解碼每個 block 成為指令清單，再套用每拍的消費及 flush。
testbench 比對所有有效 lane，包含 stalled lane，並另外計算已消費的指令數。
隨機測試涵蓋 16/32-bit 混合、預測位置、偶數與奇數 slot redirect、輸入
氣泡和 0/1/2 條消費。定向測試另涵蓋 stale BTB 長度、tail 丟棄、
`bad_span`、PC wrap、residue 等候與清除、以及部分消費後的 flush。
M1A 原型歷史結果。Verilator 5.040 的 `--lint-only -Wall` 為 0 warnings。定向測試比對 30 條已消費
指令，4 個隨機 seeds（1、23、2026、65537）合計比對 1,040,004 條。

650–700 MHz 的週期約為 1.54–1.43 ns。RTL 平行產生四個 slot 的 length、
prediction 與 raw 候選，PC 以位址串接產生。主要時序風險在 queue read 後，
lane 0 的下一個 slot 選擇還會驅動 lane 1 的 raw mux 與 valid gating。
residue 路徑另有 29-bit 遞增和相鄰位址比較。返回 queue 的 ready 路徑
則經過 valid、take 遮罩與 successor 選擇。若 F/X 前沿用現有 RVC 展開，
還需納入兩個 lane 的解碼與 F/X setup。可在整合時評估將相鄰 block 位址
預先存入 residue state、平行預算 lane 1 選擇，或在 queue 寫入時預解碼。
此處的時序評估來自 RTL 結構，尚待整合後的 TSMC28 STA。
