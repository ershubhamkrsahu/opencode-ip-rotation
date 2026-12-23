import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import opencode_ip_rotation as oipr


class TestOpenCodeIpRotationWin(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_extract_rotator_source_and_write_shims(self) -> None:
        sh_path = Path(__file__).resolve().parent / "opencode-ip-rotation.sh"
        src = oipr.extract_rotator_source(sh_path)
        self.assertIn("def run_daemon(", src)
        self.assertIn("def install_opencode_cmd(", src)

        bin_dir = self.home / "bin"
        oipr.write_windows_shims(bin_dir)
        self.assertTrue((bin_dir / "opencode.cmd").exists())
        self.assertTrue((bin_dir / "opencode-ip-rotation.cmd").exists())
        self.assertIn("OIPR_AS_OPENCODE=1", (bin_dir / "opencode.cmd").read_text(encoding="utf-8"))

    def test_config_roundtrip_via_extracted_rotator(self) -> None:
        sh_path = Path(__file__).resolve().parent / "opencode-ip-rotation.sh"
        rot = self.home / "rotator.py"
        rot.write_text(oipr.extract_rotator_source(sh_path), encoding="utf-8")
        cfg = self.home / "config.json"

        with (
            patch.object(oipr, "ROTATOR_PY", rot),
            patch.object(oipr, "CONFIG_FILE", cfg),
            patch.object(oipr, "CONFIG_DIR", self.home),
            patch.object(oipr, "STATE_DIR", self.home / "state"),
            patch.object(oipr, "LIB_DIR", self.home),
            patch.object(oipr, "ENV_FILE", self.home / "env"),
            patch.object(oipr, "PID_FILE", self.home / "state" / "rotator.pid"),
            patch.object(oipr, "LOG_FILE", self.home / "state" / "rotator.log"),
        ):
            oipr.run_rotator_cmd("config", "init-config", str(cfg), "/usr/bin/true")
            self.assertEqual(oipr.main(["proxies", "add", "Server1=http://u:p@127.0.0.1:8888"]), 0)
            self.assertEqual(oipr.main(["mode", "direct"]), 0)
            data = oipr.load_cfg()
            self.assertEqual(data["mode"], "direct")
            self.assertEqual(len(data["proxies"]), 1)


if __name__ == "__main__":
    unittest.main()
