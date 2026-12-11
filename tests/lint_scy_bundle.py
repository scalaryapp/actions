"""Lint the action's actual scripts as a workflow, using hostile input data.

actionlint accepts workflows, not composite action metadata. Rendering both run
and env values models the runner's substitution boundary; quotes in input data
must never change the shell program. No rendered scripts are executed here.
"""

import argparse
from pathlib import Path
import subprocess
import tempfile

import yaml

from test_scy_bundle import defaults, expand, load_action


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tool", choices=("actionlint", "shellcheck"))
    args = parser.parse_args()
    action = load_action()
    inputs = defaults(action)
    inputs["app"] = 'fixture" $(touch "$SCY_TEST_MARKER")'
    steps = []
    for step in action["runs"]["steps"]:
        rendered = dict(step)
        # Composite input conditions are checked by the routing test.
        rendered.pop("if", None)
        rendered["run"] = expand(step["run"], inputs)
        if "env" in step:
            rendered["env"] = {k: expand(str(v), inputs) for k, v in step["env"].items()}
        steps.append(rendered)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        if args.tool == "actionlint":
            workflow = {
                "name": "Composite action shell validation", "on": "push",
                "jobs": {"test": {"runs-on": "ubuntu-latest", "steps": steps}},
            }
            path = root / "workflow.yml"
            path.write_text(yaml.safe_dump(workflow, sort_keys=False))
            return subprocess.run(["actionlint", "-color", str(path)]).returncode
        paths = []
        for i, step in enumerate(steps):
            path = root / (str(i) + ".sh")
            path.write_text("#!/usr/bin/env bash\n" + step["run"] + "\n")
            paths.append(str(path))
        return subprocess.run(["shellcheck", "--shell=bash", *paths]).returncode


if __name__ == "__main__":
    raise SystemExit(main())
