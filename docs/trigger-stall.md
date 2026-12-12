# M1B P7 + P8 設計與驗證

沿用 [P5 + P6](debug-counter.md) 雙發射、64 位元取指、三階管線與兩組 latch 儲存。新增 `TRIGGER_EARLY` 和 `STALL_PARALLEL`，可由 `cpu_m1b_top` 或 `core` 獨立啟用，預設均為 0。CPU 頂層接腳、debug 回應週期及提交順序保持不變。SoC、AXI 和 DCLS wrapper 沿用原設定。

## P7 平行比對記憶體地址

原本資料 Trigger 在 ALU 算完地址後，才與兩個 `tdata2` 比較。啟用 `TRIGGER_EARLY` 時，以已轉送的 rs1 及解碼立即數平行檢查每一位的進位是否吻合。令 A 表示基址、B 表示立即數，T 是目標地址。假設和等於 T，每位所需的輸入進位為 A XOR B XOR T。A 和 B 相同時輸出進位為該位的值，相異時為 T 的反相。將各位推得的輸出進位左移一位、最低位補零，即可一次檢查整個地址。捨棄最高位溢位，符合 32 位元回繞。

load、store 與原子操作均以 ADD 加立即數，原子操作的立即數為零。對齊檢查直接使用低兩位相加結果。實際匯流排地址仍由 ALU 產生。比對結果同時用於命中和清除重複觸發抑制狀態。

`trigger` 子模組末端新增輸入 `mem_offset`。使用位置式連接的外部整合須更新。預設模式下 `mem_addr` 仍是完整地址，可將 `mem_offset` 接零。提早比對時 `mem_addr` 改傳基址。另修正原本 `slot_enabled` 只傳入常數索引造成 Icarus 在設定寫入後可能保留 X 的問題，兩種模式都直接傳入設定值。

## P8 平行判斷停頓

X 推進的必要條件包含 W 可接受、無較舊的匯流排錯誤、無 debug 請求。因此在檢查推進時，可將尚未發出記憶體請求且有中斷或例外，與其他阻擋條件並列。原來的 `x_trap`、`x_dbg_enter` 仍各自決定實際例外或停機的優先順序。`dbg_state[2]` 直接使用 X 有效且受阻的條件，不增加暫存器或放寬輸出限制。

## TSMC 28 nm HPC+ 比較

BTB 16 筆，`BUS_ERR_EN=0`、`BP_EXPORT_REG=1`，兩個 latch 與 P1 至 P6 均開啟。PrimeTime 各掃六角，週期解析度為 1 ps。沿用 5% cell derate、80 ps setup 和 30 ps hold uncertainty，一般 I/O 各佔週期 40%，記憶體資料輸入固定 1.16 ns。P7、P8 分開驗證功能，合成和功耗取兩項同開。表內前版已含當時的 ECO。

| 組態 | LVT 最慢週期 | SVT 最慢週期 |
|---|---:|---:|
| P5 + P6 | 1705 ps | 6091 ps |
| P7 + P8 加重置與必要 hold 修正 | 1677 ps | 6159 ps |
| 再做各自的速度 ECO | 1672 ps | 6009 ps |

- LVT 最慢為 SS 0.81 V −40°C，586.51 → 598.09 MHz（+1.97%）。依 [ECO 流程](../flow/asic/reference/ECO.md) 先以 40 ps hold uncertainty 篩選兩個快角，在 104 個 D 端加入延遲。測試六組 CSR 讀回驅動後，三組在 1705 ps 時同為 +6.658 ps，採用經完整六角複驗的 d78_7，調整 U1669、U1663、U287。最後受限於 dm_acc_regno[3] 至 dm_acc_rdata[29]，尚未達到 600 MHz。DC 設定 1.5 ns 時 WNS 為 −61 ps。
- SVT 最慢為 SS 0.72 V −40°C，164.18 → 166.42 MHz（+1.36%）。先前的 Trigger 瓶頸解除後，乘法器限制速度。依本次失敗路徑替換 36 個全加器的進位元件，最慢週期改善 150 ps。若略過此步，頻率為 162.36 MHz。最終最慢路徑從 X 指令暫存器 bit 14 到 ibus_addr[31]。
- 在固定 6091 ps 的 SVT 最慢角，通過 mem_trigger_hit 至 dbg_state[2] 的 setup slack 由 +0.512 ps 提升至 +1239.082 ps。考慮所有到達 dbg_state[2] 的路徑後，最小裕量為 +628.177 ps。
- 最低 hold slack 分別為 LVT +10.434 ps、SVT +20.289 ps，兩份網表都通過冷暖重置。各 VT 有三角週期縮短、三角增加，逐角差異見 timing.csv。仍有 max transition、max fanout 或 min capacitance 違例。未做 APR、CTS 或寄生萃取，結果僅供合成階段比較。

### 面積與功耗

DC 在 ECO 前的面積，LVT 從 25,071.0 增至 25,098.7 µm²，SVT 從 22,794.5 增至 22,924.8 µm²。SVT TT 0.8 V 25°C 以 100 MHz 供鐘，使用 VCS 閘級 SAIF 和 PrimeTime。CoreMark 預熱 20,000 拍後取樣 50,000 拍，各版結束 PC、寫入次數及簽章一致，網路標註率 100%。

| SVT 組態 | 執行 µW | 其中 Trigger µW | WFI 供鐘 µW | 停鐘 µW |
|---|---:|---:|---:|---:|
| P5 + P6 | 548.739 | 11.4 | 102.476 | 10.990 |
| P7 + P8 進位調整前 | 551.596 | 15.1 | 102.359 | 11.021 |
| P7 + P8 最終 | 551.679 | 15.1 | 102.363 | 11.024 |

兩個 VT 追求最高頻率時可採用合併版與相應 ECO。固定頻率的 SVT 執行功耗增加 0.54%，重視這段程式執行功耗時建議保留 P5 + P6。若要再降低功耗，可優先評估資料 Trigger 未啟用時的輸入隔離。

## 可重現驗證

- Yosys SAT 檢查三項二值組合邏輯等價性，涵蓋 32 位元地址比對與 ALU 加法、兩種 RV32A 解碼、X 推進與停頓。此為局部證明，整顆 CPU 另以模擬驗證。
- Icarus 對照兩種地址比對實作 32,768 拍，涵蓋大小、方向、同時命中、取消及重複觸發抑制。三種開關組合交叉 FF 和 latch，逐拍比較原版和候選核心的停機、提交、匯流排及 stall。每組經三次停機恢復、四筆延遲存取及未對齊例外。另驗證外部中斷同拍命中 Trigger，以及較早 load 的匯流排錯誤。
- VCS／Spike 99/99 項通過。P7、P8 單開及兩者同開的 CoreMark 均為 1,040,668 與 957,599 拍，CRC 皆為 0x9f95。SVT ICG 模型下四組儲存方式均通過雙提交、整合取指及兩份 CoreMark。八組 FuseSoC lint 完成，仍有非致命警告。

從 M1B 根目錄依主頁準備工具與 ROM。局部測試需 Icarus、Yosys 及 Python，可用 PYTHON 指定直譯器。

```bash
bash dv/cpu/unit/trigger_stall/run.sh
source flow/lib/env.sh
export ISSUE_WIDTH=2 FETCH64=1 RF_LATCH=1 IBUF_LATCH=1
export Y_CARRY_SELECT=1 PIPELINED_BTB=1 MUL_FAST_WB=1 IBUF_SPARSE=1
export DBG_PARALLEL=1 INSTRET_FAST=1 TRIGGER_EARLY=1 STALL_PARALLEL=1
bash dv/perf/run_cm.sh "$PWD/build/p78-cm"
make -C dv/cpu/regress WORK="$PWD/build/p78-reg" all
COREMARK=1 WORK="$PWD/build/p78-unit" bash dv/cpu/unit/latch/run.sh
fusesoc --cores-root rtl run --target=lint_dual wisilicon:m1b:top:0.1.0 \
  --RF_LATCH=1 --IBUF_LATCH=1 --Y_CARRY_SELECT=1 --PIPELINED_BTB=1 \
  --MUL_FAST_WB=1 --IBUF_SPARSE=1 --DBG_PARALLEL=1 --INSTRET_FAST=1 \
  --TRIGGER_EARLY=1 --STALL_PARALLEL=1
```

本機 `build/trigger-stall/` 保存 timing.csv、focus.csv、power.csv、reports.tar.gz 及網表，均由 Git 忽略。eco_opt56 和 fast56 是前版 LVT 和 SVT，eco_fin78 已做重置及必要的 hold 修正，d78_7 和 carry78 是最終 LVT 和 SVT。以下命令可對本機留存的網表重播最後一步 ECO，輸出檔須為新檔。重新合成時應依新映射重選元件並複驗所有角落及功能。

```bash
d=build/trigger-stall
python3 flow/asic/reference/stall_lvt.py "$d/lvt-pre.v" "$d/lvt-replay.v"
python3 flow/asic/reference/mul_carry.py "$d/svt-pre.v" "$d/carry.rpt" "$d/svt-replay.v"
cmp "$d/lvt-replay.v" "$d/lvt.v"
cmp "$d/svt-replay.v" "$d/svt.v"
```
