# M1B 第二條 ALU 與分支預測時序

原生 CPU 的雙發射組態可獨立啟用 P1 和 P2。兩個參數的預設值都是 0，保留先前的行為。實驗設定採用 `FETCH64=1`、`ISSUE_WIDTH=2`、`BTB_ENTRIES=16`、`RF_LATCH=1`、`IBUF_LATCH=1`、`BP_EXPORT_REG=1`、`BUS_ERR_EN=0`。SoC 與 DCLS wrapper 維持原設定。

## 資料路徑

- **P1** 使用 `Y_CARRY_SELECT=1`。第二條 ALU 計算 ADD/SUB 時，高 16 位先平行計算有進位、無進位兩種結果，低 16 位進位負責選擇結果。保留第一條 ALU、比較器、forwarding 和提交時序。這是 RTL 結構，合成器仍可重組邏輯。
- **P2** 使用 `PIPELINED_BTB=1`。重導向當拍仍送出目標位址。接受請求後，兩個 BTB bank 以暫存的 PC 查表。下一拍產生後繼位址，同時用保存的列號將預測與原請求對齊。最早的記憶體回應也在此時寫入，佇列下一拍才可讀。維持 F/X/W 三級管線，記憶體須依序回應且至少延遲一拍。
- **等待與取消**。若後繼請求尚未獲准，保存已算出的位址、跨區塊狀態及尾段目標。新重導向取消尚未寫入的舊預測，已接受的過期交易依原信用計數排空。遇到從 8-byte 區塊最後半字開始的 32-bit 跳轉，先取尾段再取目標。
- **觀測介面**。P2 的 taken 指示對應上一拍接受的請求，重導向取消時為零。slot、len32、target 只在 taken 時有意義。若另開 `BP_EXPORT_REG`，對外監測信號再延遲一拍。BTB 更新與查表的相對時序改變，故預測及執行週期可能改變。窄取指不使用這條預測路徑。

## CoreMark 對照

兩份 RV32IMC 映像使用相同的 CPU 測試平台與記憶體模型，每份跑四次迭代。表中為週期數，越少越好。兩份映像的 CRC 均為 `0x9f95`。

| 方案 | 標準最佳化映像 | 效能最佳化映像 |
|---|---:|---:|
| 原雙 latch | 1,042,124 | 956,836 |
| 只開 P1 | 1,042,124 | 956,836 |
| 只開 P2 | 1,040,668 | 957,599 |
| P1 + P2 | 1,040,668 | 957,599 |
| 早期試驗，重導向直接略過預測 | 1,048,166 | 960,938 |

早期試驗在含第二條 JALR 和已訓練 JAL 的迴圈中，200 拍的提交數由 146 降為 101，因此未採用。現在四種 P1/P2 組合都能提交 146 條。P1 維持相同的執行週期，應以 STA 判斷其時序收益。

## 驗證與使用

從 M1B 根目錄執行。第一項使用 Yosys、Icarus Verilog 和 vvp。其餘依主頁準備 VCS、Spike、架構測試與兩份 ROM。PMP 位址遮罩的常數明確寫為 32 位元，以相容 Icarus 對串接寬度的要求。

```bash
bash dv/cpu/unit/redirect/run.sh
source flow/lib/env.sh
export ISSUE_WIDTH=2 FETCH64=1 RF_LATCH=1 IBUF_LATCH=1
export Y_CARRY_SELECT=1 PIPELINED_BTB=1
bash dv/perf/run_cm.sh "$PWD/build/combined-perf"
make -C dv/cpu/regress WORK="$PWD/build/combined-reg" all
COREMARK=1 WORK="$PWD/build/combined-unit" bash dv/cpu/unit/latch/run.sh
fusesoc --cores-root rtl run --target=lint_dual wisilicon:m1b:top:0.1.0 \
  --RF_LATCH=1 --IBUF_LATCH=1 --Y_CARRY_SELECT=1 --PIPELINED_BTB=1
```

Yosys SAT 比較全部二值輸入、操作碼與比較輸出。重導向測試涵蓋第二條 JALR、被拒絕的請求及 BTB 重試，另測跨區塊 JAL 尾段被拒後的續取。兩種佇列各做 20,000 拍即時與延後 metadata 差分，包含連續 flush、過期回應和同拍填入。FuseSoC 的 Verilator lint 允許非致命警告，行為式 ICG 的 latch 與 UNOPTFLAT 警告仍在。這些功能測試不涵蓋 DCLS 或 DFT 簽核。

## TSMC 28 HPC+ 時序與功耗

比較基準為[前版雙 latch 已做局部網表調整的組態](latch-eco.md)。兩版均依相同條件在 PrimeTime 搜尋各六個角落的 1 ps 通過邊界。Fmax 是整核受約束路徑的估計上限。P1、P2 單獨啟用只量測 RTL 週期，未分別合成。

| VT | 基準週期 ps | 合併週期 ps | 基準 MHz | 合併 MHz | 合併最小 hold ps |
|---|---:|---:|---:|---:|---:|
| LVT | 1737 | 1730 | 575.71 | 578.03 | 10.287 |
| SVT | 6175 | 6080 | 161.94 | 164.47 | 20.289 |

依各自最慢角 Fmax 和實際週期推算，標準與效能最佳化兩份映像的吞吐量變化分別為 +0.55% 與 +0.32%（LVT）、+1.70% 與 +1.48%（SVT）。固定同一頻率時，兩份映像的週期相對基準分別減少 0.14% 和增加 0.08%。

SVT 最慢路徑從 RF 經第二條 ALU 到 next PC，移至乘法器輸入暫存器到 RF 寫入取樣暫存器。並非每個角落都變快，例如 SS 0.81 V 125°C 由 3571 增至 3593 ps。LVT 最慢路徑仍是 debug 讀回。合併版 LVT 原為 1740 ps，合調四個元件為 1743 ps，最後只提高 CSR U2027 的反相器驅動能力，得到 1730 ps。LVT 的頻率收益包含此網表修正。TT 0.9 V 25°C 週期仍增加 2 ps。

DC 面積取自 ECO 前。LVT 從 25,366.6 降至 25,046.9 µm²，SVT 從 23,015.7 增至 23,132.2 µm²。SVT 第二條 ALU 增加約 24 µm²，fetch64 增加約 89 µm²。DC 統計的循序元件增加 36 個。未做 APR、CTS、SPEF 或實體面積估算。

| SVT TT 0.8 V 25°C | 執行 µW | 持續供鐘 WFI µW | 停鐘 µW |
|---|---:|---:|---:|
| 前版 | 557.19 | 100.32 | 11.242 |
| P1 + P2 | 570.10 | 101.21 | 11.279 |

功耗採用 100 MHz、零延遲閘級 VCS、PrimeTime SAIF，整核 nets 標註率 100%。執行樣本使用相同 ROM，暖機 20,000 拍後取 50,000 拍。因預測時序改變，取樣終點的 PC 不同，兩版累積寫入次數均為 5575。執行功耗約增加 2.32%，僅代表這段取樣，未量得整個程式的能耗。需要 SVT 高吞吐量時可啟用合併版。若優先考量固定頻率的執行功耗，建議保留先前設定。

## 網表檢查與重現

SVT 原始映射在 cold boot 的第 95 ns 出現匯流排 X。追蹤到過期回應計數器 stale 的同步重置在合成後無法消除 X。更新 `flow/asic/reference/guard.py` 辨識 lookup_pc 別名，僅對 LATE_PRED1 額外恢復三位 stale 的同步清零。已比對先前兩份雙 latch 網表，舊模式 guard 輸出不變。依 [ECO 流程](../flow/asic/reference/ECO.md) 先做 reset guard，再以 40 ps hold uncertainty 在兩個 LVT 快角篩選、插入 119 個 D 端延遲元件，最後恢復 30 ps hold 和 80 ps setup 驗收。兩份最終網表均通過冷暖重置。仍有 max transition、max fanout、min capacitance 違例，尚未完成時序簽核。

完整組態通過 99/99 項 Spike／ISA 回歸。四種儲存組態各通過 9 個雙提交、7 個整合取指案例及兩份 CoreMark。專案本機 `build/alu-btb/` 含 `timing.csv`、`power.csv`、`reports.tar.gz`、最終網表與 ECO 報告。網表與工具產物不進版控。

本次 LVT 的最後一步可用下列指令在 M1B 根目錄重播。腳本核對網表 SHA-256，只適用於本次映射。重新合成後需要依新路徑重新選擇元件，並複查所有角落。

```bash
d=build/alu-btb
python3 flow/asic/reference/alu_btb_lvt.py "$d/lvt-pre-drive.v" "$d/replay.v"
cmp "$d/replay.v" "$d/lvt.v"
```
