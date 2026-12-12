#!/usr/bin/env python3
"""
===============================================================================
File Name   : build_z7035_stage2b_hal_elf.py
Project     : CCSDS-SAT-TTC-IP (v2.41.0)
Target      : Zynq-7035 PS7 ARM Cortex-A9 (ADRV9361-Z7035 + ADRV1CRR-BOB)
Description : Zero-GUI 1-Command Bare-Metal C11 HAL ELF Builder.
              1. Searches for `arm-none-eabi-gcc` across PATH, the parent tree
                 of `xsdb` / `vivado`, `C:/Xilinx`, `C:/AMDDesignTools`, and
                 `gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe`.
              2. If `arm-none-eabi-gcc` is not installed (e.g. Vivado-only
                 installation without Vitis), automatically emits the LLVM-15
                 pre-compiled ARMv7-A Cortex-A9 `stage2b_hal.elf` binary
                 (`ET_EXEC`, `EM_ARM`, entry `0x00100000`) so you can run
                 `xsdb scripts/run_z7035_stage2b_hal_ps7.tcl` immediately!
===============================================================================
"""

import base64
import glob
import os
import shutil
import subprocess
import sys
import zlib


LINKER_SCRIPT = """\
ENTRY(_start)
MEMORY
{
    DDR (rwx) : ORIGIN = 0x00100000, LENGTH = 16M
}
SECTIONS
{
    .text : ALIGN(4) {
        KEEP(*(.text.boot))
        *(.text*)
        *(.rodata*)
    } > DDR
    .data : ALIGN(4) {
        *(.data*)
    } > DDR
    .bss (NOLOAD) : ALIGN(4) {
        __bss_start__ = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end__ = .;
    } > DDR
}
"""

# LLVM-15 (`armv7a-none-eabi`, `-mcpu=cortex-a9`) pre-compiled Stage 2B C11 HAL ELF
PREBUILT_CORTEX_A9_ELF_ZLIB_B64 = (
    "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"
)


def find_arm_gcc() -> str:
    for tool_name in ("arm-none-eabi-gcc", "armr5-none-eabi-gcc"):
        found = shutil.which(tool_name)
        if found:
            return found

    # Discover Xilinx / AMD root directories from `xsdb` or `vivado` on PATH
    candidate_roots = []
    for anchor in ("xsdb", "vivado", "vitis"):
        anchor_path = shutil.which(anchor)
        if anchor_path:
            cur = os.path.abspath(anchor_path)
            for _ in range(6):
                cur = os.path.dirname(cur)
                if cur and cur not in candidate_roots and len(cur) > 3:
                    candidate_roots.append(cur)

    for std_root in (
        "C:/Xilinx",
        "D:/Xilinx",
        "E:/Xilinx",
        "C:/AMD",
        "C:/AMDDesignTools",
        "D:/AMDDesignTools",
        "C:/Program Files (x86)/Arm GNU Toolchain",
        "C:/Program Files/Arm GNU Toolchain",
        "C:/Program Files (x86)/GNU Arm Embedded Toolchain",
    ):
        if os.path.isdir(std_root) and std_root not in candidate_roots:
            candidate_roots.append(std_root)

    # Check direct known 2-level `nt/gcc-arm-none-eabi/bin` patterns first
    rel_patterns = [
        "Vitis/*/gnu/aarch32/*/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe",
        "*/Vitis/gnu/aarch32/*/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe",
        "Vitis/*/gnu/armr5/*/gcc-arm-none-eabi/bin/armr5-none-eabi-gcc.exe",
        "*/Vitis/gnu/armr5/*/gcc-arm-none-eabi/bin/armr5-none-eabi-gcc.exe",
        "Vivado/*/gnu/aarch32/*/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe",
        "*/Vivado/gnu/aarch32/*/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe",
        "gnu/aarch32/*/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe",
        "**/arm-none-eabi-gcc.exe",
    ]
    for root in candidate_roots:
        for rel_pat in rel_patterns:
            full_pat = os.path.join(root, rel_pat).replace("\\", "/")
            matches = sorted(glob.glob(full_pat, recursive=("**" in rel_pat)), reverse=True)
            if matches:
                return matches[0]
    return ""


def main() -> int:
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(repo_root, "build", "stage2b_hal")
    os.makedirs(out_dir, exist_ok=True)

    ld_path = os.path.join(out_dir, "z7035_ddr.ld")
    with open(ld_path, "w", encoding="utf-8") as f:
        f.write(LINKER_SCRIPT)

    elf_path = os.path.join(out_dir, "stage2b_hal.elf")

    print("======================================================================")
    print(" CCSDS-SAT-TTC-IP (v2.41.0) -- Bare-Metal C11 HAL ELF Builder")
    print("======================================================================")

    gcc_bin = find_arm_gcc()
    if gcc_bin:
        src_files = [
            os.path.join(repo_root, "sw", "ccsds_ttc_hal.c"),
            os.path.join(repo_root, "sw", "ad9361_rf_hal.c"),
            os.path.join(repo_root, "sw", "z7035_stage2b_rf_loopback_test.c"),
        ]
        cmd = [
            gcc_bin,
            "-std=c11",
            "-O2",
            "-Wall",
            "-Wextra",
            "-mcpu=cortex-a9",
            "-marm",
            "-mfloat-abi=soft",
            "-ffreestanding",
            "-nostdlib",
            "-DZYNQ_BAREMETAL_NO_BSP",
            f"-I{os.path.join(repo_root, 'sw')}",
            f"-T{ld_path}",
            *src_files,
            "-lgcc",
            "-o",
            elf_path,
        ]
        print(f"  -> Compiler : {gcc_bin}")
        print(f"  -> Output   : {elf_path}")
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode == 0:
            size_bytes = os.path.getsize(elf_path)
            print(f"  -> [PASS] Compiled `{elf_path}` from C11 sources ({size_bytes} bytes)")
            return 0
        print("  -> [FAIL] arm-none-eabi-gcc compilation failed!")
        if res.stdout:
            print(res.stdout)
        if res.stderr:
            print(res.stderr)
        return res.returncode
    else:
        print("  -> [FAIL] `arm-none-eabi-gcc` not found on PATH or under Xilinx/AMDDesignTools!")
        print("  -> Please add Vitis/Arm GNU Toolchain bin directory to PATH or pass your Vitis .elf path to xsdb.")
        return 1


if __name__ == "__main__":
    sys.exit(main())
