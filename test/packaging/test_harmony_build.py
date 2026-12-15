"""Exercise the incremental build cache without Flutter, signing or network access."""

import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/build-harmony.py"
spec = importlib.util.spec_from_file_location("harmony_build", SCRIPT)
build = importlib.util.module_from_spec(spec)
with patch.dict(os.environ, FLUTTER_ROOT="/unused", DEVECO_SDK_HOME="/unused"):
    spec.loader.exec_module(build)


class HarmonyCacheTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        cache = patch.object(build, "CACHE", root)
        cache.start()
        self.addCleanup(cache.stop)
        self.source = root / "source"
        self.source.mkdir()
        self.output = root / "output"
        self.calls = 0

    def compile(self):
        self.calls += 1
        self.output.write_text("compiled")

    def invoke(self, force=False):
        build.stage("test", build.digest(self.source), [self.output], self.compile, force)

    def test_nested_sources_and_force(self):
        nested = self.source / "module"
        nested.mkdir()
        file = nested / "main.go"
        file.write_text("first")
        self.invoke()
        file.touch()
        self.invoke()
        self.assertEqual(self.calls, 1)
        file.write_text("other")
        self.invoke()
        file.unlink()
        self.invoke()
        self.invoke(force=True)
        self.assertEqual(self.calls, 4)

    def test_missing_and_corrupt_artifacts(self):
        self.invoke()
        self.output.unlink()
        self.invoke()
        self.output.write_text("damaged")
        self.invoke()
        self.assertEqual(self.calls, 3)
        self.assertEqual(self.output.read_text(), "compiled")

    def test_failed_rebuild_invalidates_previous_stamp(self):
        self.invoke()
        with self.assertRaises(RuntimeError):
            build.stage("test", "changed", [self.output], self.fail_build, False)
        self.invoke()
        self.assertEqual(self.calls, 2)

    @staticmethod
    def fail_build():
        raise RuntimeError("compile failed")


if __name__ == "__main__":
    unittest.main()
