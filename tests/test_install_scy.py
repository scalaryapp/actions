"""Run scy-bundle's Install scy step against a fake release bucket.

No network and no sudo: curl and sudo are stubs on PATH. The fake curl serves
files from a temporary directory laid out like the release bucket, and the fake
sudo records each command, copying what `install` would have put in
/usr/local/bin into a temporary directory instead.
"""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest

import yaml


ACTION_DIR = Path(__file__).resolve().parents[1] / "scy-bundle"
ACTION = ACTION_DIR / "action.yml"
RELEASES = "https://scalary-binary-releases.s3.us-east-1.amazonaws.com/scy/"
INPUT = re.compile(r"\$\{\{\s*inputs\.([\w-]+)\s*\}\}")
VERSION = "9.8.7"
TARBALL = f"scy-{VERSION}-linux-amd64.tar.gz"
SUMS = f"scy-{VERSION}-SHA256SUMS"

# curl -fsSL URL [-o FILE]: serve URL from SCY_TEST_RELEASES, failing like
# `curl -f` on a missing object.
FAKE_CURL = f"""
import os, shutil, sys
args = sys.argv[1:]
url = next(a for a in args if a.startswith("https://"))
prefix = {RELEASES!r}
if not url.startswith(prefix):
    sys.exit("unexpected URL " + url)
src = os.path.join(os.environ["SCY_TEST_RELEASES"], url[len(prefix):])
if not os.path.isfile(src):
    sys.stderr.write("curl: (22) The requested URL returned error: 404\\n")
    sys.exit(22)
if "-o" in args:
    shutil.copyfile(src, args[args.index("-o") + 1])
else:
    with open(src, "rb") as f:
        sys.stdout.buffer.write(f.read())
"""

# sudo CMD...: record it; for `install ... SRC /usr/local/bin/NAME` copy SRC
# into SCY_TEST_BIN instead.
FAKE_SUDO = """
import json, os, shutil, sys
cmd = sys.argv[1:]
with open(os.environ["SCY_TEST_SUDO_LOG"], "a") as f:
    f.write(json.dumps(cmd) + "\\n")
if cmd and cmd[0] == "install":
    src, dest = cmd[-2], cmd[-1]
    shutil.copyfile(src, os.path.join(os.environ["SCY_TEST_BIN"], os.path.basename(dest)))
"""


def install_step():
    action = yaml.safe_load(ACTION.read_text())
    step = next(s for s in action["runs"]["steps"] if s["name"] == "Install scy")
    inputs = {name: str(spec.get("default", "")) for name, spec in action["inputs"].items()}
    return step, inputs


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class InstallScyTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.stubs = self.root / "stubs"
        self.stubs.mkdir()
        self.installed = self.root / "installed"
        self.installed.mkdir()
        self.releases = self.root / "releases"
        (self.releases / VERSION).mkdir(parents=True)
        (self.releases / "latest-version").write_text(VERSION + "\n")
        self.sudo_log = self.root / "sudo.log"
        self.stub("curl", FAKE_CURL)
        self.stub("sudo", FAKE_SUDO)

        fixture = self.root / "fixture"
        fixture.mkdir()
        self.contents = {"scy": "genuine scy", "docker-credential-scy": "genuine helper"}
        for name, body in self.contents.items():
            (fixture / name).write_text(body)
        self.tarball = self.releases / VERSION / TARBALL
        with tarfile.open(self.tarball, "w:gz") as archive:
            for name in self.contents:
                archive.add(fixture / name, arcname=name)
        self.write_sums({TARBALL: sha256(self.tarball), f"scy-{VERSION}-linux-arm64.tar.gz": "0" * 64})

    def stub(self, name, body):
        path = self.stubs / name
        path.write_text("#!" + sys.executable + "\n" + body)
        path.chmod(0o755)

    def write_sums(self, entries):
        lines = "".join(f"{digest}  {name}\n" for name, digest in entries.items())
        (self.releases / VERSION / SUMS).write_text(lines)

    def run_install(self, scy_version="latest"):
        step, inputs = install_step()
        inputs["scy-version"] = scy_version
        expand = lambda value: INPUT.sub(lambda m: inputs[m[1]], str(value))
        env = {
            "PATH": str(self.stubs) + os.pathsep + os.defpath,
            "HOME": str(self.root),
            "GITHUB_ACTION_PATH": str(ACTION_DIR),
            "SCY_TEST_RELEASES": str(self.releases),
            "SCY_TEST_BIN": str(self.installed),
            "SCY_TEST_SUDO_LOG": str(self.sudo_log),
        }
        env.update({k: expand(v) for k, v in step.get("env", {}).items()})
        return subprocess.run(
            [step["shell"], "-c", expand(step["run"])],
            env=env, capture_output=True, text=True, timeout=60,
        )

    def installed_names(self):
        return sorted(p.name for p in self.installed.iterdir())

    def assert_refused(self, result, message):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(message, result.stdout + result.stderr)
        self.assertEqual(self.installed_names(), [], "nothing may be installed from an unverified archive")

    def test_installs_scy_and_helper_when_the_checksum_matches(self):
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for name, body in self.contents.items():
            self.assertEqual((self.installed / name).read_text(), body)

    def test_installs_a_pinned_version_when_the_checksum_matches(self):
        (self.releases / "latest-version").unlink()
        result = self.run_install(scy_version=VERSION)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.installed_names(), ["docker-credential-scy", "scy"])

    def test_refuses_a_tarball_that_does_not_match_its_checksum(self):
        with tarfile.open(self.tarball, "w:gz") as archive:
            evil = self.root / "scy"
            evil.write_text("tampered scy")
            archive.add(evil, arcname="scy")
            archive.add(evil, arcname="docker-credential-scy")
        self.assert_refused(self.run_install(), f"checksum verification failed for {TARBALL}")

    def test_refuses_when_the_release_has_no_checksums_file(self):
        (self.releases / VERSION / SUMS).unlink()
        self.assert_refused(self.run_install(), "curl: (22)")

    def test_refuses_when_the_checksums_file_has_no_entry_for_the_tarball(self):
        self.write_sums({f"scy-{VERSION}-linux-arm64.tar.gz": sha256(self.tarball)})
        self.assert_refused(self.run_install(), f"no checksum for {TARBALL} in {SUMS}")

    def test_refuses_when_the_checksums_file_has_two_entries_for_the_tarball(self):
        sums = self.releases / VERSION / SUMS
        sums.write_text(f"{sha256(self.tarball)}  {TARBALL}\n{'0' * 64}  {TARBALL}\n")
        self.assert_refused(self.run_install(), f"no checksum for {TARBALL} in {SUMS}")

    def test_never_extracts_before_verifying(self):
        # A tampered archive must be rejected before tar runs, so the step
        # never touches /usr/local/bin through sudo at all.
        self.tarball.write_bytes(b"not a gzip archive")
        result = self.run_install()
        self.assert_refused(result, f"checksum verification failed for {TARBALL}")
        self.assertFalse(self.sudo_log.exists(), self.sudo_log.read_text() if self.sudo_log.exists() else "")


if __name__ == "__main__":
    unittest.main()
