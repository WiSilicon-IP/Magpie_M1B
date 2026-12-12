# M1B P5 + P6 設計與量測

沿用 [P3 + P4](mul-ibuf.md) 的三階管線、64 位元取指、BTB 16 筆及雙發射。兩個參數預設為 0，可在 `cpu_m1b_top` 或 `core` 獨立啟用。SoC、AXI、DCLS wrapper 維持原設定。對外接腳、debug 回應週期與提交時機均不變。

## P5 平行讀回

`DBG_PARALLEL=1` 將 GPR 的 debug 讀埠改為 31 條獨熱選擇線，各資料位元平行遮罩後做 OR。x0 不選擇任何列。trigger 的 `read_csr` 已在非 trigger 位址輸出零，因此在 core 內將 trigger 讀值與其他 CSR 讀值並聯，CSR 模組的 trigger debug 讀入接零。一般指令的 CSR 讀取、trigger 寫入和 debug 停機條件保持不變。兩條 CSR 支路都受完整的 CSR 位址範圍限制，避免錯誤位址映射到 trigger。

## P6 退休指令計數器

`INSTRET_FAST=1` 由計數器高 63 位預算加一和減一，最後根據當拍的提交或回退條件選擇。這使較晚到達的雙提交控制訊號不必通過整條進位鏈。

| 操作 | bit 0 | 高 63 位 |
|---|---|---|
| 提交一條 | 反相 | 原 bit 0 為 1 時加一 |
| 提交兩條 | 保持 | 加一 |
| 回退一條 | 反相 | 原 bit 0 為 0 時減一 |
| 回退兩條 | 保持 | 減一 |

計數依 64 位元自然回繞。`mcountinhibit.IR` 抑制提交及回退。提交與回退同時出現時沿用提交優先，同拍寫入 `minstret` 或 `minstreth` 只覆寫指定半部。兩個方向的計算不新增管線級。

## 驗證與重現

- 以原版與合併版實際停機後寫入 GPR、mscratch 和四組 trigger，再逐一比對全部 65,536 個 debug 位址的讀值及錯誤訊號。FF 和 latch RF 皆通過。
- CSR 計數器兩版同時對照行為模型，通過 128 組進位、借位及回繞案例和 50,000 次隨機操作，包含計數抑制、回退和同拍半字寫入。合成組態 `BUS_ERR_EN=0`，回退用 CSR 單元測試直接驅動。
- P5、P6 各自及合併開啟時，兩份 CoreMark 的週期維持 1,040,668 與 957,599，CRC 均為 `0x9f95`。合併組態通過 99/99 項 Spike／ISA 比對。VCS 使用 SVT ICG 模型，四組 RF／IBUF 儲存組合都通過雙提交、整合取指與 CoreMark。八組 FuseSoC lint 完成，仍有非致命警告。

在 M1B 根目錄依主頁準備 ROM、工具和庫後執行。

```bash
bash dv/cpu/unit/debug_counter/run.sh
source flow/lib/env.sh
export ISSUE_WIDTH=2 FETCH64=1 RF_LATCH=1 IBUF_LATCH=1
export Y_CARRY_SELECT=1 PIPELINED_BTB=1 MUL_FAST_WB=1 IBUF_SPARSE=1
export DBG_PARALLEL=1 INSTRET_FAST=1
bash dv/perf/run_cm.sh "$PWD/build/p56-cm"
make -C dv/cpu/regress WORK="$PWD/build/p56-reg" all
COREMARK=1 WORK="$PWD/build/p56-unit" bash dv/cpu/unit/latch/run.sh
fusesoc --cores-root rtl run --target=lint_dual wisilicon:m1b:top:0.1.0 \
  --RF_LATCH=1 --IBUF_LATCH=1 --Y_CARRY_SELECT=1 --PIPELINED_BTB=1 \
  --MUL_FAST_WB=1 --IBUF_SPARSE=1 --DBG_PARALLEL=1 --INSTRET_FAST=1
```

## TSMC 28 nm HPC+ 時序

CPU 設定另含 `BP_EXPORT_REG=1`。使用相同記憶體介面、1.16 ns 記憶體輸入延遲、一般 I/O 各 40% 週期、5% cell derate、80 ps setup 和 30 ps hold uncertainty。每個 VT 以 PrimeTime 搜尋六角，各角相鄰的失敗與通過週期相差 1 ps。面積為 DC 在 ECO 前的元件面積，LVT 由 25,021.8 增至 25,071.0 µm²，SVT 由 22,965.9 降至 22,794.5 µm²。

### LVT

最慢角 SS 0.81 V −40°C 從 1734 ps 降至 1705 ps，頻率從 576.70 增至 586.51 MHz（+1.70%）。六角週期均縮短。在相同的 1734 ps 週期下，32 個 debug 讀回端點的最小 setup slack 從 0.142 增至 5.882 ps。兩端各有 40% I/O 延遲，所以不能把這個 slack 差直接視為週期改善。最慢路徑為 `dm_acc_regno[4]` 經一般 CSR 至 `dm_acc_rdata[15]`。DC 的 1.5 ns 目標仍有 −58 ps slack。

[重置與 hold 流程](../flow/asic/reference/ECO.md) 的 hold 腳本已支援縮排的 module 宣告，重跑前版產出逐位元組相同的網表。以 40 ps hold uncertainty 篩選兩個 LVT 快角，102 個 D 端插入延遲元件，恢復 30 ps 後六角最小 hold slack 為 +10.352 ps。

### SVT

固定在前版最慢角 SS 0.72 V −40°C、6034 ps 週期量測 64 個 instret D 端。最小 setup slack 從 0.907 ps 增至 1609.883 ps，加入下表採用的 ECO 後為 1623.778 ps。整體最慢路徑轉到 X 級的 `dbg_state[2]`，這一位表示 `x_valid && !x_adv`，與 P5 的抽象暫存器讀取使用不同的輸出。路徑從 X 指令暫存器經 RF、ALU、trigger 及停頓控制到 debug 狀態腳。量測保留此輸出的原始時序限制。

| SVT 階段 | 最慢週期 ps | 限制路徑終點 |
|---|---:|---|
| P3 + P4 含前版進位 ECO（carry34） | 6034 | instret |
| P5 + P6 加重置保護（eco_opt56） | 6114 | dbg_state[2] |
| RF 兩個驅動元件與 ALU 一個驅動元件改為 D2（drive56） | 6109 | RF 寫入取樣 |
| 再替換乘法器 36 個 CO 路徑全加器（fast56，採用） | 6091 | dbg_state[2] |
| 另調五個 RF／ALU 元件（final56，未採用） | 6095 | dbg_state[2] |
| 擴大 rs2 解碼驅動調整（bank56，未採用） | 6145 | dbg_state[2] |

採用版六角最小 hold slack 為 +20.289 ps。四角週期縮短，SS 0.72 V 的 125°C、−40°C 分別多 1 ps、57 ps。最慢角由 165.73 降至 164.18 MHz（−0.94%）。若以 SVT 的最高頻率為優先，建議保留前版。後續可檢查 trigger 比對及停頓判斷的邏輯深度。若以 LVT 的最高頻率為優先，建議開啟 P5 + P6。兩項功能分開跑過軟體測試，PPA 僅量測合併組態，無法用這批資料推算單項 PPA 收益。

### SVT 功耗

TT 0.8 V 25°C，供鐘時為 100 MHz。以閘級 VCS SAIF 和 PrimeTime 量測，CoreMark 預熱 20,000 拍後取樣 50,000 拍。前後版 PC、寫入數及簽章相同。取樣區間的網路標註率皆為 100%。

| 組態 | 執行 µW | WFI 供鐘 µW | 停鐘 µW |
|---|---:|---:|---:|
| P3 + P4 | 549.519 | 102.623 | 11.166 |
| P5 + P6 加重置保護 | 548.655 | 102.472 | 10.986 |
| P5 + P6 採用版 | 548.739 | 102.476 | 10.990 |

執行功耗差約 −0.14%，其中 CSR 模組由 53.5 增至 54.8 µW。整體變化很小，這段程式取樣不足以預測其他應用的節能幅度。最終兩份網表均通過冷啟動與暖重置。尚有 min capacitance、max transition 或 max fanout 違例，未做 APR、CTS 或寄生萃取，數字僅供合成階段比較。

## 本機報告與 SVT ECO 重播

`build/debug-counter/` 內的 `timing.csv` 比較六角時序、`focus.csv` 比較固定週期的端點裕量、`stages.csv` 和 `power.csv` 包含各 SVT 試驗版本。`reports.tar.gz` 保存報告與測試紀錄。網表與報告均由 Git 忽略。驅動調整腳本核對輸入 SHA-256，僅適用於這次映射。重新合成時應依新的失敗路徑選擇元件並重跑驗證。以下命令從本次經 reset guard 的 SVT 網表重播，輸出檔需為新檔。

```bash
d=build/debug-counter
python3 flow/asic/reference/debug_svt.py "$d/svt-original.v" "$d/drive.v"
python3 flow/asic/reference/mul_carry.py "$d/drive.v" "$d/carry.rpt" "$d/replay.v"
cmp "$d/replay.v" "$d/svt.v"
```
