#!/usr/bin/env python3
"""RK817 POWER_EN_SAVE clear at Leaf boot (platform.d/01-rk817-power-en-save.sh).

Runs the real hook against a fake device: a device-tree compatible file, an
I2C sysfs tree, i2cget/i2cset stubs over a directory of register files, and a
FIFO standing in for /sys/rk8xx/rk8xx_dbg, read by a thread that applies each
"w ADDR VALUE" to the same register files the way the driver's regmap_write
does.
"""

import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest


ROOT = Path(__file__).resolve().parents[1]
HOOK = ROOT / "device/mlp1/platform.d/01-rk817-power-en-save.sh"

I2CGET = r'''#!/bin/sh
echo "i2cget $*" >> "$TEST_ROOT/events"
[ -f "$TEST_ROOT/i2c-fails" ] && exit 1
[ "$1" = -f ] && [ "$2" = -y ] || exit 2
f="$TEST_ROOT/chip/$3-$4/$5"
[ -f "$f" ] || exit 1
cat "$f"
'''

I2CSET = r'''#!/bin/sh
echo "i2cset $*" >> "$TEST_ROOT/events"
[ "$1" = -f ] && [ "$2" = -y ] || exit 2
echo "$6" > "$TEST_ROOT/chip/$3-$4/$5"
'''


class Rk817PowerEnSaveTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name, body in (("i2cget", I2CGET), ("i2cset", I2CSET)):
            path = self.bin / name
            path.write_text(body)
            path.chmod(0o755)
        self.compatible = self.root / "compatible"
        self.compatible.write_bytes(b"rockchip,rk3566-evb2-lp4x-v10\0rockchip,rk3566\0")
        self.devices = self.root / "i2c-devices"
        self.add_i2c_device("i2c-0", "rk3x-i2c")
        self.add_i2c_device("0-001c", "tcs4525")
        self.add_i2c_device("0-0020", "rk817")
        self.chip = self.root / "chip" / "0-0x0020"
        self.chip.mkdir(parents=True)
        self.dbg = self.root / "rk8xx_dbg"
        self.dbg_commands = []
        self.dbg_thread = None

    def tearDown(self):
        if self.dbg_thread:
            with open(self.dbg, "w") as f:
                f.write("stop\n")
            self.dbg_thread.join(5)
        self.tmp.cleanup()

    def add_i2c_device(self, name, kernel_name):
        d = self.devices / name
        d.mkdir(parents=True)
        (d / "name").write_text(kernel_name + "\n")

    def set_regs(self, save0, save1):
        (self.chip / "0x99").write_text(save0 + "\n")
        (self.chip / "0xa4").write_text(save1 + "\n")

    def regs(self):
        return ((self.chip / "0x99").read_text().strip(),
                (self.chip / "0xa4").read_text().strip())

    def start_driver_node(self):
        os.mkfifo(self.dbg)

        def serve():
            while True:
                with open(self.dbg) as f:
                    data = f.read()
                for line in data.splitlines():
                    if line == "stop":
                        return
                    self.dbg_commands.append(line)
                    cmd, addr, value = line.split()
                    assert cmd == "w"
                    (self.chip / f"0x{int(addr, 16):02x}").write_text(
                        f"0x{int(value, 16):02x}\n")

        self.dbg_thread = threading.Thread(target=serve, daemon=True)
        self.dbg_thread.start()

    def run_hook(self):
        env = dict(os.environ)
        env.update({
            "PATH": f"{self.bin}:{env['PATH']}",
            "TEST_ROOT": str(self.root),
            "UMRK_RK817_DT_COMPATIBLE": str(self.compatible),
            "UMRK_RK817_I2C_DEVICES": str(self.devices),
            "UMRK_RK817_DBG_NODE": str(self.dbg),
        })
        result = subprocess.run(["sh", str(HOOK)], env=env, capture_output=True,
                                text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        return result.stdout

    def events(self):
        path = self.root / "events"
        return path.read_text().splitlines() if path.exists() else []

    def test_clean_chip_is_left_alone_quietly(self):
        self.set_regs("0x00", "0x00")
        self.start_driver_node()
        self.assertEqual(self.run_hook(), "")
        self.assertEqual(self.events(), ["i2cget -f -y 0 0x0020 0x99",
                                         "i2cget -f -y 0 0x0020 0xa4"])
        self.assertEqual(self.dbg_commands, [])

    def test_mainline_leftover_is_cleared_through_the_driver(self):
        # What a Green Genes card's mainline U-Boot leaves (2026-12-02).
        self.set_regs("0x7f", "0x07")
        self.start_driver_node()
        out = self.run_hook()
        self.assertEqual(self.regs(), ("0x00", "0x00"))
        self.assertEqual(self.dbg_commands, ["w 99 0", "w a4 0"])
        self.assertFalse(any(e.startswith("i2cset") for e in self.events()))
        self.assertIn("SAVE0 (0x99)=0x7f SAVE1 (0xa4)=0x07 on i2c-0 0x0020", out)
        self.assertIn(f"cleared via {self.dbg}", out)

    def test_falls_back_to_i2cset_without_the_driver_node(self):
        self.set_regs("0x7f", "0x07")
        out = self.run_hook()
        self.assertEqual(self.regs(), ("0x00", "0x00"))
        self.assertIn("i2cset -f -y 0 0x0020 0x99 0x00", self.events())
        self.assertIn("i2cset -f -y 0 0x0020 0xa4 0x00", self.events())
        self.assertIn("SAVE0 (0x99)=0x7f", out)
        self.assertIn("cleared via i2cset (no driver node", out)

    def test_save1_alone_is_cleared_too(self):
        self.set_regs("0x00", "0x07")
        self.start_driver_node()
        self.run_hook()
        self.assertEqual(self.regs(), ("0x00", "0x00"))

    def test_other_soc_is_never_touched(self):
        self.compatible.write_bytes(b"rockchip,rk3568-evb\0rockchip,rk3568\0")
        self.set_regs("0x7f", "0x07")
        self.start_driver_node()
        self.assertEqual(self.run_hook(), "")
        self.assertEqual(self.events(), [])
        self.assertEqual(self.regs(), ("0x7f", "0x07"))

    def test_missing_device_tree_is_never_touched(self):
        self.compatible.unlink()
        self.set_regs("0x7f", "0x07")
        self.assertEqual(self.run_hook(), "")
        self.assertEqual(self.events(), [])

    def test_no_rk817_is_never_touched(self):
        (self.devices / "0-0020" / "name").write_text("rk809\n")
        self.set_regs("0x7f", "0x07")
        self.assertEqual(self.run_hook(), "")
        self.assertEqual(self.events(), [])

    def test_unreadable_registers_are_left_alone(self):
        self.set_regs("0x7f", "0x07")
        (self.root / "i2c-fails").touch()
        self.start_driver_node()
        out = self.run_hook()
        self.assertIn("could not read", out)
        self.assertEqual(self.dbg_commands, [])
        self.assertEqual(self.regs(), ("0x7f", "0x07"))

    def test_hook_is_executable(self):
        self.assertTrue(os.access(HOOK, os.X_OK))


if __name__ == "__main__":
    unittest.main()
