# Magpie M1B SpyGlass 驗證

使用 Synopsys SpyGlass X-2025.06-SP1 分析 `cpu_m1b_top`。範圍限 CPU，未涵蓋整個 SoC 或 DCLS wrapper。四組 lint 均無未處理的 Fatal、Error 或 Warning。進階 CDC、RDC 缺少授權，完整流程仍回傳非零。

## SG3 RTL 清理與 SG4 逐筆複核

| 組態 | SG2 Warning | RTL 消除 | 原始 Warning | 核准 Warning | 核准 InferLatch Error | 剩餘 Warning |
|---|---:|---:|---:|---:|---:|---:|
| default | 58 | 9 | 49 | 49 | 0 | 0 |
| p56 | 55 | 9 | 46 | 46 | 43 | 0 |
| p78 | 53 | 9 | 44 | 44 | 43 | 0 |
| safety | 50 | 9 | 41 | 41 | 43 | 0 |

每組透過 RTL 消除九筆。刪除 cdec 的兩條未使用索引與 core 的 x_pras 暫存器，保留 RAS 的 pop 與 redirect。將模擬用 trap_insn 與參數檢查排除於合成。BMU 的 CLZ、CTZ 使用整數迴圈索引與六位元計數，明確比較取指與預測參數，分離除法器的狀態轉移與暫存邏輯。未豁免 W480、STARC05 或 SYNTH_5143。

| 規則 | default | p56 | p78 | safety | 保留原因 |
|---|---:|---:|---:|---:|---|
| W287b | 32 | 32 | 32 | 32 | 次槽解碼器只使用部分輸出，LSU 分別用於讀與寫，頂層未輸出次槽寫回追蹤資料 |
| W240 | 3 | 7 | 7 | 4 | 依參數停用匯流排錯誤、NMI 或外部預測輸入 |
| W528 | 12 | 7 | 5 | 5 | 選配資料路徑、模擬檢查、追蹤及既有未使用訊號彙整 |
| FlopEConst | 2 | 0 | 0 | 0 | 單發射停用次槽 y_imm 與 wy_pc |

[審查清單](../flow/lint/spyglass/reviewed.csv) 記錄組態、規則、檔名、行號、完整訊息及理由。每次從清單產生該組態的 AWL，依模組與完整訊息比對。彙整時再核對位置、嚴重度與次數。新增、漏列、搬移或重複的警告會導致檢查失敗。以修改報表檔名的負向測試確認可攔截誤配。變更 RTL 後需檢視原始報表再更新清單。

### 回歸與 TSMC 28 nm HPC+ 量測

Yosys 通過 div、bmu、cdec 三項模組等價檢查。VCS 對 Spike 通過 99/99，另通過八組 FuseSoC lint、debug、計數器、觸發、停頓及寫回測試。四種 RF／IBUF 組合使用 SVT ICG 模型，各通過 9 組雙提交、7 組取指和兩份 CoreMark 映像。週期數維持 1,040,668 與 957,599，CRC 均為 0x9f95。

| 指標 | P7＋P8 | SG4 |
|---|---:|---:|
| LVT 六角最長所需週期 | 1,672 ps | 1,661 ps |
| LVT 最高頻率 | 598.09 MHz | 602.05 MHz |
| SVT 六角最長所需週期 | 6,009 ps | 5,991 ps |
| SVT 最高頻率 | 166.42 MHz | 166.92 MHz |
| SVT 活動功耗 | 551.68 µW | 546.61 µW |
| SVT WFI | 102.36 µW | 104.30 µW |
| SVT 停鐘 | 11.02 µW | 10.99 µW |

比較包含 SG1 至 SG4、重新映射與 ECO。DC 合成面積在 ECO 前為 LVT 24,828.4 µm²、SVT 22,840.1 µm²。沿用 reset guard，LVT 修補 106 個 hold 端點，SVT 調整 31 個乘法器進位單元。LVT 未套用舊映射專用的 CSR 驅動調整。兩版冷暖重置均通過。PrimeTime 使用 5% derate、setup／hold 不確定度 80／30 ps、記憶體讀取延遲 1.16 ns，以 1 ps 步進確認邊界。LVT 最慢角 SS 0.81 V −40°C 的限制路徑從 dm_acc_regno[2] 至 dm_acc_rdata[7]。SVT 最慢角為 SS 0.72 V −40°C。六角最小 hold 裕量分別為 +10.43 與 +20.29 ps。

SVT 功耗使用 TT 0.8 V 25°C 閘級 VCS SAIF，活動與 WFI 使用 100 MHz。WFI 增加 1.94 µW。未做 APR。PrimeTime 仍有 UITE-416 端點警告及最小電容、最大扇出、最大轉換時間違規，頻率為佈局前估算，尚未完成實體簽核。

## SG1＋SG2 歷史基準

| 組態 | 原 Error | 豁免 | 剩餘 Error | 原 Warning | 剩餘 Warning |
|---|---:|---:|---:|---:|---:|
| default | 0 | 0 | 0 | 126 | 58 |
| p56 | 43 | 43 | 0 | 124 | 55 |
| p78 | 43 | 43 | 0 | 122 | 53 |
| safety | 43 | 43 | 0 | 119 | 50 |

default 是預設單發射、32 位元取指和 FF。p56 使用雙發射、64 位元取指、BP_EXPORT_REG、兩組 latch 以及 P1 至 P6。p78 再啟用 TRIGGER_EARLY 和 STALL_PARALLEL。safety 在 p78 上啟用 RV32A、BUS_ERR_EN、NMI_EN 與八個 PMP entries。同一份 RTL 使用不同參數。latch 版本載入 TSMC 28 nm HPC+ SVT SS 0.81 V 125°C Liberty 的 CKLNQD4BWP40P140。

## SG1 精確豁免

[豁免清單](../flow/lint/spyglass/latches.awl) 逐筆指定模組、InferLatch 規則及完整訊息，包括列號和位元範圍。只在三組 latch 配置載入。各組實際豁免如下。

| 來源 | 欄位 | 筆數 | 儲存位元 |
|---|---|---:|---:|
| rtl/rfu.v | x1 至 x31 | 31 | 992 |
| rtl/p2/m1b_fetch64.v | data[63:0] | 4 | 256 |
| rtl/p2/m1b_fetch64.v | meta[67:36] | 4 | 128 |
| rtl/p2/m1b_fetch64.v | meta[34:0] | 4 | 140 |

共 1,516 位元。沒有豁免 meta[35]、有效位、控制狀態或其他 latch。彙整腳本獨立解析 waiver 報告，核對規則、嚴重度、來源檔、訊號、列、位元範圍和次數。負向測試將副本的 x31 改成第二筆 x30，總數仍為 43，彙整腳本如預期拒絕。新增非預期 latch 時仍會回報錯誤。

## SG2 明確寫入優先順序

四組的 W415a、STARC05-2.2.3.3 都已歸零。沒有豁免這兩條規則。p78 分別消除 44 和 25 筆，部分訊息來自同一行。

- CSR 計數器先計算遞增或回退，再覆蓋軟體寫入的半部。trap 和 mret 優先更新狀態，debug 停機優先更新 DPC 與 DCSR cause。一般寫入和 debug 寫入依目的暫存器仲裁。
- PMP 設定依項目更新並沿用寫入前的鎖定位與 TOR 鎖定。地址平行比對，第一個命中的項目決定結果。低編號未鎖定項目命中時，仍會遮住後面的項目。
- Trigger 使用時鐘邊緣前的 tselect。同一 CSR 的有效 debug 寫入優先，命中優先設定 hit 與 suppress，保留其他被寫入的位元。
- align2 同拍消耗並保存新半字時，保留新的 residue_valid。
- FF RF 逐列決定寫入。非零 debug 寫入獨佔兩埠，對 x0 的 debug 寫入不阻擋正常寫回。兩個槽同址時較年輕的槽優先。latch RF 的寫入電路未改。

p78 剩餘 53 筆警告包括 W287b 32 筆、W528 9 筆、W240 7 筆、W480 2 筆、STARC05-2.1.4.5、STARC05-2.11.3.1 和 SYNTH_5143 各一筆。保留這些訊息供後續審查。

## SG2 功能與跨域檢查

Yosys 比較修改前後的 RTL，共 13 組模組等價檢查通過。涵蓋 align2 兩組、Trigger 兩組、FF RF 兩組、CSR 四組和 PMP 三組。四種 RF 與 IBUF 儲存組合均通過 SVT ICG 模型的雙提交、整合取指和 CoreMark 測試。另通過 Spike／ISA 99 項、八組 FuseSoC lint、計數器、debug、停頓、寫回與取指測試。CoreMark 兩份映像維持 1,040,668 與 957,599 拍，CRC 為 0x9f95。未重跑 DC、PrimeTime 或功耗分析，前版頻率與面積不可直接視為修改後結果。

SGDC 設定 clk 週期 1.672 ns、resetn 同步低有效，假設外部輸入已在整合層同步。此處時鐘設定供結構分析使用。clock_reset_integrity、cdc_verify_struct 和 rdc_verify_struct 分別有 2、1、2 筆 Ac_license01。缺少 cdc_adv_checker、Advanced_CDC 或 rdc_adv_checker 功能，部分跨域規則沒有執行。未使用 ignorerules。完整檢查仍會回傳非零狀態，需具備相應授權後重跑。

## 重現

在 M1B 根目錄執行。需 sg_shell、SPYGLASS_HOME 和 Python 3.12。ICG_LIB 指向含上述 ICG 的 Liberty 檔案，或使用已設定的 LIB_NLDM 和 LIB_SS。只跑 default 時不需 Liberty。

```bash
# 四組 RTL lint
SG_LINT_ONLY=1 WORK="$PWD/build/sg-lint" bash flow/lint/spyglass/run.sh

# 重跑未豁免的 p78，預期回報 43 筆 InferLatch 並回傳非零
SG_LINT_ONLY=1 SG_WAIVE=0 WORK="$PWD/build/sg-raw" bash flow/lint/spyglass/run.sh p78

# 四組完整流程
WORK="$PWD/build/sg-full" bash flow/lint/spyglass/run.sh
```

請使用新的 WORK 目錄。預設跑四個目標，可在腳本後列出組態。彙整腳本支援相同的 SG_LINT_ONLY 和 SG_WAIVE 設定。未豁免 Warning、Error、Fatal、缺報、豁免清單不符或超過訊息上限會讓流程回傳非零。

本機原始基準在 `build/spyglass/`，SG1＋SG2 在 `build/spyglass-sg12/`。summary.csv 的 license_subset 已計入 Error，waived 欄獨立計算。latches.csv 列出每個欄位的預期、回報和豁免次數。findings.csv 保留剩餘警告、錯誤與授權缺口。delta.csv 比較同一版 p56 與 p78。verification 內保留模組等價報告與測試紀錄。

SG4 本機證據在 `build/spyglass-sg34/`。根目錄保存完整目標，`raw/` 保存關閉全部豁免的 lint 結果，`verification/` 保存等價和回歸紀錄，`ppa/` 保存六角時序、功耗與重置結果。summary.csv 的 waived 欄為 waived_latches 與 waived_warnings 之和。

```bash
# 從現有報表重建兩份摘要，原始 lint 會因預期的未豁免訊息回傳 1
sg=flow/lint/spyglass
work=build/spyglass-sg34
SG_LINT_ONLY=1 SG_WAIVE=0 python3.12 "$sg/summarize.py" "$work/raw"
# 完整流程仍有授權錯誤，預期回傳 1
python3.12 "$sg/summarize.py" "$work"
python3.12 "$sg/compare_raw.py" "$work/raw" "$work"
```
