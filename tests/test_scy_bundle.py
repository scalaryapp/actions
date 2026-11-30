"""Exercise the composite action with synthetic inputs and no network or sudo."""

import json
import os
from pathlib import Path
import re
import hashlib
import subprocess
import sys
import tarfile
import tempfile
import unittest

import yaml

try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib


ACTION = Path(__file__).resolve().parents[1] / "scy-bundle/action.yml"
INPUT = re.compile(r"\$\{\{\s*inputs\.([\w-]+)\s*\}\}")


def load_action():
    return yaml.safe_load(ACTION.read_text())


def defaults(action):
    return {
        name: str(value.get("default", ""))
        for name, value in action["inputs"].items()
    } | {
        "app": "fixture-app",
        "account-id": "fixture-account",
        "org-id": "fixture-org",
        "org-name": "Fixture Org",
        "token": "synthetic-value",
    }


def expand(value, inputs):
    return INPUT.sub(lambda m: inputs[m[1]], value)


class ActionTest(unittest.TestCase):
    def setUp(self):
        self.action = load_action()
        self.inputs = defaults(self.action)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.home = self.root / "home"
        self.home.mkdir()
        self.marker = self.root / "executed"
        # Supply only named, synthetic environment values to child processes.
        self.child_env = {
            "PATH": str(self.bin) + os.pathsep + os.defpath,
            "HOME": str(self.home),
            "SCY_TEST_MARKER": str(self.marker),
            "SCY_TEST_ARGS": str(self.root / "args.json"),
            "SCY_TEST_ARCHIVE": str(self.root / "scy.tar.gz"),
            "SCY_TEST_CHECKSUMS": str(self.root / "SHA256SUMS"),
            "SCY_TEST_CURL_LOG": str(self.root / "curl.log"),
        }
        self.stub("scy", "import json, os, sys\n"
                  "from pathlib import Path\n"
                  "Path(os.environ['SCY_TEST_ARGS']).write_text(json.dumps(sys.argv[1:]))\n")
        self.stub("git", "print('0123456789abcdef0123456789abcdef01234567')\n")
        self.stub("sudo", "pass\n")
        self.stub("curl", "import os, shutil, sys\n"
                  "from pathlib import Path\n"
                  "Path(os.environ['SCY_TEST_CURL_LOG']).write_text('called\\n')\n"
                  "if '-o' in sys.argv:\n"
                  "    output = sys.argv[sys.argv.index('-o') + 1]\n"
                  "    url = sys.argv[sys.argv.index('-o') - 1]\n"
                  "    source = os.environ['SCY_TEST_CHECKSUMS'] if url.endswith('SHA256SUMS') else os.environ['SCY_TEST_ARCHIVE']\n"
                  "    shutil.copyfile(source, output)\n"
                  "else:\n"
                  "    print('0.0.1')\n")
        fixture = self.root / "fixture"
        fixture.mkdir()
        for name in ("scy", "docker-credential-scy"):
            (fixture / name).write_text("synthetic executable")
        with tarfile.open(self.root / "scy.tar.gz", "w:gz") as archive:
            for path in fixture.iterdir():
                archive.add(path, arcname=path.name)
        digest = hashlib.sha256((self.root / "scy.tar.gz").read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(f"{digest}  scy-0.0.1-linux-amd64.tar.gz\n")

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!" + sys.executable + "\n" + body)
        path.chmod(0o755)

    def run_step(self, name, extra_env=None):
        step = next(s for s in self.action["runs"]["steps"] if s["name"] == name)
        child_env = self.child_env | (extra_env or {}) | {
            key: expand(str(value), self.inputs)
            for key, value in step.get("env", {}).items()
        }
        # This models Actions substitution before Bash parses the script. It
        # deliberately preserves the vulnerable path when testing the old action.
        return subprocess.run(
            ["bash", "--noprofile", "--norc", "-euo", "pipefail", "-c",
             expand(step["run"], self.inputs)],
            cwd=self.root, env=child_env, capture_output=True, text=True,
        )

    def assert_success(self, result):
        # Never include the script, config or credential values in diagnostics.
        self.assertEqual(result.returncode, 0, "action step failed")

    def config(self):
        return tomllib.loads((self.home / ".scalary/scalary-cli.toml").read_text())

    def test_all_inputs_are_literal_in_their_shell_steps(self):
        routes = {
            "scy-version": "Install scy", "auth-type": "Configure Scalary remote",
            "token": "Configure Scalary remote", "host": "Configure Scalary remote",
            "account-id": "Configure Scalary remote", "org-id": "Configure Scalary remote",
            "org-name": "Configure Scalary remote", "app": "Bundle", "extra-args": "Bundle",
        }
        for name, step in routes.items():
            with self.subTest(input=name):
                self.inputs = defaults(self.action)
                self.inputs[name] = '$(touch "$SCY_TEST_MARKER")'
                self.run_step(step)
                executed = self.marker.exists()
                self.marker.unlink(missing_ok=True)
                self.assertFalse(executed, "input executed a shell command")

    def test_docker_error_message_does_not_execute_host(self):
        self.inputs["host"] = '$(touch "$SCY_TEST_MARKER")'
        result = self.run_step("Configure Docker credentials")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.marker.exists(), "host executed in an error message")

    def test_config_preserves_literal_values_and_cannot_inject_toml(self):
        self.inputs["auth-type"] = "token"
        names = {"host": "host", "account-id": "account_id", "org-id": "org_id",
                 "org-name": "org_name", "token": "token"}
        literal = 'literal$HOME`uname`\\"[injected] value = \'unexpected\'\u2603\U0001f680'
        for name in names:
            self.inputs[name] = literal
        self.assert_success(self.run_step("Configure Scalary remote"))
        config = self.config()
        self.assertNotIn("injected", config)
        remote = config["scalary"]["remotes"]["ci"]
        for field in names.values():
            self.assertTrue(remote[field] == literal, "config value did not round-trip")

    def test_config_rejects_control_characters_without_writing_config(self):
        self.inputs["auth-type"] = "token"
        for name in ("host", "account-id", "org-id", "org-name", "token"):
            with self.subTest(input=name):
                self.inputs = defaults(self.action) | {"auth-type": "token"}
                self.inputs[name] = 'value\n[injected]\nvalue = "unexpected"'
                self.assertNotEqual(self.run_step("Configure Scalary remote").returncode, 0)
                self.assertFalse((self.home / ".scalary/scalary-cli.toml").exists())

    def test_config_is_private_with_permissive_umask(self):
        self.inputs["auth-type"] = "token"
        old = os.umask(0)
        try:
            self.assert_success(self.run_step("Configure Scalary remote"))
        finally:
            os.umask(old)
        directory = self.home / ".scalary"
        self.assertEqual(directory.stat().st_mode & 0o777, 0o700)
        self.assertEqual((directory / "scalary-cli.toml").stat().st_mode & 0o777, 0o600)

    def test_existing_config_becomes_private(self):
        self.inputs["auth-type"] = "token"
        directory = self.home / ".scalary"
        directory.mkdir(mode=0o755)
        config = directory / "scalary-cli.toml"
        config.write_text("previous synthetic config")
        config.chmod(0o644)
        self.assert_success(self.run_step("Configure Scalary remote"))
        self.assertEqual(directory.stat().st_mode & 0o777, 0o700)
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)

    def test_auth_type_defaults_to_auto(self):
        self.assertEqual(self.action["inputs"]["auth-type"].get("default"), "auto")

    def test_auto_uses_federation_when_the_job_can_request_an_oidc_token(self):
        self.assertEqual(self.inputs["auth-type"], "auto")
        self.assert_success(self.run_step(
            "Configure Scalary remote", {"ACTIONS_ID_TOKEN_REQUEST_URL": "https://oidc.invalid"}))
        remote = self.config()["scalary"]["remotes"]["ci"]
        self.assertEqual(remote["oidc_federation"], {"provider": "github-actions"})
        self.assertNotIn("token", remote)

    def test_auto_falls_back_to_the_token_without_oidc_permission(self):
        self.assertEqual(self.inputs["auth-type"], "auto")
        self.assert_success(self.run_step("Configure Scalary remote"))
        remote = self.config()["scalary"]["remotes"]["ci"]
        self.assertEqual(remote["token"], "synthetic-value")
        self.assertNotIn("oidc_federation", remote)

    def test_auto_without_oidc_or_token_fails_without_writing_config(self):
        self.inputs["token"] = ""
        self.assertNotEqual(self.run_step("Configure Scalary remote").returncode, 0)
        self.assertFalse((self.home / ".scalary/scalary-cli.toml").exists())

    def test_token_auth_persists_the_token(self):
        self.inputs["auth-type"] = "token"
        self.inputs["token"] = "synthetic-value"
        self.assert_success(self.run_step("Configure Scalary remote"))
        remote = self.config()["scalary"]["remotes"]["ci"]
        self.assertEqual(remote["token"], "synthetic-value")
        self.assertNotIn("oidc_federation", remote)

    def test_missing_token_in_token_auth_fails_without_writing_config(self):
        self.inputs["auth-type"] = "token"
        self.inputs["token"] = ""
        result = self.run_step("Configure Scalary remote")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.home / ".scalary/scalary-cli.toml").exists())

    def test_bundle_preserves_quoted_arguments_without_expanding_them(self):
        self.inputs["app"] = "app with spaces"
        self.inputs["extra-args"] = '--push-bundle=false --docker-registry-host "registry/a b" --label \'$HOME`uname`\''
        self.assert_success(self.run_step("Bundle"))
        self.assertEqual(json.loads((self.root / "args.json").read_text()), [
            "bundle", "--app", "app with spaces", "--revision",
            "0123456789abcdef0123456789abcdef01234567",
            "--push-bundle=false", "--docker-registry-host", "registry/a b",
            "--label", "$HOME`uname`",
        ])

    def test_empty_and_whitespace_arguments_add_no_argument(self):
        for value in ("", "  \n\t  "):
            with self.subTest(value=value):
                self.inputs["extra-args"] = value
                self.assert_success(self.run_step("Bundle"))
                self.assertEqual(len(json.loads((self.root / "args.json").read_text())), 5)

    def test_unmatched_argument_quotes_fail_before_scy_runs(self):
        self.inputs["extra-args"] = '--label "unfinished'
        self.assertNotEqual(self.run_step("Bundle").returncode, 0)
        self.assertFalse((self.root / "args.json").exists())

    def test_invalid_scy_version_fails_before_download(self):
        self.inputs["scy-version"] = "../0.0.1"
        result = self.run_step("Install scy")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "curl.log").exists())

    def test_scy_install_verifies_the_checksum_and_installs_both_binaries(self):
        self.inputs["scy-version"] = "0.0.1"
        installed = self.root / "installed"
        self.stub("sudo", "import os, shutil, sys\n"
                  "from pathlib import Path\n"
                  "if sys.argv[1] == 'install':\n"
                  "    Path(os.environ['SCY_TEST_INSTALLED']).mkdir(exist_ok=True)\n"
                  "    shutil.copyfile(sys.argv[-2], Path(os.environ['SCY_TEST_INSTALLED']) / Path(sys.argv[-1]).name)\n")
        result = self.run_step("Install scy", {"SCY_TEST_INSTALLED": str(installed)})
        self.assert_success(result)
        self.assertEqual(sorted(p.name for p in installed.iterdir()), ["docker-credential-scy", "scy"])

    def test_scy_archive_checksum_mismatch_fails(self):
        (self.root / "SHA256SUMS").write_text("0" * 64 + "  scy-0.0.1-linux-amd64.tar.gz\n")
        result = self.run_step("Install scy")
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
