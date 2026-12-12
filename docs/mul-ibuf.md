# M1B 乘法寫回與 IBUF 預測資料

[前版 P1 + P2](alu-btb.md) 的 SVT 最慢路徑從乘法器輸入暫存器到 RF 寫入暫存器。P3 調整此路徑的選擇邏輯。P4 減少取指佇列寫入的預測資料。兩個原生 CPU 參數各自預設為 0。SoC、AXI 及 DCLS wrapper 維持原設定。

## P3 乘法結果選擇

`MUL_FAST_WB=1` 在 X 級推進時，將低半部、高半部或非乘法的選擇記為兩位元。低、高兩位的使能互斥。W 級將乘積兩半、load 資料和一般結果分別遮罩後合併。保留原本的 33 × 33 帶符號乘法、MUL/MULH/MULHSU/MULHU 的符號延伸、load 優先權與 `w_kind` 相依性判斷。遇到停頓時，操作數與選擇訊號一起保持，提交及 RF 寫入仍受有效位和錯誤控制。沒有新增管線級或額外乘法器。

`mul` 子模組末端新增 `raw_product[63:0]` 輸出，原 `result` 保留。直接使用位置式連接的外部整合需同步更新，原生 CPU 頂層未增加連接埠。

## P4 分開寫入取指資訊

`IBUF_SPARSE=1` 適用於 `FETCH64=1`，支援 FF 或 latch，也支援即時或延後一拍的預測。每列共 68 位元。

| 資料 | 位元 | 寫入條件 |
|---|---:|---|
| PC 與跨區塊尾段標記 | 32 | 請求獲准時，直接寫入當拍分配的列 |
| 預測 taken | 1 | 每筆有效預測都寫，使用 FF 清除舊方向 |
| 位置、指令長度和目標 | 35 | 只在有效且預測 taken 時更新 |

延後預測只需保存分配列號及 pending，不必再延遲整組 PC。可在同一拍寫入本次請求的 PC 與上次請求的預測。重導向取消過期預測，允許新請求在同拍寫入第零列。非 taken 列的預測內容在讀取時遮為零。跨區塊的舊指令仍可使用先前保存的有效目標。latch 版本每列多一個預測資料 ICG，原本的指令資料寫入路徑不變。

## 驗證

- `dv/cpu/unit/wb/run.sh` 以獨立指令模型檢查四種乘法、相依結果、連續乘法、x0、延遲 load 和雙提交。RF 儲存方式與 P3 開關交叉四組，每組 3,600 次提交、1,025 次雙提交、520 次相鄰乘法發射，共 3,106 拍。
- IBUF 在 FF／latch 及即時／延後預測四組各做 20,000 拍差分。比對有效指令、PC、錯誤、方向和有效目標，另測跨區塊跳轉和尾段拒絕後重試。
- P1 + P2 基準、加 P3、加 P4、兩者皆加的兩份 CoreMark 週期均為 1,040,668 與 957,599，CRC 皆為 `0x9f95`。P3 + P4 通過 Spike／ISA 99 項。FuseSoC 跑過八種 lint 組態，仍有行為式 ICG/latch 的非致命警告。
- 完整組態以 VCS 和 SVT ICG 模型測試 RF／IBUF 儲存方式的四種組合。另以閘級冷啟動及暖重置檢查兩份網表。

## 重跑

從 M1B 根目錄執行。Icarus Verilog、VCS、Spike、架構測試套件及 ROM 依主頁準備。合成時另需對應的 ICG 與元件庫，設定見 [latch 說明](latch.md)。

```bash
bash dv/cpu/unit/wb/run.sh
source flow/lib/env.sh
export ISSUE_WIDTH=2 FETCH64=1 RF_LATCH=1 IBUF_LATCH=1
export Y_CARRY_SELECT=1 PIPELINED_BTB=1 MUL_FAST_WB=1 IBUF_SPARSE=1
bash dv/perf/run_cm.sh "$PWD/build/p34-cm"
make -C dv/cpu/regress WORK="$PWD/build/p34-reg" all
COREMARK=1 WORK="$PWD/build/p34-unit" bash dv/cpu/unit/latch/run.sh
fusesoc --cores-root rtl run --target=lint_dual wisilicon:m1b:top:0.1.0 \
  --RF_LATCH=1 --IBUF_LATCH=1 --Y_CARRY_SELECT=1 --PIPELINED_BTB=1 \
  --MUL_FAST_WB=1 --IBUF_SPARSE=1
```

## TSMC 28 nm HPC+ 量測

沿用 P1 + P2 的雙發射與 64 位元取指設定，BTB 16 筆，`BUS_ERR_EN=0`、`BP_EXPORT_REG=1`，RF 與 IBUF 都用 latch。P3、P4 分開驗證功能，以下合成與功耗皆量測兩者合併的效果。每個 VT 掃六角，取最慢角。PrimeTime 以 1 ps 解析度搜尋通過週期，使用 5% derate、80 ps setup 與 30 ps hold uncertainty，記憶體輸入延遲固定 1.16 ns。

| SVT 組態 | 最慢週期 ps | MHz | 執行 µW | WFI 供鐘 µW | 停鐘 µW |
|---|---:|---:|---:|---:|---:|
| P1 + P2 | 6080 | 164.47 | 570.10 | 101.21 | 11.279 |
| 加 P3 + P4 | 6158 | 162.39 | 549.44 | 102.62 | 11.162 |
| 再做乘法進位 ECO | 6034 | 165.73 | 549.52 | 102.62 | 11.166 |

SVT 最慢角為 SS 0.72 V −40°C。P3 縮短寫回選擇邏輯後，乘法進位鏈仍限制速度。依 6157 ps 的失敗路徑，將乘法器中 39 個經 CO 輸出的 `FA1D1BWP40P140` 換成同接腳的 `FA1OPTCD1BWP40P140`，週期縮短 124 ps。此時最慢路徑從 RF latch 到 CSR instret 計數器。相對 P1 + P2，最高頻率增約 0.76%。若省略此網表調整，最高頻率會下降約 1.27%。

功耗取 SVT TT 0.8 V 25°C，供鐘時為 100 MHz。CoreMark 預熱 20,000 拍後取樣 50,000 拍。三份閘級模擬結束時 PC、寫入次數和簽章一致，SAIF 網路標註率均為 100%。最終執行功耗降低 3.61%，其中 fetch64 從 103.0 降到 84.2 µW。以四列閘控時鐘的 SAIF 轉換次數除以二估算，35 位元預測內容的時鐘脈衝約從 31,140 降到 4,235，減少 86.4%。PC 與尾段資訊仍需隨請求更新。持續供鐘的 WFI 功耗反增 1.40%，其中 fetch64 從 9.43 增至 10.9 µW。應依實際工作與待機比例評估，這段取樣無法代表完整程式能耗。

### 重播 SVT ECO

先完成 [重置保護與 hold 流程](../flow/asic/reference/ECO.md)。腳本依本次網表對應的 PrimeTime 報告選取元件，重新合成時需重取報告並重跑所有角落、重置與功耗測試。以下命令使用本機留存資料，輸出檔須為新檔。

```bash
d=build/mul-ibuf
python3 flow/asic/reference/mul_carry.py "$d/svt-before-carry.v" "$d/svt-limit.rpt" "$d/replay.v"
cmp "$d/replay.v" "$d/svt.v"
```

## LVT 速度與組態選擇

LVT 在 SS 0.81 V −40°C 最慢。P1 + P2 含前版 CSR 驅動調整為 1730 ps（578.03 MHz），本版為 1734 ps（576.70 MHz），頻率下降 0.23%。前版調整前為 1740 ps。新映射在 1733 ps 時，debug 讀回的 trigger 路徑和 RF 路徑分別差 0.058 ps 與 0.024 ps，前版的 CSR 元件編號已不適用。DC 以 1.5 ns 為目標時仍有 −61 ps slack。建議 LVT 速度優先的版本保留 P1 + P2，後續可針對兩條 debug 讀回路徑一起調整。SVT 執行功耗優先的版本則建議 P3 + P4 搭配進位 ECO。SVT 有兩角變慢，SS 0.81 V 125°C 從 3593 增至 3617 ps，−40°C 從 3999 增至 4000 ps。

DC 報告的 ECO 前面積，LVT 從 25,046.9 降到 25,021.8 µm²，SVT 從 23,132.2 降到 22,965.9 µm²。兩份網表都套用 reset guard。LVT 以 40 ps hold uncertainty 篩選兩個快角，在 85 個 D 端加延遲，恢復 30 ps 後六角最低 hold slack 為 +10.086 ps，SVT 為 +20.289 ps。兩份最終網表都通過冷暖重置。尚有 max transition、max fanout 和 min capacitance 違例。未做 APR、CTS 或寄生參數萃取，頻率與功耗僅供合成階段比較。

本機 `build/mul-ibuf/` 保存 `timing.csv`、`power.csv`、`reports.tar.gz` 和網表，均由 Git 忽略。功耗表中的 `eco_late` 為 P1 + P2，`eco_opt34` 加入 P3 + P4，`carry34` 再加入 SVT 進位 ECO。
