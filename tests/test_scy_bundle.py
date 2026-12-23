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
import shutil

import yaml

try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib


ACTION = Path(__file__).resolve().parents[1] / "scy-bundle/action.yml"
INPUT = re.compile(r"\$\{\{\s*inputs\.([\w-]+)\s*\}\}")
RELEASES = "https://scalary-binary-releases.s3.us-east-1.amazonaws.com/scy"
MISSING_VERSION = (
    "::error::scy-version is required: set it to an exact version such as 0.0.51 "
    "(recommended for credentialed CI) or to 'latest'"
)
MALFORMED_VERSION = (
    "::error::scy-version must be an exact version such as 0.0.51 or 0.0.52-rc.1 "
    "(recommended for credentialed CI), or 'latest'"
)
MALFORMED_VALUES = (
    "../0.0.1", "0.0.1;id", "v0.0.1", "0.0", "0.0.1.2", "0.0.1-beta.1",
    "0.0.1-rc", "0.0.1-rc.1/x", "LATEST", "latest\n", "0.0.1 latest",
    "$(touch x)",
)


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
        "scy-version": "9.9.9",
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
            "GITHUB_ACTION_PATH": str(self.root / "scy-bundle"),
        }
        self.stub("scy", "import json, os, sys\n"
                  "from pathlib import Path\n"
                  "Path(os.environ['SCY_TEST_ARGS']).write_text(json.dumps(sys.argv[1:]))\n")
        self.stub("git", "print('0123456789abcdef0123456789abcdef01234567')\n")
        self.stub("sudo", "pass\n")
        self.stub("curl", "import os, shutil, sys\n"
                  "from pathlib import Path\n"
                  "url = next((arg for arg in sys.argv[1:] if arg.startswith('http')), '')\n"
                  "with Path(os.environ['SCY_TEST_CURL_LOG']).open('a') as log:\n"
                  "    log.write(url + '\\n')\n"
                  "if '-o' in sys.argv:\n"
                  "    output = sys.argv[sys.argv.index('-o') + 1]\n"
                  "    source = os.environ['SCY_TEST_CHECKSUMS'] if url.endswith('SHA256SUMS') else os.environ['SCY_TEST_ARCHIVE']\n"
                  "    shutil.copyfile(source, output)\n"
                  "else:\n"
                  "    print('9.9.9')\n")
        fixture = self.root / "fixture"
        fixture.mkdir()
        for name in ("scy", "docker-credential-scy"):
            path = fixture / name
            path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o755)
        with tarfile.open(self.root / "scy.tar.gz", "w:gz") as archive:
            for path in fixture.iterdir():
                archive.add(path, arcname=path.name)
        digest = hashlib.sha256((self.root / "scy.tar.gz").read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(f"{digest}  scy-9.9.9-linux-amd64.tar.gz\n")
        (self.root / "setup-scy").mkdir()
        (self.root / "scy-bundle").mkdir()
        shutil.copy(ACTION, self.root / "scy-bundle/action.yml")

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

    def workload_setup(self, scy_version="9.9.9"):
        self.inputs = {
            "identity": "scid_wi_756750k975uol2bkch5t5ci8p0",
            "org-id": "scid_org_tam2ku7l8nap5rql5jvp6dpc5k",
            "host": "example.invalid",
            "scy-version": scy_version,
        }
        bundle = self.root / "scy-bundle"
        bundle.mkdir(exist_ok=True)
        setup = self.root / "setup-scy"
        setup.mkdir(exist_ok=True)
        (setup / "setup.sh").write_text(
            'set -euo pipefail\n'
            'test "$GITHUB_ACTION_PATH" -ef "$(dirname "$0")"\n'
            'printf "%s\n" "$SETUP_SCY_IDENTITY" "${SETUP_SCY_ORG_ID-unset}" '
            '"$SETUP_SCY_HOST" "$SETUP_SCY_VERSION" "$SETUP_SCY_VERSION_INPUT" > "$SCY_TEST_MARKER"\n'
        )
        return {
            "GITHUB_ACTION_PATH": str(bundle),
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://oidc.invalid",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "unused",
        }

    def real_workload_setup(self, scy_version="9.9.9"):
        setup = self.root / "setup-scy"
        job = self.workload_setup(scy_version)
        shutil.copy(ACTION.parent.parent / "setup-scy/setup.sh", setup / "setup.sh")
        job.update({
            "GITHUB_ACTION_PATH": str(self.root / "scy-bundle"),
            "RUNNER_TEMP": str(self.root / "runner-temp"),
            "RUNNER_OS": "Linux",
            "RUNNER_ARCH": "X64",
            "GITHUB_ENV": str(self.root / "GITHUB_ENV"),
            "GITHUB_PATH": str(self.root / "GITHUB_PATH"),
        })
        return job

    def test_workload_mode_routes_to_shared_setup_without_a_remote(self):
        self.assertIn("identity", self.action["inputs"])
        self.assertEqual(self.action["inputs"]["host"]["default"], "scalary.com")
        steps = {step["name"]: step for step in self.action["runs"]["steps"]}
        self.assertEqual(steps["Set up workload identity"]["if"], "inputs.identity != ''")
        for name in ("Configure Scalary remote", "Configure Docker credentials"):
            self.assertEqual(steps[name]["if"], "inputs.identity == ''")
        self.assertEqual(steps["Install scy"]["if"], "inputs.identity == ''")
        self.assertNotIn("if", steps["Bundle"])

        self.assert_success(self.run_step("Set up workload identity", self.workload_setup()))
        self.assertEqual(self.marker.read_text().splitlines(), [
            self.inputs["identity"], "unset", self.inputs["host"], "9.9.9",
            "scy-version",
        ])
        self.assertFalse((self.home / ".scalary").exists())

    def test_scy_bundle_identity_does_not_forward_org_id(self):
        step = next(s for s in self.action["runs"]["steps"] if s["name"] == "Set up workload identity")
        self.assertNotIn("SETUP_SCY_ORG_ID", step["env"])
        self.assertEqual(step["env"]["SETUP_SCY_VERSION"], "${{ inputs.scy-version }}")
        job = self.workload_setup()
        self.inputs["org-id"] = "scid_org_tam2ku7l8nap5rql5jvp6dpc5k"
        self.assert_success(self.run_step("Set up workload identity", job))
        self.assertEqual(self.marker.read_text().splitlines(), [
            self.inputs["identity"], "unset", self.inputs["host"], "9.9.9", "scy-version",
        ])

    def test_scy_bundle_service_account_keeps_optional_org_id(self):
        org_id = self.action["inputs"]["org-id"]
        self.assertFalse(org_id["required"])
        self.assertTrue(org_id["description"].startswith("Service-account sign-in only."))
        self.inputs["auth-type"] = "token"
        self.assert_success(self.run_step("Configure Scalary remote"))
        self.assertEqual(self.config()["scalary"]["remotes"]["ci"]["org_id"], "fixture-org")

    def test_workload_mode_refuses_missing_id_token_permission(self):
        for missing in ("ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN"):
            with self.subTest(missing=missing):
                job = self.workload_setup()
                del job[missing]
                result = self.run_step("Set up workload identity", job)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stderr.strip(),
                                 "::error::Add id-token: write to this job's permissions to sign in with a workload identity.")
                self.assertFalse(self.marker.exists())
                self.assertFalse((self.home / ".scalary").exists())

    # An account saved on the runner with scy auth login: its active remote would sign scy in ahead of
    # the workload identity if scy read the runner's ~/.scalary.
    SAVED_ACCOUNT = (
        '[scalary]\nactive_remote = "saved"\n\n[scalary.remotes]\n[scalary.remotes.saved]\n'
        'name = "saved"\nhost = "saved.scalary.test"\naccount_id = "scid_user_saved"\n'
    )

    def save_account(self):
        config = self.home / ".scalary/scalary-cli.toml"
        config.parent.mkdir(exist_ok=True)
        config.write_text(self.SAVED_ACCOUNT)
        return config

    def scy_logs_how_it_ran(self):
        # The released scy and docker-credential-scy log their arguments, HOME, DOCKER_CONFIG and identity.
        log = self.root / "scy.log"
        fixture = self.root / "fixture"
        for name in ("scy", "docker-credential-scy"):
            (fixture / name).write_text(
                "#!/bin/sh\n"
                f'printf "%s|%s|%s|%s\\n" "{name} $*" "$HOME" "${{DOCKER_CONFIG-unset}}" '
                '"${SCALARY_ACCOUNT_ID-unset}" >>"$SCY_TEST_LOG"\n'
            )
        with tarfile.open(self.root / "scy.tar.gz", "w:gz") as archive:
            for path in fixture.iterdir():
                archive.add(path, arcname=path.name)
        digest = hashlib.sha256((self.root / "scy.tar.gz").read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(f"{digest}  scy-9.9.9-linux-amd64.tar.gz\n")
        return {"SCY_TEST_LOG": str(log)}

    def scy_runs(self):
        log = self.root / "scy.log"
        runs = [line.split("|") for line in log.read_text().splitlines()] if log.exists() else []
        log.unlink(missing_ok=True)
        return runs

    def later_step(self, job):
        # A later step of the job: GITHUB_PATH's entries first on PATH and GITHUB_ENV's variables, as
        # the runner sets them, with the runner's own HOME. workload_setup set only the sign-in inputs.
        self.inputs = defaults(self.action) | self.inputs
        env = dict(line.split("=", 1) for line in (self.root / "GITHUB_ENV").read_text().splitlines())
        path = (self.root / "GITHUB_PATH").read_text().splitlines()[::-1]
        return env | {
            "PATH": os.pathsep.join(path + [self.child_env["PATH"]]),
            "RUNNER_TEMP": job["RUNNER_TEMP"],
            "SCY_TEST_LOG": job["SCY_TEST_LOG"],
        }

    def test_workload_mode_signs_in_as_the_identity_over_a_saved_account(self):
        config = self.save_account()
        job = self.real_workload_setup() | self.scy_logs_how_it_ran()
        identity = self.inputs["identity"]
        job_home = str(self.root / "runner-temp/setup-scy/home")
        docker = str(self.home / ".docker")
        result = self.run_step("Set up workload identity", job)
        self.assert_success(result)
        self.assertNotIn("saved", result.stdout + result.stderr)
        self.assertEqual(self.scy_runs(), [["scy remote configure-docker", job_home, docker, identity]])
        self.assert_success(self.run_step("Bundle", self.later_step(job)))
        bundle = self.scy_runs()
        self.assertEqual(len(bundle), 1)
        self.assertTrue(bundle[0][0].startswith("scy bundle --app "))
        self.assertEqual(bundle[0][1:], [job_home, docker, identity])
        self.assertEqual(config.read_text(), self.SAVED_ACCOUNT)
        self.assertFalse((Path(job_home) / ".scalary").exists())

    def test_workload_mode_runs_twice_in_one_job_as_the_identity(self):
        config = self.save_account()
        job = self.real_workload_setup() | self.scy_logs_how_it_ran()
        identity = self.inputs["identity"]
        job_home = str(self.root / "runner-temp/setup-scy/home")
        for _ in range(2):
            self.assert_success(self.run_step("Set up workload identity", job))
            self.assert_success(self.run_step("Bundle", self.later_step(job)))
            runs = self.scy_runs()
            self.assertEqual([run[0].split()[:2] for run in runs], [["scy", "remote"], ["scy", "bundle"]])
            self.assertEqual({(run[1], run[3]) for run in runs}, {(job_home, identity)})
        self.assertEqual(config.read_text(), self.SAVED_ACCOUNT)

    def test_service_account_mode_runs_scy_with_the_runners_home(self):
        # No identity: scy runs as it always has, with the runner's HOME, and nothing checks the saved
        # configuration first.
        self.save_account()
        self.inputs["auth-type"] = "token"
        self.assert_success(self.run_step("Configure Scalary remote"))
        self.stub("scy", "import os\nfrom pathlib import Path\n"
                  "Path(os.environ['SCY_TEST_MARKER']).write_text(os.environ['HOME'])\n")
        self.assert_success(self.run_step("Bundle"))
        self.assertEqual(self.marker.read_text(), str(self.home))

    def test_service_account_step_after_a_workload_identity_runs_scy_as_before(self):
        # A workload identity step, then a scy-bundle step with no identity. The service account's
        # steps, and Docker's credential helper, run the same scy with the runner's own HOME and
        # environment, so the service account's saved remote is the one scy uses.
        job = self.real_workload_setup() | self.scy_logs_how_it_ran()
        identity = self.inputs["identity"]
        job_home = str(self.root / "runner-temp/setup-scy/home")
        self.assert_success(self.run_step("Set up workload identity", job))
        self.assertEqual([run[1] for run in self.scy_runs()], [job_home])

        later = self.later_step(job)
        self.inputs = defaults(self.action) | {"host": "example.invalid", "auth-type": "token"}
        docker = self.home / ".docker/config.json"
        docker.parent.mkdir()
        docker.write_text('{"credHelpers": {"docker-registry.example.invalid": "scy"}}')
        for step in ("Configure Scalary remote", "Configure Docker credentials", "Bundle"):
            self.assert_success(self.run_step(step, later))
        self.assertEqual(self.config()["scalary"]["active_remote"], "ci")
        helper = subprocess.run(
            ["bash", "-c", "echo docker-registry.example.invalid | docker-credential-scy get"],
            cwd=self.root, env=self.child_env | later, capture_output=True, text=True,
        )
        self.assert_success(helper)
        runs = self.scy_runs()
        self.assertEqual([run[0].split()[:2] for run in runs], [
            ["scy", "remote"], ["scy", "bundle"], ["docker-credential-scy", "get"],
        ])
        # HOME is the runner's and DOCKER_CONFIG is left unset, as without setup-scy's wrappers. The
        # identity variable is still in the job's environment; the saved remote takes precedence.
        self.assertEqual({(run[1], run[2], run[3]) for run in runs}, {(str(self.home), "unset", identity)})

        # An identity step after it signs in as its identity again, with the job's own HOME.
        self.inputs = defaults(self.action) | {
            "identity": "scid_wi_b0b0b0b0b0b0b0b0b0b0b0b0b0", "host": "example.invalid",
        }
        self.assert_success(self.run_step("Set up workload identity", job))
        self.assert_success(self.run_step("Bundle", self.later_step(job)))
        runs = self.scy_runs()
        self.assertEqual([run[0].split()[:2] for run in runs], [["scy", "remote"], ["scy", "bundle"]])
        self.assertEqual({(run[1], run[3]) for run in runs}, {(job_home, "scid_wi_b0b0b0b0b0b0b0b0b0b0b0b0b0")})

    def test_workload_mode_does_not_check_the_saved_config(self):
        step = next(s for s in self.action["runs"]["steps"] if s["name"] == "Set up workload identity")
        self.assertNotIn("scalary-cli.toml", step["run"])
        self.save_account()
        self.assert_success(self.run_step("Set up workload identity", self.workload_setup()))
        self.assertTrue(self.marker.exists())

    def test_workload_mode_only_delegates_to_setup_scy(self):
        step = next(
            step for step in self.action["runs"]["steps"]
            if step["name"] == "Set up workload identity"
        )
        script = step["run"]
        self.assertNotRegex(
            script, r"\b(?:curl|wget|sha256sum|shasum|configure-docker)\b|\bscy\s+remote\b"
        )
        self.assertNotRegex(
            script, r">+[^\n]*(?:GITHUB_PATH|scalary-cli\.toml|\$\{?config\b)"
        )
        self.assertEqual(
            script.rpartition("\nfi\n")[2].strip().splitlines(),
            [
                'setup_dir="$GITHUB_ACTION_PATH/../setup-scy"',
                'GITHUB_ACTION_PATH="$setup_dir" bash "$setup_dir/setup.sh"',
            ],
        )

    def test_workload_mode_runs_the_real_setup_scy(self):
        job = self.workload_setup()
        self.inputs["host"] = "example.invalid\n"
        job["GITHUB_ACTION_PATH"] = str(ACTION.parent)
        for name in ("GITHUB_ENV", "GITHUB_PATH"):
            job[name] = str(self.root / name)
        result = self.run_step("Set up workload identity", job)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(
            result.stderr.strip(),
            "::error::host must not contain control characters or line breaks",
        )
        for name in ("GITHUB_ENV", "GITHUB_PATH"):
            self.assertFalse(Path(job[name]).exists())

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

    def curl_urls(self):
        log = self.root / "curl.log"
        return log.read_text().splitlines() if log.exists() else []

    def assert_refused_before_download(self, result, message):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(message, result.stderr.splitlines())
        self.assertEqual(self.curl_urls(), [])

    def test_scy_version_is_required_with_no_default(self):
        spec = self.action["inputs"]["scy-version"]
        self.assertIs(spec.get("required"), True)
        self.assertNotIn("default", spec)

    def test_no_committed_release_digests(self):
        source = ACTION.parent.parent
        self.assertFalse((source / "setup-scy/release.env").exists())
        for path in (ACTION, source / "setup-scy/setup.sh", source / "setup-scy/action.yml"):
            self.assertNotIn("release.env", path.read_text(), str(path))

    def test_missing_scy_version_fails_before_download(self):
        for value in ("", "   "):
            with self.subTest(value=value):
                self.inputs["scy-version"] = value
                self.assert_refused_before_download(self.run_step("Install scy"), MISSING_VERSION)

    def test_workload_missing_scy_version_fails_before_download(self):
        for value in ("", "   "):
            with self.subTest(value=value):
                result = self.run_step("Set up workload identity", self.real_workload_setup(value))
                self.assert_refused_before_download(result, MISSING_VERSION)
                self.assertFalse((self.root / "GITHUB_ENV").exists())

    def test_malformed_scy_version_fails_before_download(self):
        for value in MALFORMED_VALUES:
            with self.subTest(value=value):
                self.inputs["scy-version"] = value
                self.assert_refused_before_download(self.run_step("Install scy"), MALFORMED_VERSION)

    def test_workload_malformed_scy_version_fails_before_download(self):
        for value in MALFORMED_VALUES:
            with self.subTest(value=value):
                result = self.run_step("Set up workload identity", self.real_workload_setup(value))
                self.assert_refused_before_download(result, MALFORMED_VERSION)
                self.assertFalse((self.root / "GITHUB_ENV").exists())

    def test_exact_version_verifies_against_release_sha256sums(self):
        self.assert_success(self.run_step("Install scy"))
        self.assertEqual(self.curl_urls(), [
            f"{RELEASES}/9.9.9/scy-9.9.9-SHA256SUMS",
            f"{RELEASES}/9.9.9/scy-9.9.9-linux-amd64.tar.gz",
        ])

    def test_workload_exact_version_verifies_against_release_sha256sums(self):
        result = self.run_step("Set up workload identity", self.real_workload_setup())
        self.assert_success(result)
        self.assertEqual(self.curl_urls(), [
            f"{RELEASES}/9.9.9/scy-9.9.9-SHA256SUMS",
            f"{RELEASES}/9.9.9/scy-9.9.9-linux-amd64.tar.gz",
        ])
        self.assertEqual((self.root / "GITHUB_PATH").read_text().count("setup-scy/bin"), 1)
        self.assertEqual((self.root / "GITHUB_ENV").read_text().count("SCALARY_ACCOUNT_ID="), 1)

    def test_latest_resolves_through_latest_version(self):
        self.inputs["scy-version"] = "latest"
        self.assert_success(self.run_step("Install scy"))
        self.assertEqual(self.curl_urls(), [
            f"{RELEASES}/latest-version",
            f"{RELEASES}/9.9.9/scy-9.9.9-SHA256SUMS",
            f"{RELEASES}/9.9.9/scy-9.9.9-linux-amd64.tar.gz",
        ])

    def test_workload_latest_resolves_through_latest_version(self):
        result = self.run_step("Set up workload identity", self.real_workload_setup("latest"))
        self.assert_success(result)
        self.assertEqual(self.curl_urls(), [
            f"{RELEASES}/latest-version",
            f"{RELEASES}/9.9.9/scy-9.9.9-SHA256SUMS",
            f"{RELEASES}/9.9.9/scy-9.9.9-linux-amd64.tar.gz",
        ])

    def test_malformed_latest_pointer_fails_before_release_download(self):
        self.stub("curl", "import os, sys\n"
                  "from pathlib import Path\n"
                  "url = next((arg for arg in sys.argv[1:] if arg.startswith('http')), '')\n"
                  "with Path(os.environ['SCY_TEST_CURL_LOG']).open('a') as log:\n"
                  "    log.write(url + '\\n')\n"
                  "print('../0.0.1')\n")
        self.inputs["scy-version"] = "latest"
        result = self.run_step("Install scy")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.curl_urls(), [f"{RELEASES}/latest-version"])
        result = self.run_step("Set up workload identity", self.real_workload_setup("latest"))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.curl_urls(), [f"{RELEASES}/latest-version"] * 2)
        self.assertFalse((self.root / "GITHUB_ENV").exists())

    def test_prerelease_version_is_accepted(self):
        digest = hashlib.sha256((self.root / "scy.tar.gz").read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(f"{digest}  scy-9.9.9-rc.1-linux-amd64.tar.gz\n")
        self.inputs["scy-version"] = "9.9.9-rc.1"
        self.assert_success(self.run_step("Install scy"))
        result = self.run_step("Set up workload identity", self.real_workload_setup("9.9.9-rc.1"))
        self.assert_success(result)
        self.assertIn("/scy/9.9.9-rc.1/", (self.root / "curl.log").read_text())

    def test_scy_install_verifies_the_checksum_and_installs_both_binaries(self):
        installed = self.root / "installed"
        self.stub("sudo", "import os, shutil, sys\n"
                  "from pathlib import Path\n"
                  "if sys.argv[1] == 'install':\n"
                  "    Path(os.environ['SCY_TEST_INSTALLED']).mkdir(exist_ok=True)\n"
                  "    shutil.copyfile(sys.argv[-2], Path(os.environ['SCY_TEST_INSTALLED']) / Path(sys.argv[-1]).name)\n")
        result = self.run_step("Install scy", {"SCY_TEST_INSTALLED": str(installed)})
        self.assert_success(result)
        self.assertEqual(sorted(p.name for p in installed.iterdir()), ["docker-credential-scy", "scy"])

    def test_checksum_mismatch_fails_without_installing(self):
        (self.root / "SHA256SUMS").write_text("0" * 64 + "  scy-9.9.9-linux-amd64.tar.gz\n")
        installed = self.root / "installed"
        self.stub("sudo", "import os\nfrom pathlib import Path\n"
                  "Path(os.environ['SCY_TEST_INSTALLED']).mkdir(exist_ok=True)\n")
        for version in ("9.9.9", "latest"):
            with self.subTest(version=version):
                self.inputs["scy-version"] = version
                result = self.run_step("Install scy", {"SCY_TEST_INSTALLED": str(installed)})
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(installed.exists())
                result = self.run_step("Set up workload identity", self.real_workload_setup(version))
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((self.root / "GITHUB_PATH").exists())

    def test_sha256sums_without_the_archive_fails(self):
        digest = hashlib.sha256((self.root / "scy.tar.gz").read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(f"{digest}  scy-9.9.9-darwin-arm64.zip\n")
        result = self.run_step("Install scy")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(f"{RELEASES}/9.9.9/scy-9.9.9-linux-amd64.tar.gz", self.curl_urls())
        result = self.run_step("Set up workload identity", self.real_workload_setup())
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "GITHUB_PATH").exists())

if __name__ == "__main__":
    unittest.main()
