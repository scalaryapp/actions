#!/usr/bin/env bash
# Runs scy bundle for the checked-out commit.
#
# SCY_EXTRA_ARGS is split into arguments the way a shell splits words, with
# quotes and backslashes honoured, but nothing in it is expanded or run:
# "$(...)", backticks, "$VAR", ";" and globs all reach scy as literal text.
set -euo pipefail

args=()
if [ -n "${SCY_EXTRA_ARGS:-}" ]; then
  split="$(mktemp)"
  trap 'rm -f "$split"' EXIT
  # xargs only splits and unquotes; an unmatched quote fails the step.
  if ! printf '%s' "$SCY_EXTRA_ARGS" | xargs printf '%s\0' >"$split"; then
    echo "::error::extra-args has an unmatched quote" >&2
    exit 1
  fi
  mapfile -d '' args <"$split"
fi

revision="$(git rev-parse HEAD)"
scy bundle --app "${SCY_APP:-}" --revision "$revision" ${args[@]+"${args[@]}"}
