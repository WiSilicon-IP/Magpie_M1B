# M1B 核心形式驗證

在 Magpie_M1B repository 根目錄執行 `dv/formal/cpu/run.sh`。預設使用
`$HOME/project/tools/oss/oss-cad-suite-20261126/bin`（workspace 可用 `MAGPIE_WORKSPACE` 覆寫），可用 `OSS_CAD_BIN`
指定同一套工具的其他安裝位置。流程沿用 M1A `dv/formal/fpv` 的 SBY 與
`read_slang`，使用 ABC `bmc3` 和 SMTBMC／Bitwuzla。

每次執行在 `build/formal/cpu/run.*` 保留輸入快照、`input.sha256`、生成的 SBY 設定、各
job 的 log 和 VCD。RTL 來源由 `rtl/core.f` 讀取，路徑以 repository 根目錄
為基準。所有 job 讀取同一份快照。任何 assertion FAIL、未達 cover、timeout
或工具錯誤都會傳回非零。

## 單發射模型與範圍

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

## 執行

```bash
bash dv/formal/cpu/run.sh control reach
bash dv/formal/fpv/run_fpv.sh -r baseline -m prove -d 12 lockstep_cmp
grep 'DONE (PASS' build/formal/fpv/baseline/lockstep_cmp_prove.log
```

省略第一行的任務名稱可跑完整預設集合。第二行只驗證 DCLS 比較器，請核對第三行的結果。

## 雙發射模型

```bash
bash dv/formal/cpu/run.sh dual dual_reach
```

兩個任務使用 64-bit 取指、雙發射與匯流排錯誤回應，關閉 PMP、RV32A 及除錯。預設檢查 20 步。斷言涵蓋第二筆提交的來源與順序、同對 RAW、取指額度與錯誤取消。覆蓋點包括同目的寫回、第二條分支、延遲回應、錯誤撤銷與分支取消。這些檢查有深度限制，不涵蓋完整 ISA 等價性與整機安全簽核。

[DV9 與 DV10](../../../docs/dv910.md) 補入同暫存器寫回優先權及精確例外檢查。使用
`FV_MODE=prove bash dv/formal/cpu/run.sh dual` 可用 ABC PDR 執行無界證明，
另以 `bash dv/formal/cpu/run.sh dual_reach` 檢查 20 步內的可達情境。
