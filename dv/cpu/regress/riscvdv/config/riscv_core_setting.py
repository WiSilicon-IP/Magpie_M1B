# Copyright 2019-2020 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0
# Modifications Copyright (c) 2026 WiSilicon.
# Derived from CHIPS Alliance riscv-dv target/rv32imc (https://github.com/chipsalliance/riscv-dv).
import math
from pygen_src.riscv_instr_pkg import (privileged_reg_t, satp_mode_t,
                                       riscv_instr_group_t, mtvec_mode_t,
                                       privileged_mode_t)

XLEN = 32
SATP_MODE = satp_mode_t.BARE
supported_privileged_mode = [privileged_mode_t.MACHINE_MODE]
unsupported_instr = []
supported_isa = [riscv_instr_group_t.RV32I, riscv_instr_group_t.RV32M, riscv_instr_group_t.RV32C]
supported_interrupt_mode = [mtvec_mode_t.DIRECT]
max_interrupt_vector_num = 1
support_pmp = 0
support_debug_mode = 0
support_umode_trap = 0
support_sfence = 0
support_unaligned_load_store = 0

NUM_FLOAT_GPR = 32
NUM_GPR = 32
NUM_VEC_GPR = 32
VECTOR_EXTENSION_ENABLE = 0
VLEN = 512
ELEN = 32
SELEN = 8
VELEN = int(math.log(ELEN) // math.log(2)) - 3
MAX_LMUL = 8
NUM_HARTS = 1

implemented_csr = [
    privileged_reg_t.MHARTID,
    privileged_reg_t.MSTATUS,
    privileged_reg_t.MIE,
    privileged_reg_t.MTVEC,
    privileged_reg_t.MSCRATCH,
    privileged_reg_t.MEPC,
    privileged_reg_t.MCAUSE,
    privileged_reg_t.MTVAL,
    privileged_reg_t.MIP,
    privileged_reg_t.CYCLE,
    privileged_reg_t.CYCLEH,
    privileged_reg_t.INSTRET,
    privileged_reg_t.INSTRETH,
]

custom_csr = []
