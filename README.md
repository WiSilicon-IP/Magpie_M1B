# Magpie M1B

M1B 是從 Magpie M1A P1 衍生的獨立 RV32IMC 專案。採 F/X/W 三級管線。CPU 與 SoC 預設為 32-bit 取指、單發射。64-bit 前端可選單發射或依序雙發射。

- [P2 設計與驗收計畫](docs/p2.md)
- [來源版本與選取清單](docs/upstream.json)
- [M1A 配對模型及限制](docs/pairing-review.md)
- [SoC IP-XACT](release/ipxact/index.html)

## 基準驗證

由專案根目錄執行。開源流程需要 FuseSoC、Verilator、Python 3.12、PyYAML、C++17 與 GNU Make。形式驗證使用 OSS CAD Suite。

```bash
python3 tools/check_fusesoc.py
python3 tools/gen_config.py --check
bash dv/cpu/unit/align2/run.sh
bash dv/cpu/unit/fetch64/run.sh
bash dv/formal/cpu/run.sh control reach
```

VCS 流程另需 Spike、RISC-V GCC 及 riscv-arch-test 版本 `a3b7f0c2cf89652b8a0cba3146890c512ff8ba44`。用 `ARCH_TEST` 指定測試套件目錄。CoreMark 使用自行提供的 RV32IMC 四次迭代映像，預設讀取 `build/roms/{o2,ibex}/rom.hex`，可用 `COREMARK_ROMS` 改根目錄。ROM 映像不進版控。

```bash
source flow/lib/env.sh
make -C dv/cpu/regress all
bash dv/soc/run_soc_tests.sh
bash dv/perf/run_cm.sh
```

## P2a　64-bit 取指實驗

由專案根目錄執行。兩組 SoC 測試使用不同輸出目錄。比較腳本需要上述兩個四次迭代 ROM。

```bash
source flow/lib/env.sh
bash dv/cpu/unit/ifetch/run.sh
FETCH64=1 make -C dv/cpu/regress WORK="$PWD/build/p2/reg64" all
SOC_WORK="$PWD/build/p2/native" SOC_VCS_EXTRA="+define+M1B_FETCH64" bash dv/soc/run_soc_tests.sh
SOC_WORK="$PWD/build/p2/split" SOC_VCS_EXTRA="+define+M1B_FETCH64 +define+M1B_SPLIT" bash dv/soc/run_soc_tests.sh
bash dv/perf/compare_fetch.sh
```

選用 `FETCH64=1` 時，核心 I 端資料寬度為 64 位，錯誤位元依低、高字分別為 `i_err[0]`、`i_err[1]`。請使用內建預測器、4 個佇列額度與至少 4 筆的二次方 BTB。SoC 需 `BUS_ERR_EN=1`、`LOCKSTEP=0`。AXI4-Lite 與 DCLS 獨立封裝仍維持 32-bit。速度與適用範圍見 [P2a 驗證紀錄](docs/p2a.md)。

## P2b-0　依序雙發射

核心、原生 CPU 頂層與 SoC 可設 `FETCH64=1`、`ISSUE_WIDTH=2`。SoC 另需 `BUS_ERR_EN=1`、`LOCKSTEP=0`。共用分支判定和重新導向，第二條可執行簡單 ALU 或控制轉移。具體限制與計時條件見 [雙發射驗證紀錄](docs/p2b.md)。

| CPU 配置 | 平衡型 CoreMark/MHz | 速度優先 CoreMark/MHz |
|---|---:|---:|
| 32-bit 單發射 | 3.078 | 3.355 |
| 64-bit 單發射 | 3.096 | 3.364 |
| 64-bit 雙發射 | 3.838 | 4.180 |

28 nm 合成的雙發射面積為 29,888.7 µm²，較相同取指寬度的單發射增加 22.1%。2 ns 目標下最差裕量為 −0.337 ns，尚未達成全路徑時序。詳見[合成比較](docs/p2b.md#28-nm-合成比較)。

以上是四次迭代、同步單週期記憶體、關閉匯流排錯誤回報的核心模擬估算。啟用與 SoC 相同的精確匯流排錯誤回報後，雙發射兩組得分為 3.817 和 4.156。從根目錄執行下列命令可驗證雙提交並比較三種模式。

```bash
source flow/lib/env.sh
bash dv/cpu/unit/dual/run.sh
ISSUE_WIDTH=2 bash dv/cpu/unit/ifetch/run.sh
ISSUE_WIDTH=2 make -C dv/cpu/regress WORK="$PWD/build/p2b/reg" all
ISSUE_WIDTH=2 bash dv/perf/compare_fetch.sh
BUS_ERR_EN=1 ISSUE_WIDTH=2 bash dv/perf/compare_fetch.sh
SOC_WORK="$PWD/build/p2b/native" SOC_VCS_EXTRA="+define+M1B_FETCH64 +define+M1B_DUAL" bash dv/soc/run_soc_tests.sh
SOC_WORK="$PWD/build/p2b/split" SOC_VCS_EXTRA="+define+M1B_FETCH64 +define+M1B_DUAL +define+M1B_SPLIT" bash dv/soc/run_soc_tests.sh
bash dv/formal/cpu/run.sh dual dual_reach
```

## 整合介面

| FuseSoC core | target | 模組 |
|---|---|---|
| wisilicon:m1b:core | lint、lint64、lint_dual | core |
| wisilicon:m1b:top | lint、lint64、lint_dual | cpu_m1b_top |
| wisilicon:m1b:top | lint_axil | cpu_m1b_axil_top |
| wisilicon:m1b:top | lint_dcls | cpu_m1b_dcls_top |
| wisilicon:m1b:soc | lint、lint_fast、lint64、lint_dual | magpie_m1b_soc_top |
| wisilicon:m1b:fetch64 | lint | m1b_fetch64（獨立原型） |

原生介面、AXI4-Lite、DCLS、SoC 的頂層名稱已分開。保留 M1A 的內部模組名稱、暫存器位址、MIMPID 與軟體 ABI 作為基準。兩版需分開編譯。共用 IP、工具相依與授權來源記錄於 [upstream.json](docs/upstream.json)、[LICENSE](LICENSE) 和 [第三方聲明](THIRD_PARTY_NOTICES.html)。本專案未繼承 M1A 的簽核結論。
