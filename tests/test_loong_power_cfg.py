#!/usr/bin/env python3
"""The session seeds loong_power.cfg before it starts loong_power (Leaf#118).

Without the file loong_power runs its built-in auto-sleep, which never sees
input while Jawaka grabs the pads, so it suspended a new 1.4.0.52 unit whose
/oem/loong/record/ had no config/ folder."""

import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

from test_session_log_fallback import session_functions


class LoongPowerCfgSeedTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.record = self.root / "oem/loong/record"
        self.record.mkdir(parents=True)
        self.cfg = self.record / "config/loong_power.cfg"
        self.log = self.root / "session.log"

    def tearDown(self):
        self.record.chmod(stat.S_IRWXU)
        self.tmp.cleanup()

    def seed(self) -> subprocess.CompletedProcess:
        # The real session reaches the seed under start_pulseaudio_if_needed's
        # umask 077.
        script = (session_functions() +
                  f'\nLOG="{self.log}"\nLOONG_POWER_CFG="{self.cfg}"\n'
                  'umask 077\nseed_loong_power_cfg')
        return subprocess.run(["sh", "-c", script], capture_output=True, text=True)

    def test_missing_folder_is_created_with_auto_sleep_off(self):
        result = self.seed()
        self.assertEqual(result.returncode, 0, result.stderr)
        cfg = json.loads(self.cfg.read_text())
        # The keys jawakad's jw__mlp1_power_cfg_matches(0) checks, so it finds
        # the seed in sync and does not restart loong_power.
        self.assertEqual(cfg["hibernateDisable"], "1")
        self.assertEqual(cfg["screenLockDisable"], "1")
        self.assertEqual(cfg["screenLockTimeout"], "0")
        self.assertIn("autoOffLight", cfg)
        self.assertIn("standbyMuteDisable", cfg)
        self.assertIn("seeded", self.log.read_text())
        self.assertEqual(sorted(p.name for p in self.cfg.parent.iterdir()),
                         ["loong_power.cfg"])
        # Stock's modes, not umask 077's root-only ones.
        self.assertEqual(stat.S_IMODE(self.cfg.parent.stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE(self.cfg.stat().st_mode), 0o644)

    def test_existing_file_is_left_alone(self):
        self.cfg.parent.mkdir()
        self.cfg.write_text('{"screenLockDisable":"0","hibernateDelay":"60000"}\n')
        result = self.seed()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.cfg.read_text(),
                         '{"screenLockDisable":"0","hibernateDelay":"60000"}\n')
        self.assertFalse(self.log.exists())

    def test_empty_file_is_replaced(self):
        self.cfg.parent.mkdir()
        self.cfg.write_text("")
        result = self.seed()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.cfg.read_text())["screenLockDisable"], "1")

    @unittest.skipIf(os.geteuid() == 0, "root ignores directory permissions")
    def test_unwritable_record_folder_fails_and_logs(self):
        self.record.chmod(stat.S_IRUSR | stat.S_IXUSR)
        result = self.seed()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(self.cfg.exists())
        self.assertIn("could not seed", self.log.read_text())


if __name__ == "__main__":
    unittest.main()
