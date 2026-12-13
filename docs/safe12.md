# M1B 雙發射 DCLS 與資料請求放行

2026-12-13，基於 28edf18 與 DV1 至 DV10 工作樹。原始 [DV10](dv910.md) 在主核心 x1 故障的 192 個案例中都觀察到錯誤寫入先於告警。新版在 CPU 資料埠與下游轉接器之間加入放行控制，重新測試相同情境並擴充至雙發射。

## 整合

SoC 設定 `LOCKSTEP=1`、`LOCKSTEP_OFFSET=2`、`FETCH64=1`、`BUS_ERR_EN=1`、`ISSUE_WIDTH=2`。獨立封裝 `cpu_m1b_dcls_top` 也使用 `LOCKSTEP` 和 `LOCKSTEP_OFFSET`。寬取指時兩核心各自預測，窄取指可選共用預測。兩核心的 ISA、PMP、RF／IBUF 及流水線選項須相同。SoC 的 `LOCKSTEP=0` 路徑直接傳遞資料請求與 grant。更新自訂實例時請使用具名埠，並檢查新增的 `t_mtval`、`retire_o` 及 checker 的資料埠連線。

`resetn_i` 至少維持低電位 OFFSET＋4 拍，重置向量固定。比較與延遲線使用持續運轉的時鐘。影子核心延後 D 拍解除重置並重播輸入與時鐘使能，D 可為 1、2、3。測試模式遮蔽比較且停止新授權，切換前應排空交易。

[RTL](../rtl/cpu_m1b_lockstep.v) 比對原有的 207 位輸出、兩筆各 102 位的提交紀錄及 97 位的陷阱紀錄，共 508 位。每筆提交含 valid、PC、指令、rd、寫回值。陷阱含 valid、PC、cause、mtval。無效紀錄清零，讀取時忽略寫入資料。

| 時點 | 資料埠動作 |
|---|---|
| t | IDLE 擷取位址、寫入使能、byte strobe、資料。主核心維持請求，不提前回覆 grant |
| t＋D | 影子核心產生對應請求並由比較器取樣 |
| t＋D＋1 | ALIGN 確認完整向量一致、兩邊請求有效、暫存與即時內容一致，且比較已啟用 |
| 最早 t＋D＋2 | OFFER 送出一筆請求，只有下游接受才回傳 grant。背壓時保存已核准的內容 |
| 真實失配 | 封鎖後續授權，進入 STOP，須系統重置。已送出的請求遇到後續核心失配仍完成原握手 |

以 D＝2 的一次寫入為例，表中數字是各上升緣取樣值。下游在 t＋4 尚未接受，t＋5 才完成握手。

```text
cycle               t   +1   +2   +3   +4   +5   +6
main req            1    1    1    1    1    1    0
shadow req          0    0    1    1    1    1    1
check snapshot      0    0    0    1    0    0    0
bus req             0    0    0    0    1    1    0
bus grant           0    0    0    0    0    1    0
main grant          0    0    0    0    0    1    0
```

若 t＋3 比對失敗，bus req 與 main grant 都維持 0，重置前不再授權。

一次只保留一筆待放行請求。所有 CPU 資料存取都經過檢查，包含可能具有副作用的 MMIO 讀取。雙軌告警只有 01 表示正常。逐位自測作用於告警比較器，放行控制另看未注入的差異。單純自測可清告警，真實失配後清告警無法恢復放行。若自測與真實差異剛好在同一位，相消可能使當拍的脈衝消失，封鎖仍生效，黏滯告警由封鎖狀態維持。

## DFMEA 補充與邊界

| 失效情境 | 影響及處理 | 保留風險 |
|---|---|---|
| 單核心 GPR 翻轉 | 錯誤位址或資料在授權前被比對攔截 | 兩核心同時產生相同錯誤仍可能通過 |
| 第二筆提交或陷阱資訊不同 | 即使尚未改變匯流排訊號也能告警並禁止新授權 | 無法回滾已完成的提交或交易 |
| 放行控制暫存單位元翻轉 | 偶同位狀態碼及資料、計數同位檢查禁止放行 | 多位元、授權後儲存損毀、控制輸出故障及合成重編碼需另做閘級注入。OFFER 期間內部同位錯誤會抑制 req，須評估下游復原 |
| 下游長時間無 grant | 維持核准請求。系統需有逾時復原策略 | 形式驗證未保證下游最終回覆 |
| 取指、共用記憶體回應、DMA、Debug SBA 或外部轉接器異常 | 可能影響兩核心或繞過 CPU 資料埠 | 需由 SoC 額外保護，取指區應無讀取副作用 |

## 驗證紀錄

| 項目 | 結果與範圍 |
|---|---|
| VCS 核心注入 | D＝1／2／3，各跑窄取指共用與獨立預測、寬取指雙發射。兩側各翻轉 508 位，共 9,144 次。逐位自測 4,572 次 |
| GPR 注入 | FF 型 x1 兩側各 288 次，含舊版主核心 192 例。576 次至告警後 12 拍均無資料請求外送。主核心延遲 5／6／7 拍，影子核心 4 拍。未涵蓋 latch 實體故障 |
| 放行控制直接注入 | 每個 D 各 76 個暫存位元、70 種核對輸入錯誤與 3 種失配或請求變更，共 447 例均攔截。另檢查背壓與正常握手 |
| SBY／Bitwuzla | guard1 至 guard3 各 9 條性質、5 個 cover。lockstep_cmp 在 D＝2 將影子輸出設為自由輸入，10 條性質、3 個 cover。歸納證明深度 10，cover 深度 15。另跑 DV9 雙發射 11 條證明及 8 個 cover。各自為局部證明 |
| DV7／8 + Spike | 200 個帶種子的事件測試，各跑單發射、雙發射、雙發射加等待，均啟用 DCLS 和兩種 latch。600 次通過。每種 47,598 筆提交、4,000 次陷阱，兩種雙發射各有 7,286 對提交。另有 4 個紀錄變異負測試 |
| URG | 雙發射兩種模式合計 400 次。行 68.12%、條件 52.76%、翻轉 43.57%、FSM 82.14%、分支 62.51%。涵蓋雙核心封裝，仍有未覆蓋路徑 |
| SoC 隨機注入 | 窄取指 FF，seed 1，6 個韌體。200 次中 108 次告警，92 次未告警且韌體通過，含 38 次預測器注入。沒有未注入、無告警失敗或非法告警編碼。此測試只觀察告警與韌體結果 |
| SoC 與相容性 | 寬取指雙發射 latch、窄取指、寬取指拆分、關閉 DCLS 各通過 17 項韌體測試。原 CPU 回歸 99／99 |
| 靜態檢查 | FuseSoC 的 CPU 與 SoC 兩個 lint_dual_dcls 目標通過，Verilator 容許非致命警告。SpyGlass dcls 組態豁免 43 處預期 latch 和 43 項已審查警告後 RTL lint 為 0 error、0 warning。時鐘重置完整性、CDC、RDC 分別有 2、1、2 項 Ac_license01，缺少進階 CDC 及 RDC 授權，未完成簽核 |

以上為指定情境的功能結果，不能推算 FMEDA 診斷覆蓋率、FTTI 或 ASIL 等級。

## CoreMark 代價

相同雙發射、寬取指、RF／IBUF latch、BUS_ERR_EN=1，使用兩種既有編譯映像。表內為完成相同工作所需週期，越低越快，八次 CRC 均為 0x9f95。

| DCLS | 一般編譯映像 | Ibex 比較用編譯映像 |
|---|---:|---:|
| 關閉 | 1,046,417 | 963,205 |
| D＝1 | 1,872,722 | 1,851,067 |
| D＝2 | 2,148,157 | 2,147,021 |
| D＝3 | 2,423,592 | 2,442,975 |

D＝2 增加 105.3% 與 122.9% 週期。每筆讀寫皆等待核准，連續存取也無法重疊。若後續要降低成本，可評估將能證明無副作用的本地記憶體讀取獨立處理。未分類位址及 MMIO 仍須等待核准。

## 重現方式

在 M1B 根目錄執行，VCS、URG、Spike、RISC-V 工具鏈與 OSS CAD Suite 需已安裝。CoreMark 映像路徑由 COREMARK_ROMS 指定。SpyGlass 另需設定 ICG_LIB 並取得對應授權。

```bash
bash dv/cpu/unit/dcls/run.sh
bash dv/soc/run_dcls.sh
python3.12 dv/soc/run_lockstep_fi.py build/socfi --runs 200 --jobs 8
for mode in prove cover; do
    bash dv/formal/fpv/run_fpv.sh -r safe12 -m "$mode" guard1 guard2 guard3 lockstep_cmp || exit 1
done
M1B_PAIR_DCLS=1 RISCVDV_WORK="$PWD/build/dcls78_new" SIM_JOBS=8 bash dv/cpu/regress/riscvdv/run78.sh
bash flow/lint/spyglass/run.sh dcls
```

```bash
export ISSUE_WIDTH=2 RF_LATCH=1 IBUF_LATCH=1 Y_CARRY_SELECT=1 PIPELINED_BTB=1
export MUL_FAST_WB=1 IBUF_SPARSE=1 DBG_PARALLEL=1 INSTRET_FAST=1 TRIGGER_EARLY=1 STALL_PARALLEL=1 BUS_ERR_EN=1
for d in 0 1 2 3; do
    DCLS_OFFSET=$d bash dv/perf/run_cm.sh "$PWD/build/cm_dcls_$d" || exit 1
done
```

## TSMC 28 nm 合成與網表驗證

DC 使用 m1b_dcls_syn、OPTIMIZED=1、FETCH64=1、ISSUE_WIDTH=2、OFFSET=2、SHADOW_BP=1、PMP 8 筆、NMI、RV32A 及匯流排錯誤。兩核心共用一個時鐘，未含 SoC 和 SRAM。使用 SS 0.81 V、−40 °C、5% derate、setup 不確定度 80 ps，記憶體讀取輸入 1.16 ns、輸出 0.20 ns。無 APR。下表是修改網表前的 DC 估計。功耗採預設切換率，頻率不同，無法推算相同負載下的能效或最低功耗。

| 庫 | 目標時脈 | DC setup WNS | 面積 µm² | kGE | 動態 mW | 漏電 µW |
|---|---:|---:|---:|---:|---:|---:|
| LVT | 1.8 ns，555.6 MHz | 0.000 ns | 73,866.0 | 195.4 | 12.7249 | 4.2225 |
| SVT | 4.0 ns，250 MHz | 0.000 ns | 69,588.8 | 184.1 | 5.5268 | 2.9884 |

SVT 使用零功耗預算作為最佳化目標，故約束報告仍列漏電超額。DC 保留 9 位自測計數、雙軌告警、兩個同位元及三位狀態。合成與 CoreMark 採用最後兩項 lint 整理前的 RTL。Yosys 將影子輸出切為自由輸入，在寬雙發射與窄單發射各 3 種 D 設定，均證明遮罩生成及次態寫法修改前後的 checker 等價。

原始 SVT 網表在六拍重置後 remaining[0] 仍為 X。DC 合併重置與回授後，四態模擬無法消除未知值。SVT 透過兩顆 AND 在倒數計數器 D 端明確重置。LVT 原始重置正常，額外插入同樣的閘會造成 −9.75 ps setup，因此省略此步。兩版使用各自的 PrimeTime 快角報告修正 hold。面積與功耗表未計入這些額外元件。

| 修正後 PrimeTime | 驗證時脈 | 最差 setup | SS hold | FF hold | 插入延遲元件 |
|---|---:|---:|---:|---:|---:|
| LVT | 1.85 ns，540.5 MHz | 0.000 ns | +29.71 ps | +0.37 ps | 1,181 |
| SVT | 4.00 ns，250 MHz | 0.000 ns | +34.44 ps | +3.61 ps | 668 |

PrimeTime 使用 SS 0.81 V 與 FF 0.99 V，均為 −40 °C。cell delay late 1.05、early 0.95，hold 不確定度 30 ps。LVT 最終版在 1.8 ns 仍有 −17.51 ps 的影子取指 available 路徑違規，故採 1.85 ns。兩版皆有 reset_pc[0] 最小電容違規，輸入為靜態重置向量，仍需實體整合時確認。快角 hold 餘裕很小。僅驗證這兩個角落，無佈線寄生、CTS 或全角落簽核，頻率為測試工作點。

最終 LVT 與 SVT 映射網表的 guard 各通過 149 例零延遲測試，含 76 個儲存輸出節點的強制翻轉。此處只驗證獨立放行模組，沒有執行整顆雙核心閘級韌體或 SDF 模擬。網表修正及重跑步驟見 [ECO](../flow/asic/reference/ECO.md)。一般 DC 入口只驗證了 Tcl 參數選擇，以上數字取自本地 SRAM 時序約束流程。
