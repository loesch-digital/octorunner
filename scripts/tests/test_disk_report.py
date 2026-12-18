import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class DiskReportTests(unittest.TestCase):
    def test_reports_checkout_caches_and_labels_shared_host_storage(self):
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory) / "repo with spaces"
            repo.mkdir()
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
            paths = [repo / name for name in ("DerivedData", "SPMCache", "Packages/OctoRunnerKit/.build")]
            for path in paths:
                path.mkdir(parents=True)
            stub = Path(directory) / "du"
            stub.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
            stub.chmod(0o755)
            result = subprocess.run(["bash", str(ROOT / "scripts/disk-report.sh"), str(repo)],
                                    env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}"},
                                    text=True, capture_output=True, check=True)
            for path in paths:
                self.assertIn(str(path.resolve()), result.stdout)
                self.assertTrue(path.is_dir())
            self.assertIn("Shared host storage", result.stdout)
