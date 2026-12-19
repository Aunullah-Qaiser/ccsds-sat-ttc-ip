#!/usr/bin/env python3
"""
CCSDS-SAT-TTC-IP (v2.41.0) -- Stage 3 Bare-Metal C11 Characterization ELF Builder
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_z7035_stage2b_hal_elf as base_builder
import subprocess


def main() -> int:
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(repo_root, "build", "stage3_hal")
    os.makedirs(out_dir, exist_ok=True)
    ld_path = os.path.join(out_dir, "z7035_ddr.ld")
    with open(ld_path, "w", encoding="utf-8") as f:
        f.write(base_builder.LINKER_SCRIPT)

    elf_path = os.path.join(out_dir, "stage3_hal.elf")
    gcc_bin = base_builder.find_arm_gcc()
    if not gcc_bin:
        print("  -> [FAIL] `arm-none-eabi-gcc` not found!")
        return 1

    src_files = [
        os.path.join(repo_root, "sw", "ccsds_ttc_hal.c"),
        os.path.join(repo_root, "sw", "ad9361_rf_hal.c"),
        os.path.join(repo_root, "sw", "z7035_stage3_char_test.c"),
    ]
    cmd = [
        gcc_bin, "-std=c11", "-O2", "-Wall", "-Wextra",
        "-mcpu=cortex-a9", "-marm", "-mfloat-abi=soft",
        "-ffreestanding", "-nostdlib", "-DZYNQ_BAREMETAL_NO_BSP",
        f"-I{os.path.join(repo_root, 'sw')}", f"-T{ld_path}",
        *src_files, "-lgcc", "-o", elf_path,
    ]
    print(f"  -> Compiler : {gcc_bin}")
    print(f"  -> Output   : {elf_path}")
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode == 0:
        print(f"  -> [PASS] Compiled `{elf_path}` ({os.path.getsize(elf_path)} bytes)")
        return 0
    print("  -> [FAIL] arm-none-eabi-gcc compilation failed!")
    if res.stdout:
        print(res.stdout)
    if res.stderr:
        print(res.stderr)
    return res.returncode


if __name__ == "__main__":
    sys.exit(main())
