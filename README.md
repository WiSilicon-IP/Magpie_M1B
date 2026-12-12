# Magpie M1B

M1B 是從 Magpie M1A P1 衍生的獨立 RV32IMC 專案。目標為 F/X/W 三級、依序雙發射核心。版本 0.1.0 的 CPU 與 SoC 仍使用 32-bit 取指、單發射。P2 實驗模組在 `rtl/p2/` 獨立驗證。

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

## 整合介面

| FuseSoC core | target | 模組 |
|---|---|---|
| wisilicon:m1b:core | lint | core |
| wisilicon:m1b:top | lint | cpu_m1b_top |
| wisilicon:m1b:top | lint_axil | cpu_m1b_axil_top |
| wisilicon:m1b:top | lint_dcls | cpu_m1b_dcls_top |
| wisilicon:m1b:soc | lint、lint_fast | magpie_m1b_soc_top |
| wisilicon:m1b:fetch64 | lint | m1b_fetch64（獨立原型） |

原生介面、AXI4-Lite、DCLS、SoC 的頂層名稱已分開。保留 M1A 的內部模組名稱、暫存器位址、MIMPID 與軟體 ABI 作為基準。兩版需分開編譯。共用 IP、工具相依與授權來源記錄於 [upstream.json](docs/upstream.json)、[LICENSE](LICENSE) 和 [第三方聲明](THIRD_PARTY_NOTICES.html)。本專案未繼承 M1A 的簽核結論。
