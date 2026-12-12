# M1B 雙發射 CPU 的 latch 時序改善與 SVT 功耗

2026-12-12。沿用[前一階段](latch.md)的 64-bit fetch、雙發射、相同記憶體延遲與各六個 PVT 角落。本階段在合成後網表進行局部 ECO。未更動 CPU RTL、預設組態、時脈週期數或 debug 介面。

## 選型

- 持續運算優先時，選 `RF_LATCH=1 IBUF_LATCH=0`。在本次 100 MHz 取樣中，0.8 V 執行功耗最低，比全 FF 減少 4.11%。此組態沿用前一次時序結果，未套用本次 LVT hold 改善。
- 重視 SVT 面積、WFI 或停鐘漏電時，可選 `RF_LATCH=1 IBUF_LATCH=1`。時序改善版相對全 FF 的 0.8 V 執行功耗降低 2.46%，停鐘漏電降低 6.18%。兩種 latch 都開時，SVT PC 加法器 ECO 使執行功耗增加 0.42 µW，換得最差週期縮短 36 ps。
- 若系統只在這次的執行與持續供鐘 WFI 兩種狀態間切換，忽略進出成本，0.8 V 下兩者平均功耗相等的執行占比約 17%。執行占比更高時，RF 單開較省電。含停鐘或不同工作負載時須重新加權。

## 時序

| 雙 latch 組態 | 最差週期 | 最差角頻率 | 最小 hold |
|---|---:|---:|---:|
| LVT 原版 | 1.738 ns | 575.37 MHz | 0.037 ps |
| LVT 改善版 | 1.737 ns | 575.71 MHz | 10.237 ps |
| SVT 原版 | 6.211 ns | 161.00 MHz | 20.289 ps |
| SVT 改善版 | 6.175 ns | 161.94 MHz | 20.289 ps |

LVT 在兩個快角額外以 40 ps hold uncertainty 篩選，合併原 30 ps 報告，在 reset guard 後的網表重新插入 97 個 D 端延遲單元，原版為 18 個。另調整 CSR debug 解碼與讀回路徑上五個元件的驅動能力。驗收時恢復原本 30 ps hold、80 ps setup uncertainty。最慢角仍受 dm_acc_regno 到 dm_acc_rdata 的組合邏輯限制。1 ps 差距只達搜尋解析度，主要收益為 hold 餘裕。

SVT 將 X 級 PC 加立即數進位鏈上的 30 個 FA1D1 換成 FA1OPTCD1。SS 0.72 V −40°C 的最慢路徑已移至 RF latch → second_alu → 分支預測器 → next PC。下一步宜先核對這條路徑的讀取多工、第二條指令的加法器與重導向，再決定是否調整 RTL。

12 組改善版的最短通過週期均未比雙 latch 原版增加。每組均檢查再短 1 ps 的失敗端點。仍有 max transition、max fanout、min capacitance 違例。使用理想時脈與零線負載，未做 APR、CTS、SPEF、形式等價或 scan/ATPG 簽核。ECO 後的面積未重新計算。

## SVT 功耗估計

整核 TT 25°C，單位 µW。WFI 保持 100 MHz 輸入，停鐘則由測試平台在 WFI 後停止輸入時脈。外部 ROM、SRAM、SoC 與實體時脈樹未計入。

| 組態 | 0.8 V 執行 | WFI | 停鐘 | 0.9 V 執行 | WFI | 停鐘 |
|---|---:|---:|---:|---:|---:|---:|
| 全 FF | 571.25 | 101.23 | 11.982 | 742.51 | 133.13 | 17.587 |
| RF latch | 547.78 | 102.25 | 11.392 | 711.78 | 134.37 | 16.746 |
| 雙 latch | 556.77 | 100.31 | 11.240 | 723.41 | 131.85 | 16.523 |
| 雙 latch 改善版 | 557.19 | 100.32 | 11.242 | 723.95 | 131.85 | 16.527 |

0.8 V 執行期間，RF 單開讓 RF 模組從 79.1 降至 56.5 µW。再開 IBUF 時，整個 fetch64 模組從 85.0 增至 95.2 µW。此數字包括對齊與控制，無法單獨歸因於儲存元件。後續可拆看寫入取樣 FF、ICG、metadata 及資料匯流排的切換活動。

VCS 零延遲閘級模擬使用同一份 CoreMark ROM，暖機 20,000 拍後取樣 50,000 拍。WFI 與停鐘各取樣 10 µs。PrimeTime 讀入 SAIF，24 組報告的 nets 皆為 100% 檔案標註。兩份改善網表均通過冷暖重置。四份 SVT 與改善版 LVT 的執行樣本均在第 70,000 拍到達 PC 0x2db2，累計 5,575 次寫入，PC 簽章為 0x9b6cb2dfa9036faa。這是取樣估計，未涵蓋完整 CoreMark 或延遲造成的毛刺功耗。

## 本機重播

本機 `build/latch28/next/` 包含 `sta.csv`、`power.csv`、`analysis.tar.gz`、四份快角報告、兩份 reset guard 輸入及兩份改善輸出。這些檔案不進版控。從 M1B 根目錄使用全新的輸出路徑執行下列指令。

```bash
dir=build/latch28/next
eco=flow/asic/reference/latch_eco.py
python3 "$eco" lvt "$dir/lvt-guarded.v" "$dir/replay-lvt.v" "$dir"/ff*-*ps.rpt
python3 "$eco" svt "$dir/svt-guarded.v" "$dir/replay-svt.v"
cmp "$dir/replay-lvt.v" "$dir/lvt.v"
cmp "$dir/replay-svt.v" "$dir/svt.v"
```

腳本核對輸入與輸出 SHA-256，限定本次 DC mapping。重新合成時需重新選取端點與元件，依 [ECO 說明](../flow/asic/reference/ECO.md) 重跑 STA 和閘級驗證。此腳本只更新 Verilog 網表，不更新 DDC。
