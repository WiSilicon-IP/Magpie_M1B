# M1B 原生 CPU 的 RF 與 IBUF latch

後續量測見 [Latch 時序改善與 SVT 功耗](latch-eco.md)，包含 hold 餘裕、執行與停鐘功耗。

原生 `cpu_m1b_top` 提供兩個獨立參數。ASIC 雙發射建議先切到 RF，再切換 IBUF。預設仍使用 FF，既有 SoC、AXI 和 DCLS wrapper 維持原設定。IBUF 是 64-bit 取指的四格佇列，沒有 I-cache tag RAM。

| 階段 | RF_LATCH | IBUF_LATCH | 儲存與寫入 |
|---|---:|---:|---|
| 基準 | 0 | 0 | 全 FF |
| 1 | 1 | 0 | x1–x31 共 992 個 latch，31 個字級 ICG，69 個寫入暫存位元 |
| 2 | 1 | 1 | 再加 4 × (68 metadata + 64 data) 個 latch，8 個 ICG，132 個輸入暫存位元 |

RF 保留 4 讀 2 寫、debug 讀寫和同步清零。x0 固定為零，同址雙寫由較年輕指令勝出，有效的非零 debug 寫入優先。時脈上升緣先取樣兩組資料與年輕指令目的暫存器，ICG 鎖住各列寫入許可。高電位期間 latch 只接收取樣後的訊號，讀取和 forwarding 路徑維持原有週期。

IBUF 將請求 metadata 和回應資料分開取樣、分開開閘，允許同拍寫入不同列。重導向可將新請求放到第零列。過期回應不得覆蓋有效資料。指標、可用數、未完成數、過期數、fault 和控制皆保留 FF。未使用列無須清零，讀取依可用數判斷。

## 啟用與驗證

在專案根目錄使用 VCS。下列最後兩行需要 Spike 和 ISA 測試套件，環境依主頁設定。四組功能矩陣含只開 IBUF 的隔離測試。CoreMark 另需主頁列出的兩份 ROM。

```bash
source flow/lib/env.sh
bash dv/cpu/unit/latch/run.sh
COREMARK=1 M1B_ICG_CELL=CKLNQD4BWP40P140 M1B_CELL_MODEL="$STDCELL_VLG" WORK="$PWD/build/latch-tech" bash dv/cpu/unit/latch/run.sh
RF_LATCH=1 IBUF_LATCH=0 ISSUE_WIDTH=2 make -C dv/cpu/regress WORK="$PWD/build/reg10" all
RF_LATCH=1 IBUF_LATCH=1 ISSUE_WIDTH=2 make -C dv/cpu/regress WORK="$PWD/build/reg11" all
```

行為式 ICG 供事件模擬。Verilator 僅檢查 lint，latch 和非阻塞賦值警告須配合 VCS 判讀。FuseSoC 可使用下列參數。

```bash
fusesoc --cores-root rtl run --target=lint_dual wisilicon:m1b:top:0.1.0 --RF_LATCH=1 --IBUF_LATCH=1
```

DC 參考入口需先設定相符的 `PDK_DB` 和 `STDCELL_DRIVE_CELL`。以下使用 SVT。切換 LVT 時一併換用 LVT 資料庫、驅動單元與 `CKLNQD4BWP40P140LVT`。自訂合成流程需定義 `SYNTHESIS`、傳入 `+define+M1B_ICG_CELL=<cell>` 並檢查 link。ICG 介面為 CP、E、TE、Q。

```bash
FETCH64=1 ISSUE_WIDTH=2 BP_EXPORT_REG=1 RF_LATCH=1 IBUF_LATCH=1 \
M1B_ICG_CELL=CKLNQD4BWP40P140 dc_shell -f flow/asic/reference/run_dc.tcl
```

此參考入口供組態合成。下表使用另外的同條件 DC scan、clock gating 與 PrimeTime 流程，包含 [reset 與 hold ECO](../flow/asic/reference/ECO.md)。

## TSMC 28 HPC+ 整核實測

2026-12-12，FETCH64=1、ISSUE_WIDTH=2、BP_EXPORT_REG=1、BTB_ENTRIES=16、BUS_ERR_EN=0。面積取自 ECO 前 DC，頻率為 ECO 後各六角中最低的 setup 上限。LVT 合成目標 1.5 ns，SVT 為 4 ns 並啟用功耗最佳化。未量測功耗。

| 組態 | LVT MHz | LVT 最小 hold (ps) | LVT 面積 µm² | SVT MHz | SVT 最小 hold (ps) | SVT 面積 µm² |
|---|---:|---:|---:|---:|---:|---:|
| 全 FF | 568.83 | 0.621 | 26,300.5 | 160.49 | 20.289 | 24,454.1 |
| RF latch | 572.41 | 0.476 | 25,268.2 | 160.64 | 20.289 | 23,376.5 |
| RF + IBUF latch | 575.37 | 0.037 | 25,366.6 | 161.00 | 20.289 | 23,015.7 |

兩者都開相對全 FF 的 LVT 面積減少 3.55%，SVT 減少 5.88%。LVT 的 RF 單開面積最小，再開 IBUF 增加 98.4 µm²。最慢角頻率未下降，但個別角落仍可能變慢。LVT TT 下 RF 單開增加 16 ps，路徑從 dbus_rdata 到 instret 計數器，應檢查 hold 延遲單元對 setup 的影響。兩者都開在 LVT 兩個 FF 快角各增加 3 ps，路徑從 dbus_rdata 到 dbus_wdata。

各角落 ECO 後最短週期，單位 ps。

| VT | PVT | 全 FF | RF latch | RF + IBUF latch |
|---|---|---:|---:|---:|
| LVT | ffg0p99v0c | 1508 | 1515 | 1511 |
| LVT | ffg0p99vm40c | 1507 | 1514 | 1510 |
| LVT | ssg0p81v0c | 1740 | 1727 | 1716 |
| LVT | ssg0p81v125c | 1700 | 1691 | 1675 |
| LVT | ssg0p81vm40c | 1758 | 1747 | 1738 |
| LVT | tt0p9v25c | 1557 | 1573 | 1541 |
| SVT | ffg0p88v125c | 2773 | 2640 | 2773 |
| SVT | ffg0p88vm40c | 2779 | 2647 | 2777 |
| SVT | ssg0p72v125c | 4623 | 4634 | 4600 |
| SVT | ssg0p72vm40c | 6231 | 6225 | 6211 |
| SVT | ssg0p81v125c | 3609 | 3608 | 3571 |
| SVT | ssg0p81vm40c | 4039 | 4035 | 4029 |

PrimeTime 使用理想時脈和零線負載，setup/hold uncertainty 為 80/30 ps，cell delay late/early 為 1.05/0.95。記憶體讀取輸入 1.16 ns、握手輸入 0.15 ns、匯流排輸出 0.20 ns、其餘 I/O 各佔週期 40%，輸出負載 5 fF。LVT 涵蓋 SS 0.81 V −40/0/125°C、TT 0.9 V 25°C、FF 0.99 V −40/0°C。SVT 涵蓋 SS 0.72 與 0.81 V、FF 0.88 V 各 −40/125°C。

允許 latch 借時。以 1 ps 精度找出最短通過週期，核對再短 1 ps 的違例端點。借時後 slack 等於零無法直接判定瓶頸。每次重新合成都要重新選取 hold 端點，並複查所有角落。

## 如何保住速度

- LVT 最慢角受 debug 暫存器編號到讀回資料的組合路徑限制。保留現有 debug 回應週期，優先將選擇訊號分區緩衝、平衡讀回多工樹。若要加入輸出暫存器，先驗證 debug 握手。保持原本 I/O 約束。
- SVT 最慢角受 X/Y 指令到 next PC 限制。優先平行產生分支目標和比較結果，降低重導向與 reset 選擇器負載。兩者都開時，0.72 V −40°C 通過週期下，經 RF 邊界的報告餘裕約 36 ps，經取指模組邊界約 172 ps。需連同借時、寫入 ICG enable 和下一級一起檢查。
- 保留寫入取樣 FF，不另加讀取管線。每次變更同時比對週期數、最差角與個別角落。RF 單開在 SVT 0.72 V 125°C 從 4623 ps 增至 4634 ps，兩者都開為 4600 ps。

## 驗證範圍與限制

RF 與 IBUF 各 20,000 拍差分測試通過。四種組態各通過 9 個雙提交和 7 個整合取指案例。SVT ICG 模型下兩份 CoreMark 映像四種組態均為 956,836 與 1,042,124 cycles，CRC 皆為 0x9f95。RF 單開和兩者都開各通過 99/99 項 Spike 比對。這是 RTL 驗證，未涵蓋 DCLS 雙核驗證。

六份 ECO 後網表均通過 VCS 零延遲冷啟動和暖重置測試。36 組 ECO 後 STA 的最小 hold 均非負。LVT 兩者都開時，FF 0.99 V −40°C 的 instret_cnt[43] 自回授僅餘 0.037 ps。應對近零餘裕的短路徑加局部資料延遲，並複查 TT 與 SS 的 setup。降低時脈頻率無法增加同緣 hold 餘裕。

仍有 max transition、max fanout 和 min capacitance 違例。需分區緩衝高負載網路、檢查未使用輸入和實際負載。PrimeTime 的輔助寄存器路徑篩選有無效端點警告，表格採用全設計 get_timing_paths。原始與 ECO 後數據位於本機 `build/latch28/timing.csv`，路徑、coverage 與驗證紀錄見 `build/latch28/reports.tar.gz`。

DC 回報 latch 沒有對應的 scan cell，顯式 ICG 的 TE 綁低。量產前須決定測試時脈控制和 latch 可測性，驗證 ATPG、故障覆蓋率、DCLS 與等價性。未做 APR、CTS 或寄生參數回標，無法保證佈局後最高頻率。
