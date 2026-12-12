# M1B P2.0 core formal checks（3-stage core，原 m1b）

在 Magpie_M1B repository 根目錄執行 `dv/formal/cpu/run.sh`。預設使用
`$HOME/project/tools/oss/oss-cad-suite-20261126/bin`（workspace 可用 `MAGPIE_WORKSPACE` 覆寫），可用 `OSS_CAD_BIN`
指定同一套工具的其他安裝位置。流程沿用 M1A `dv/formal/fpv` 的 SBY 與
`read_slang`，使用 ABC `bmc3` 和 SMTBMC／Bitwuzla。

每次執行在 `out/run.*` 保留輸入快照、`input.sha256`、生成的 SBY 設定、各
job 的 log 和 VCD。RTL 來源由 `rtl/core.f` 讀取，路徑以 repository 根目錄
為基準。所有 job 讀取同一份快照。任何 assertion FAIL、未達 cover、timeout
或工具錯誤都會傳回非零。

## 模型與範圍

- `ISSUE_WIDTH=1`、`FETCH_QDEPTH=4`。Steps 0–1 為 reset，step 2
  起解除 reset。BMC depth 20 涵蓋 steps 0–19。
- 兩個 port 的 `gnt` 可逐 cycle 任意變化。`req && gnt` 在 clock edge
  接受一筆 request。每個 `rvalid` 取走 FIFO 最舊的未回覆 request，且
  cycle 開始時 FIFO 必須非空，因此當拍新接受的 request 最早下一拍能收到
  response。兩個 port 都允許任意延遲及同拍接受新 request 和回覆舊 request。
- FIFO entry 只記帳，因為介面沒有 response ID，且 `rdata` 完全自由。
  同一 instruction 位址可以回傳不同資料。IRQ inputs 自由，沒有 grant
  或 response 的 eventual progress 假設。OBI stability 由 assertion
  檢查，沒有用它篩除執行路徑。
- `c_valid` 是唯一的 commit slot。Commit provenance 用 X→W 的
  instruction token 核對，較舊的 W 可與較新的 X trap 同拍。MRET
  與 FENCE.I 的 redirect 檢查適用於未 trap 的 X 指令，trap redirect
  另行檢查。

## 目前結果（M1B P2.0 sign-off，2026-12-06）

`lane/m1a-v2.0-switch` `eac0bf6` 工作樹，RTL 指紋 `7c8ef4a2ee40`（`tools/check_signoff.py --fingerprint`）。
`dv/formal/cpu/run.sh` 的 24 個 jobs 全部 PASS，depth 20（steps 0–19）：

- 17 個 assertion jobs（10 個預設組態、6 個 feature groups、新增 `fetch_feat`），共 64 個 assertions，沒有反例。
  `fetch_feat` 在 feature 組態（`BUS_ERR_EN=1`、`RV32A=1`、`PMP_ENTRIES=4`、`DEBUG_EN=1`）下重新檢查
  `fetch_outstanding` / `fetch_credit`，因為 feature jobs 的 FIFO 記帳依賴 fetch 未回覆數有界。
- 7 個 cover jobs，34/34 個 covers 到達。
- 整輪 wall time 1165 秒（23 jobs）＋ 19 秒（`fetch_feat`）。

Sign-off 依 `release/signoff.json` 的 sby 準則把這些 jobs 列為 bounded-only。

`FV_MODE=prove dv/formal/cpu/run.sh` 以 ABC PDR 做無界證明（跳過 cover jobs）。這一輪試跑中有 13 個 jobs 收斂為 PASS：
`data`、`fetch`、`fetch_feat`、`fence`、`control`、`idle_rd`、`obi_req`、`obi_we`、`obi_be`、`pmp_refetch`、`debug`、
`step`、`atomics`。另外 4 個（`obi_addr`、`obi_wdata`、`ownership`、`faults`）在約 20 分鐘內沒有收斂，便停止。
為確認 PDR 不是空泛通過，將 `data_outstanding` 改成 `<= 1`、`fetch_credit` 改成 `<= FETCH_QDEPTH - 1`，
PDR 分別在 frame 9 和 frame 6 找到反例。這些 prove 結果只作補充，不列入 sign-off。

以下「結果」與「反例」兩節是 2026-12-03 修正前的歷史紀錄。

## 結果（歷史，2026-12-03）

`lane/m1b-w2` 工作樹快照 `out/run.r9PVibmO`，`core.v` SHA-256
`8a7e5d0af8881262d287b1de08f145ce8a432518239b492ba62ac36c92ce92c7`。
21 個 assertions 中 17 PASS、4 FAIL、0 UNKNOWN。4 個 cover 全部到達。
PASS 表示在 depth 20 內沒有反例。

| Assertion | 結果 | 檢查內容 |
|---|---|---|
| `data_outstanding` | PASS | 已接受未回覆的 data requests ≤ 2 |
| `data_w_has_request` | PASS | W 等 data response 時，至少有一筆尚未回覆 |
| `data_request_ownership` | PASS | Data scoreboard 等於 W 的記憶體指令與 X 已接受的 request 數量總和 |
| `data_w_entry_accepted` | PASS | 記憶體指令進入 W 時，request 已於當拍或先前被接受 |
| `data_response_owned_by_w` | PASS | 每筆 data response 都有等待它的 W |
| `obi_req` | FAIL | 等待 grant 時保持 `d_req` |
| `obi_addr` | PASS | 等待 grant 時保持 `d_addr` |
| `obi_we` | PASS | 等待 grant 時保持 `d_we` |
| `obi_be` | PASS | 等待 grant 時保持 `d_be` |
| `obi_wdata` | FAIL | 等待 grant 時保持 `d_wdata`，包含 reads |
| `fetch_outstanding` | PASS | 已接受未回覆的 fetch requests ≤ `FETCH_QDEPTH` |
| `fetch_credit` | PASS | 未回覆的 fetch requests 加 fetch queue occupancy ≤ `FETCH_QDEPTH` |
| `rf_no_x0_write` | PASS | `rf_we` 為 1 時，`rf_wa != 0` |
| `commit_single` | PASS | 每拍至多一個有效 commit，來自完成的 W |
| `commit_no_write_rd` | PASS | 有效 commit 無 RF 寫入時，`c_rd == 0` |
| `no_write_rd_any_cycle` | FAIL | 每拍無 RF 寫入時都要求 `c_rd == 0` |
| `commit_no_trapping_x` | PASS | 每筆 commit 都來自曾進入 W 且當時未 trap 的 X instance |
| `fencei_w_empty` | FAIL | FENCE.I redirect 時 W 必須為空 |
| `mret_target` | PASS | MRET redirect target 等於 `mepc_o` |
| `trap_target` | PASS | X trap 必須 redirect 至 `mtvec_o` |
| `x_trap_excludes_advance` | PASS | `x_trap` 與 `x_adv` 不同拍 |

| Cover | 結果 | 首次到達 step |
|---|---|---:|
| `load_use_stall` | PASS | 6 |
| `mispredict_redirect` | PASS | 5 |
| `synchronous_trap` | PASS | 5 |
| `interrupt_taken` | PASS | 7 |

## 反例（歷史，已於 2026-12-04 修正）

以下 trace 路徑皆相對於 `out/run.r9PVibmO/`。Clocked OBI assertions
在 SBY log 的報告 step 比 VCD 中首次變動的狀態晚一拍。

- **`obi_req`，報告 step 9。** Steps 5–6 啟用中斷。Step 7 的
  `d_req=1, d_gnt=0`，step 8 的 external IRQ 使
  `x_irq=x_trap=1`。此時 `d_gnt=1`，但 `d_req` 已被撤回。
  `x_irq` 允許在 request 尚未接受時進入，`d_req` 受 `!x_trap`
  控制。補充 cover 以 `lw x1,0(x0)` 重現相同行為，於 step 9 到達。
  [RTL trap](../../../rtl/core.v#L387) · [RTL request](../../../rtl/core.v#L411) · [反例 VCD](out/run.r9PVibmO/job_obi_req/engine_0/trace.vcd) · [LW VCD](out/run.r9PVibmO/diagnostic_reach/engine_0/trace1.vcd)
- **`obi_wdata`，報告 step 8。** Steps 6–7 的 X 是同一筆等待 grant
  的 read，`d_req=1, d_gnt=0, d_we=0`。較舊 load 在 step 6
  回覆並寫回 x8，X 的 `rs2_v` 因而改變，`d_wdata` 由
  `0x00000000` 變為 `0x80808080`。RTL 在 read 時也輸出以
  `rs2_v` 計算的 `st_wdata`。這是要求 read/write 都保持
  `d_wdata` 的反例。 [RTL LSU](../../../rtl/core.v#L374) · [RTL payload](../../../rtl/core.v#L411) · [反例 VCD](out/run.r9PVibmO/job_obi_wdata/engine_0/trace.vcd)
- **`no_write_rd_any_cycle`，step 6。** Load 已進入 W，response
  尚未到，`c_valid=0, rf_we=0, c_rd=2`。`c_rd` 由
  `w_we/w_rd` 決定，未受 `w_done` gating。補充 cover 以
  `lw x1,0(x0)` 重現 `c_rd=1` 的情況，於 step 6 到達。
  [RTL commit outputs](../../../rtl/core.v#L496) · [反例 VCD](out/run.r9PVibmO/job_idle_rd/engine_0/trace.vcd) · [LW VCD](out/run.r9PVibmO/diagnostic_reach/engine_0/trace0.vcd)
- **`fencei_w_empty`，step 10。** Step 5 在 PC 0 的 taken branch
  跳到 `0xfffffffc` 並更新 BTB。Step 8 該目標位址的 load 進入 W
  等 response，PC 0 的下一次 fetch 回傳 FENCE.I 並帶著舊的 taken
  prediction。Step 10 有 `w_valid=1, w_done=0, x_trap=0,
  x_adv=0`，但 `x_mispred=1` 使 `x_redirect=1`，目標為
  `0x00000004`。`redir_ctl` 的 mispredict 分支可繞過 FENCE.I
  專用的 `x_fence_wait`。此 trace 依賴同一位址取回不同 instruction
  words，固定 instruction image 下的可達性未驗證。
  [RTL redirect](../../../rtl/core.v#L403) · [反例 VCD](out/run.r9PVibmO/job_fence/engine_0/trace.vcd)

## 檔案

- `fv_m1b.sv` 提供 formal 環境、assertions 與 covers。
- `run.sh` 從 RTL filelist 建立並執行 SBY tasks。
- `README.md` 記錄執行方式、結果與反例。
- `.gitignore` 忽略 `out/` 工具產物，包含本次 log、VCD 和補充 cover。

## Update 2026-12-04 (after RTL fixes)

The four failures above were resolved; `dv/formal/cpu/run.sh` now returns 0 (all assertions PASS, all covers reached).
- `obi_req` (real bug): an interrupt could withdraw a data request that was waiting for grant. Fixed in
  `core.v`: `d_req_wait` blocks interrupts while a presented request is not yet granted.
- `fencei_w_empty` (real bug): a stale BTB prediction on a FENCE.I word (after code modification) made a mispredict
  redirect before W was empty and suppressed FENCE.I's own refetch. Fixed: no redirect from X while FENCE.I waits.
- `no_write_rd_any_cycle`: `c_rd` / `c_wdata` are now 0 when nothing commits (verification port only).
- `obi_wdata`: property narrowed to writes (`!d_we || $stable(d_wdata)`); write data is don't-care for a read.

## Task 11（B）功能啟用驗證

```sh
dv/formal/cpu/run.sh
dv/formal/cpu/run.sh ownership ownership_reach faults faults_reach
dv/formal/cpu/run.sh atomics atomics_reach pmp_refetch pmp_refetch_reach debug debug_reach step step_reach
```

既有 jobs 使用預設參數。新增 jobs 同時設 `BUS_ERR_EN=1`、
`PMP_ENTRIES=4`、`RV32A=1`、`DEBUG_EN=1`，保留 `FETCH_QDEPTH=4`
與 depth 20。每批最多兩個 SBY jobs，每個 job 的 timeout 為 180 秒。
`*_reach` 獨立產生 cover witness，即使同組的 BMC 找到反例仍會執行。
`batch.*.log` 與 `sby.log` 記錄 solver 結果和到達步數，
`runtime.txt` 記錄整輪 wall time。

| Job | 檢查內容 |
|---|---|
| `ownership` | 由 data acceptance 產生 token，跟隨動態指令由 X 移至 W；核對 W 的 response ownership；AMO read 使用獨立 token，留在 X 消費 response。 |
| `faults` | W 有可能回報 data bus error 時禁止 younger acceptance；PMP、misaligned 與 fetch fault 不發 data request。核對 trap report 與下一拍的 `mcause`、`mtval`、`mepc`，以及 W fault 的 flush、RF/commit gating 和 `minstret` 回退。 |
| `atomics` | 以接受的 bus beats 驗證 AMO 先讀再寫至同址。用 LR commit 建立 reservation scoreboard，檢查 SC 成敗、LR/SC/AMO 的 rd，以及 trap、SC、AMO、同 word store 清 reservation。 |
| `pmp_refetch` | 追蹤 PMP CSR write 後的 redirect、第一筆 target request、舊 FIFO responses 的丟棄及第一筆新 instruction handoff。 |
| `debug` | 驗證 halted 時的 commit/request gating、abstract access、entry 原因優先序、`dpc` 擷取，以及 resume redirect 和首筆進入 X 的 PC。 |
| `step` | 從 `dcsr.step` resume 開始追蹤第一條 advance 或 trap，禁止第二條 advance/commit，在下一個可 halt 的邊界驗證進入 debug。 |

`i_err`、`d_err`、IRQ 與 debug inputs 均為自由輸入。Bus assumptions
沿用前述 FIFO 模型，允許無限等待。Request/response、refetch 與
single step assertions 因此檢查有事件時的 safety，cover 提供完成案例。
Step 可由另一個 debug 原因提早打斷，`dcsr.stepie` 開啟時 IRQ 依 RTL
規則優先。PMP 此輪涵蓋 4 entries、預設 granularity。Fault 檢查以
pipeline 中的 fault flags 與 PMP comparator 結果為起點。

`input/` 與 `input.sha256` 保留原始輸入。SBY 使用的 `frontend/`
副本只對 `csr.v` 和 `trigger.v` 的預設 static function 加
`automatic`。這些函式只在單次呼叫內使用 arguments 和暫存值，
改用各呼叫獨立的 locals 可避免 `read_slang` 將不同 callers 接成
多重驅動。工具副本另存 `frontend.sha256`，elaboration 後以
`check -assert` 檢查結構。Repository 的 RTL 直接保留原樣。

### 實測結果

`lane/m1b-w2`，基於 `b93f9b2` 的工作樹快照
[`out/run.Ub0u1uhC`](out/run.Ub0u1uhC/sby.log)。
`core.v` SHA-256 為
`c9ce40fc2e592325d845556d54e58f475ef0f3c0f3f873f7dcdcda0eec73ade7`。
既有 10 個 BMC jobs 的 21 個 assertions 均通過 depth 20（steps 0–19），
每 job wall time 9–57 秒。基礎 `reach` 用時 6 秒，4 個 covers 均在
steps 5–7 到達。以下時間採 SBY 的 elapsed clock time，包含模型建立與 trace 輸出。

| 功能 | BMC 結果 | BMC wall time | Cover 到達數、首次步數 | Cover wall time |
|---|---|---:|---|---:|
| `ownership` | PASS，depth 20 | 152 秒 | 2/2，step 6 | 9 秒 |
| `faults` | PASS，depth 20 | 91 秒 | 8/8，steps 5–9 | 46 秒 |
| `atomics` | PASS，depth 20 | 153 秒 | 8/8，steps 6–9 | 43 秒 |
| `pmp_refetch` | FAIL，step 11 | 18 秒 | 2/2，step 7 | 13 秒 |
| `debug` | PASS，depth 20 | 50 秒 | 7/7，steps 2–10 | 61 秒 |
| `step` | FAIL，step 13 | 78 秒 | 2/2，steps 12、14 | 121 秒 |

整輪 wall time 為 846 秒，exit code 為 2。共 33/33 個 covers 到達（基礎 4、新增 29）。兩個 FAIL jobs
各在首個反例停止，該組其他 assertions 的 depth 20 結果仍待驗證。
各 cover 的詳細步數與 witness 路徑見各 job 的 `PASS` 檔。

### RTL 反例

- **PMP refetch（step 11）。** Step 10 的 X 是位於 `0xfffffffe` 的
  `pmpaddr0` CSR 指令。W 的較舊 load 正在等 response，`x_adv=0`，
  `x_mispred=1` 仍觸發至 `0x2` 的 redirect 並設置 `x_redirected`。
  Step 11 收到無錯誤的 response，`x_csr_wr_now=1`，但
  `x_redirected=1` 使 `x_redirect=0`。此 witness 的 CSR operand 為
  0，且 instruction port 允許同址回傳不同資料。失敗點是 CSR write
  當拍缺少 refetch redirect。
  [RTL redirect 條件](../../../rtl/core.v#L638) · [redirect 記錄](../../../rtl/core.v#L675) · [反例 VCD](out/run.Ub0u1uhC/job_pmp_refetch/engine_0/trace.vcd)
- **PMP 權限補充反例（step 12，79 秒）。** 同一份 RTL 快照中，step 10
  提前 redirect，step 12 寫入 `pmpcfg0` 時仍有 `x_redirected=1`。
  `pmpaddr0=0`，新設定將 entry 0 改成鎖定的 NA4 且 `X=0`，
  涵蓋下一條指令的 `fd_pc=0x2`。同拍 `fd_take=1`、`fd_pfault=0`，
  因此下一條指令以舊權限交付 X。此 witness 證實錯誤的 handoff，
  尚未追蹤該指令的 commit。此補充檢查時間另計。
  [補充 SBY 設定](out/run.Ub0u1uhC/diagnostic/pmp_permission.sby) · [補充 VCD](out/run.Ub0u1uhC/diagnostic/job_pmp_refetch/engine_0/trace.vcd)
- **Single-step（step 13）。** Step 11 的 stepped load 從 X 進入 W。
  Step 12 的下一條指令為 REM，`step_done=1`、`x_dbg_req=1`，
  且 W 尚未完成。此時 `div_start=1`。Step 13 的 load 完成並 commit，
  此時 `div_started=1` 令 `x_started=1`、`x_dbg_req=0`，
  失去在此指令邊界 halt 的機會。Trace 顯示 younger divider 提早啟動，
  結尾時 commit 數為一。
  [RTL DIV start](../../../rtl/core.v#L653) · [debug started gating](../../../rtl/core.v#L535) · [反例 VCD](out/run.Ub0u1uhC/job_step/engine_0/trace.vcd)
