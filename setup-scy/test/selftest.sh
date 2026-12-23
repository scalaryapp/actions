#!/usr/bin/env bash
# The payloads are literal on purpose (SC2016), and pass/bad never fail (SC2015).
# shellcheck disable=SC2016,SC2015
# Self-test for setup-scy. Runs setup.sh against a fake release served from a local directory, with a
# stub scy: no network, no Scalary, no real credentials.
#
#   bash setup-scy/test/selftest.sh
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
pass() { echo "ok   $*"; }
bad() {
  echo "FAIL $*"
  failures=$((failures + 1))
}

if command -v sha256sum >/dev/null; then sha() { sha256sum "$1" | awk '{print $1}'; }; else sha() { shasum -a 256 "$1" | awk '{print $1}'; }; fi

# A fake release 9.9.9: stub binaries that record how they were run.
mkdir -p "$work/stage" "$work/releases/9.9.9"
cat >"$work/stage/scy" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$SCY_STUB_LOG"
printf 'SCALARY_ACCOUNT_ID=%s\nSCALARY_HOST=%s\n' "$SCALARY_ACCOUNT_ID" "$SCALARY_HOST" >>"$SCY_STUB_LOG"
printf 'SCALARY_ORG_ID=%s\n' "${SCALARY_ORG_ID-unset}" >>"$SCY_STUB_LOG"
printf 'HOME=%s\nDOCKER_CONFIG=%s\n' "${HOME-unset}" "${DOCKER_CONFIG-unset}" >>"$SCY_STUB_LOG"
# scy uses a saved active remote ahead of the identity, so record whether its HOME holds a saved config.
if [ -e "${HOME-}/.scalary/scalary-cli.toml" ]; then echo 'saved config: present'; else echo 'saved config: none'; fi >>"$SCY_STUB_LOG"
STUB
cat >"$work/stage/docker-credential-scy" <<'STUB'
#!/usr/bin/env bash
printf 'docker-credential-scy %s\nHOME=%s\nDOCKER_CONFIG=%s\n' "$*" "${HOME-unset}" "${DOCKER_CONFIG-unset}" >"$SCY_STUB_LOG"
if [ -e "${HOME-}/.scalary/scalary-cli.toml" ]; then echo 'saved config: present'; else echo 'saved config: none'; fi >>"$SCY_STUB_LOG"
STUB
chmod +x "$work/stage/scy" "$work/stage/docker-credential-scy"
tar -C "$work/stage" -czf "$work/releases/9.9.9/scy-9.9.9-linux-amd64.tar.gz" scy docker-credential-scy
good="$(sha "$work/releases/9.9.9/scy-9.9.9-linux-amd64.tar.gz")"

# action copies the action and publishes 9.9.9's SHA256SUMS with the given linux-amd64 hash.
action() {
  rm -rf "$work/action"
  mkdir -p "$work/action"
  cp "$here/setup.sh" "$here/action.yml" "$work/action/"
  printf '%s  scy-9.9.9-linux-amd64.tar.gz\n' "$1" >"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"
}

# run runs setup.sh on a fresh runner. With KEEP=job it runs a later setup-scy step of the same job
# instead: the runner, its HOME and the GITHUB_ENV and GITHUB_PATH files stay.
run() {
  if [ "${KEEP:-}" != job ]; then
    rm -rf "$work/runner" && mkdir -p "$work/runner/temp"
    : >"$work/runner/env" && : >"$work/runner/path"
  fi
  : >"$work/scy.log"
  (cd "$work/runner" && env -i PATH="/usr/bin:/bin" HOME="$work/runner" RUNNER_TEMP="$work/runner/temp" \
    RUNNER_OS="${OS:-Linux}" RUNNER_ARCH="${ARCH:-X64}" GITHUB_ENV="$work/runner/env" GITHUB_PATH="$work/runner/path" \
    GITHUB_ACTION_PATH="$work/action" SETUP_SCY_TEST_RELEASES_URL="file://$work/releases" SCY_STUB_LOG="$work/scy.log" \
    SETUP_SCY_VERSION=9.9.9 "$@" bash "$work/action/setup.sh") >"$work/out" 2>&1
}

installed() {
  local name
  for name in scy docker-credential-scy; do
    [ -x "$work/runner/temp/setup-scy/bin/$name" ] && [ -x "$work/runner/temp/setup-scy/libexec/$name" ] || return 1
  done
}

# --- An exact release installs, the identity is exported, and Docker is configured.
action "$good"
run SETUP_SCY_IDENTITY=scid_wi_756750k975uol2bkch5t5ci8p0 SETUP_SCY_HOST=scalary.com && pass "exact version install succeeds" || bad "exact version install failed: $(cat "$work/out")"
installed && pass "scy and docker-credential-scy installed" || bad "binaries missing"
grep -qx "$work/runner/temp/setup-scy/bin" "$work/runner/path" && pass "bin dir added to GITHUB_PATH" || bad "GITHUB_PATH: $(cat "$work/runner/path")"
grep -qx 'SCALARY_ACCOUNT_ID=scid_wi_756750k975uol2bkch5t5ci8p0' "$work/runner/env" && pass "identity exported as SCALARY_ACCOUNT_ID" || bad "GITHUB_ENV: $(cat "$work/runner/env")"
grep -qx 'SCALARY_HOST=scalary.com' "$work/runner/env" && pass "host exported as SCALARY_HOST" || bad "GITHUB_ENV: $(cat "$work/runner/env")"
grep -qx 'remote configure-docker' "$work/scy.log" && grep -qx 'SCALARY_ACCOUNT_ID=scid_wi_756750k975uol2bkch5t5ci8p0' "$work/scy.log" &&
  pass "scy remote configure-docker ran as the identity" || bad "scy log: $(cat "$work/scy.log")"

# --- No identity: scy's message, nothing installed.
want_msg="::error::Name the workload identity this job signs in as: the setup-scy step's \`identity\` input, or SCALARY_ACCOUNT_ID. The app's Source settings show it."
for empty in "" "   "; do
  if run SETUP_SCY_IDENTITY="$empty"; then bad "empty identity accepted"; else pass "empty identity refused"; fi
  grep -qxF "$want_msg" "$work/out" && pass "empty identity gets scy's message" || bad "message: $(cat "$work/out")"
  installed && bad "installed without an identity" || pass "nothing installed without an identity"
done

# --- A line break can't add to GITHUB_ENV.
if run SETUP_SCY_IDENTITY=$'scid_wi_x\nPATH=/evil'; then bad "identity with a newline accepted"; else pass "identity with a newline refused"; fi
[ -s "$work/runner/env" ] && bad "GITHUB_ENV written: $(cat "$work/runner/env")" || pass "GITHUB_ENV untouched"

# --- Inputs are data, never shell.
run SETUP_SCY_IDENTITY='scid_wi_$(touch '"$work"'/pwned)`touch '"$work"'/pwned2`' || true
[ -e "$work/pwned" ] || [ -e "$work/pwned2" ] && bad "identity ran as shell" || pass "identity not evaluated"
grep -qF 'SCALARY_ACCOUNT_ID=scid_wi_$(touch' "$work/runner/env" && pass "identity exported literally" || bad "GITHUB_ENV: $(cat "$work/runner/env")"

# --- A tampered archive is refused before anything is installed.
action "$(printf '0%.0s' {1..64})"
if run SETUP_SCY_IDENTITY=scid_wi_x; then bad "checksum mismatch accepted"; else pass "checksum mismatch refused"; fi
grep -q 'failed its checksum' "$work/out" && pass "mismatch says so" || bad "message: $(cat "$work/out")"
installed && bad "installed a tampered archive" || pass "nothing installed from a tampered archive"

# --- The version is required: an exact version or latest, with no default. A missing or malformed
# value is refused before any download: the releases URL points nowhere, so a download would fail
# with a different message.
missing_msg="::error::version is required: set it to an exact version such as 0.0.51 (recommended for credentialed CI) or to 'latest'"
malformed_msg="::error::version must be an exact version such as 0.0.51 or 0.0.52-rc.1 (recommended for credentialed CI), or 'latest'"
refused_before_download() {
  local want="$1" label="$2"
  shift 2
  if run SETUP_SCY_TEST_RELEASES_URL="file://$work/nowhere" SETUP_SCY_IDENTITY=scid_wi_x "$@"; then bad "$label accepted"; return; fi
  grep -qxF "$want" "$work/out" && pass "$label refused with its message" || bad "$label message: $(cat "$work/out")"
  [ ! -s "$work/runner/env" ] && [ ! -s "$work/runner/path" ] && ! installed && pass "$label installs nothing" || bad "$label installed or exported"
}
action "$good"
refused_before_download "$missing_msg" "empty version" SETUP_SCY_VERSION=
refused_before_download "$missing_msg" "blank version" SETUP_SCY_VERSION='   '
for v in '9.9.9;id' v9.9.9 9.9 9.9.9.9 9.9.9-beta.1 9.9.9-rc LATEST ' 9.9.9' $'latest\n' 09.9.9; do
  refused_before_download "$malformed_msg" "malformed version $(printf '%q' "$v")" SETUP_SCY_VERSION="$v"
done
# scy-bundle runs this script with its own input name, so the message names the input the caller set.
refused_before_download "${missing_msg/version is/scy-version is}" "missing scy-bundle scy-version" SETUP_SCY_VERSION_INPUT=scy-version SETUP_SCY_VERSION=
version_spec="$(sed -n '/^  version:/,/^  [a-z]/p' "$here/action.yml")"
grep -qx '    required: true' <<<"$version_spec" && ! grep -q '^    default:' <<<"$version_spec" &&
  pass "action.yml requires version with no default" || bad "action.yml version input is not required, or has a default"
[ ! -e "$here/release.env" ] && ! grep -q 'release.env' "$here/setup.sh" "$here/action.yml" &&
  pass "no committed release digests" || bad "release.env is still present or referenced"

# --- An exact version is checked against that release's SHA256SUMS.
action "$good"
run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=9.9.9 && installed && pass "exact version installs" || bad "exact version: $(cat "$work/out")"
action "$(printf '1%.0s' {1..64})"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=9.9.9; then bad "exact version with a wrong sum accepted"; else pass "exact version with a wrong sum refused"; fi
installed && bad "installed with a wrong sum" || pass "nothing installed with a wrong sum"
printf '%s  scy-9.9.9-darwin-arm64.zip\n' "$good" >"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=9.9.9; then bad "SHA256SUMS without the archive accepted"; else pass "SHA256SUMS without the archive refused"; fi
grep -qF 'no checksum for scy-9.9.9-linux-amd64.tar.gz' "$work/out" && pass "missing sum says so" || bad "message: $(cat "$work/out")"

# --- latest resolves through the bucket's latest-version pointer, then checks that release's sums.
action "$good"
printf '9.9.9' >"$work/releases/latest-version"
run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=latest && installed && grep -qxF 'Installed scy 9.9.9; this job signs in as scid_wi_x' "$work/out" &&
  pass "latest resolves through latest-version" || bad "latest: $(cat "$work/out")"
action "$(printf '1%.0s' {1..64})"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=latest; then bad "latest with a wrong sum accepted"; else pass "latest with a wrong sum refused"; fi
installed && bad "latest installed with a wrong sum" || pass "nothing installed for latest with a wrong sum"
action "$good"
printf '../9.9.9' >"$work/releases/latest-version"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=latest; then bad "malformed latest pointer accepted"; else pass "malformed latest pointer refused"; fi
grep -qF "the latest scy release pointer doesn't hold an exact version" "$work/out" && pass "malformed pointer says so" || bad "message: $(cat "$work/out")"
rm -f "$work/releases/latest-version"

# --- Unsupported runners are refused.
if OS=Windows run SETUP_SCY_IDENTITY=scid_wi_x; then bad "Windows accepted"; else pass "Windows refused"; fi

# --- action.yml puts no expression in run: text; inputs reach the script only through env.
if grep -n '\${{' "$here/action.yml" | grep -vE '^[0-9]+:        SETUP_SCY_[A-Z]+: \$\{\{ inputs\.[a-z]+ \}\}$' | grep -q .; then
  bad "action.yml has an expression outside the env mapping"
else
  pass "action.yml expressions only in env"
fi

# --- Platform selection. The real-runner job runs Linux X64 only, so macOS and ARM64 are proven here.
# Each case publishes only its own platform's right sum; every other platform's sum is wrong.
zeros="$(printf '0%.0s' {1..64})"
platform_action() {
  action "$zeros"
  printf '%s  %s\n' "$2" "$1" >>"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"
}
platform_archive() {
  local name="$1"
  rm -rf "$work/platform" && mkdir -p "$work/platform"
  cp "$work/stage/scy" "$work/stage/docker-credential-scy" "$work/platform/"
  printf '#!/bin/sh\n# %s\nexit 0\n' "$name" >"$work/platform/docker-credential-scy"
  case "$name" in
    *.zip) (cd "$work/platform" && python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    [z.write(f) for f in ("scy", "docker-credential-scy")]' "$work/releases/9.9.9/$name") ;;
    *) tar -C "$work/platform" -czf "$work/releases/9.9.9/$name" scy docker-credential-scy ;;
  esac
  sha "$work/releases/9.9.9/$name"
}
platform_installed() { installed && grep -qF "# $1" "$work/runner/temp/setup-scy/libexec/docker-credential-scy"; }

platform_action scy-9.9.9-darwin-amd64.zip "$(platform_archive scy-9.9.9-darwin-amd64.zip)"
OS=macOS run SETUP_SCY_IDENTITY=scid_wi_x && platform_installed scy-9.9.9-darwin-amd64.zip &&
  pass "macOS selects darwin zip and installs through unzip" || bad "macOS selects darwin zip and installs through unzip: $(cat "$work/out")"
platform_action scy-9.9.9-linux-arm64.tar.gz "$(platform_archive scy-9.9.9-linux-arm64.tar.gz)"
ARCH=ARM64 run SETUP_SCY_IDENTITY=scid_wi_x && platform_installed scy-9.9.9-linux-arm64.tar.gz &&
  pass "ARM64 selects arm64" || bad "ARM64 selects arm64: $(cat "$work/out")"

# --- The host and version guards refuse before anything reaches GITHUB_ENV or the network.
action "$good"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_HOST=$'scalary.com\nPATH=/evil'; then bad "host input guard refuses invalid input"; else
  grep -qF 'host must not contain control characters or line breaks' "$work/out" && [ ! -s "$work/runner/env" ] &&
    pass "host input guard refuses invalid input" || bad "host input guard refuses invalid input: $(cat "$work/out")"
fi
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION='9.9.9;id'; then bad "version input guard refuses invalid input"; else
  grep -qxF "$malformed_msg" "$work/out" &&
    pass "version input guard refuses invalid input" || bad "version input guard refuses invalid input: $(cat "$work/out")"
fi
identity_fixture=scid_wi_756750k975uol2bkch5t5ci8p0

test_setup_scy_identity_host_version_only() {
  action "$good"
  run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_VERSION=9.9.9 SETUP_SCY_ORG_ID=scid_org_tam2ku7l8nap5rql5jvp6dpc5k && pass "identity-only setup accepted" || bad "identity-only setup refused: $(cat "$work/out")"
  grep -q '^SCALARY_ORG_ID=' "$work/runner/env" && bad "org id exported" || pass "no org id exported, even when SETUP_SCY_ORG_ID is set"
  grep -q '^SCALARY_ORG_NAME=' "$work/runner/env" && bad "org name exported" || pass "no org name exported"
  grep -qE '^  org-(id|name):' "$here/action.yml" && bad "org input retained" || pass "no org input"
  grep -q 'SETUP_SCY_ORG_ID' "$here/action.yml" "$here/setup.sh" && bad "SETUP_SCY_ORG_ID still read" || pass "SETUP_SCY_ORG_ID not read"
}

test_setup_scy_refuses_version_before_org_derivation() {
  action "$good"
  sed -i.bak 's/^scy_min_version=0\.0\.51$/scy_min_version=9.9.9/' "$work/action/setup.sh"
  local want="::error::scy 9.9.8 is older than 9.9.9, the first release that finds this job's organization from its workload identity. Use 9.9.9 or later, or 'latest'."
  refused_before_download "$want" "version below floor" SETUP_SCY_VERSION=9.9.8
  refused_before_download "${want/9.9.8/9.9.9-rc.1}" "candidate below floor" SETUP_SCY_VERSION=9.9.9-rc.1
  if run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_VERSION=9.9.10; then bad "missing 9.9.10 release installed"; else
    grep -qxF '::error::couldn'"'"'t download the checksums for scy 9.9.10' "$work/out" &&
      pass "9.9.10 passes the floor numerically" || bad "9.9.10 compared as text: $(cat "$work/out")"
  fi
  run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_VERSION=9.9.9 && installed && pass "the floor itself installs" || bad "floor version: $(cat "$work/out")"
  printf '9.9.8\n' >"$work/releases/latest-version"
  if run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_VERSION=latest; then
    bad "latest below floor accepted"
  else
    grep -qxF "$want" "$work/out" && [ ! -s "$work/runner/env" ] && ! installed &&
      pass "latest below floor refused" || bad "latest floor refusal: $(cat "$work/out")"
  fi
}

test_monorepo_two_bundle_steps_write_no_org_id() {
  action "$good"
  run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_VERSION=9.9.9 || { bad "setup for the monorepo job failed: $(cat "$work/out")"; return; }
  local app line
  local -a job_env
  mapfile -t job_env <"$work/runner/env"
  for app in a b; do
    : >"$work/scy.log"
    (cd "$work/runner" && env -i PATH="$work/runner/temp/setup-scy/bin:/usr/bin:/bin" SCY_STUB_LOG="$work/scy.log" \
      "${job_env[@]}" scy bundle --app "$app") || bad "scy bundle --app $app failed"
    grep -qx "bundle --app $app" "$work/scy.log" && pass "scy bundle --app $app ran" || bad "scy log for $app: $(cat "$work/scy.log")"
    grep -qx "SCALARY_ACCOUNT_ID=$identity_fixture" "$work/scy.log" && pass "app $app signs in as the one identity" || bad "identity for $app: $(cat "$work/scy.log")"
    line="$(grep '^SCALARY_ORG_ID=' "$work/scy.log" || true)"
    [ "$line" = 'SCALARY_ORG_ID=unset' ] && pass "app $app sees no org id" || bad "app $app saw $line"
  done
}

# An account saved on the runner with scy auth login: its active remote would sign scy in ahead of the
# workload identity if scy read the runner's ~/.scalary.
saved_account='[scalary]
active_remote = "saved"

[scalary.remotes]
[scalary.remotes.saved]
name = "saved"
host = "saved.scalary.test"
account_id = "scid_user_saved"
'

save_account() {
  mkdir -p "$work/runner/.scalary" && printf '%s' "$saved_account" >"$work/runner/.scalary/scalary-cli.toml"
}

saved_account_untouched() {
  [ "$(cat "$work/runner/.scalary/scalary-cli.toml")" = "$(printf '%s' "$saved_account")" ] &&
    [ ! -L "$work/runner/.scalary/scalary-cli.toml" ]
}

# later_step runs "$@" as a later step of the job: the runner's own HOME, PATH with GITHUB_PATH's
# entries first, and GITHUB_ENV's variables, as the runner sets them. Extra variables go in STEP_ENV.
later_step() {
  local -a job_env job_path step_env=()
  mapfile -t job_env <"$work/runner/env"
  mapfile -t job_path <"$work/runner/path"
  [ -n "${STEP_ENV:-}" ] && step_env=("$STEP_ENV")
  : >"$work/scy.log"
  (cd "$work/runner" && env -i PATH="$(IFS=:; echo "${job_path[*]}"):/usr/bin:/bin" HOME="$work/runner" \
    SCY_STUB_LOG="$work/scy.log" "${job_env[@]}" ${step_env[@]+"${step_env[@]}"} "$@") >"$work/out" 2>&1
}

test_setup_scy_signs_in_as_the_identity_over_a_saved_account() {
  action "$good"
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp" && save_account
  : >"$work/runner/env" && : >"$work/runner/path"
  KEEP=job run SETUP_SCY_IDENTITY="$identity_fixture" || { bad "setup-scy with a saved account failed: $(cat "$work/out")"; return; }
  pass "setup-scy runs on a runner with a saved account"
  grep -qx 'remote configure-docker' "$work/scy.log" && grep -qx "HOME=$work/runner/temp/setup-scy/home" "$work/scy.log" &&
    pass "configure-docker runs with the job's own HOME" || bad "configure-docker: $(cat "$work/scy.log")"
  grep -qx "SCALARY_ACCOUNT_ID=$identity_fixture" "$work/scy.log" &&
    pass "configure-docker runs as the identity" || bad "configure-docker identity: $(cat "$work/scy.log")"
  grep -qx "DOCKER_CONFIG=$work/runner/.docker" "$work/scy.log" &&
    pass "configure-docker keeps the runner's Docker configuration" || bad "DOCKER_CONFIG: $(cat "$work/scy.log")"
  saved_account_untouched && pass "the saved account is left as it was" || bad "the saved account changed"
  [ ! -e "$work/runner/temp/setup-scy/home/.scalary/scalary-cli.toml" ] &&
    pass "the job's HOME starts without the saved account" || bad "the saved account reached the job's HOME"
  local job_home="$work/runner/temp/setup-scy/home"
  [ "$({ stat -c %a "$job_home" || stat -f %Lp "$job_home"; } 2>/dev/null)" = 700 ] &&
    pass "the job's HOME is private to the runner's user" || bad "the job's HOME mode"
  grep -q 'saved' "$work/out" && bad "setup-scy mentioned the saved account: $(cat "$work/out")" || pass "setup-scy says nothing about the saved account"
}

test_later_steps_sign_in_as_the_identity() {
  action "$good"
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp" && save_account
  : >"$work/runner/env" && : >"$work/runner/path"
  KEEP=job run SETUP_SCY_IDENTITY="$identity_fixture" || { bad "setup-scy failed: $(cat "$work/out")"; return; }
  later_step scy bundle --app a || bad "a later scy step failed: $(cat "$work/out")"
  grep -qx 'bundle --app a' "$work/scy.log" && grep -qx "HOME=$work/runner/temp/setup-scy/home" "$work/scy.log" &&
    grep -qx "SCALARY_ACCOUNT_ID=$identity_fixture" "$work/scy.log" &&
    pass "a later scy step signs in as the identity, not the saved account" || bad "later scy step: $(cat "$work/scy.log")"
  later_step bash -c 'echo docker-registry.scalary.com | docker-credential-scy get' || bad "docker-credential-scy failed: $(cat "$work/out")"
  grep -qx 'docker-credential-scy get' "$work/scy.log" && grep -qx "HOME=$work/runner/temp/setup-scy/home" "$work/scy.log" &&
    grep -qx "DOCKER_CONFIG=$work/runner/.docker" "$work/scy.log" &&
    pass "Docker's credential helper signs in as the identity too" || bad "docker-credential-scy: $(cat "$work/scy.log")"
  STEP_ENV="DOCKER_CONFIG=$work/own-docker" later_step scy remote configure-docker || bad "scy with DOCKER_CONFIG failed"
  grep -qx "DOCKER_CONFIG=$work/own-docker" "$work/scy.log" &&
    pass "a job's own DOCKER_CONFIG is kept" || bad "DOCKER_CONFIG override: $(cat "$work/scy.log")"
  KEEP=job run SETUP_SCY_IDENTITY="$identity_fixture" && grep -qx "HOME=$work/runner/temp/setup-scy/home" "$work/scy.log" &&
    pass "a second setup-scy step in the same job signs in as the identity" || bad "second setup-scy step: $(cat "$work/out")"
  later_step scy bundle --app b && grep -qx "HOME=$work/runner/temp/setup-scy/home" "$work/scy.log" &&
    pass "scy after the second setup-scy step still signs in as the identity" || bad "scy after the second step: $(cat "$work/scy.log")"
  saved_account_untouched && pass "the saved account is still as it was" || bad "the saved account changed"
}

test_wrappers_quote_the_runner_temp_path() {
  action "$good"
  local temp="$work/runner/te mp \$(touch $work/pwned3)"
  rm -rf "$work/runner" && mkdir -p "$temp"
  : >"$work/runner/env" && : >"$work/runner/path"
  KEEP=job run SETUP_SCY_IDENTITY="$identity_fixture" RUNNER_TEMP="$temp" || { bad "setup-scy with an odd RUNNER_TEMP failed: $(cat "$work/out")"; return; }
  grep -qxF "HOME=$temp/setup-scy/home" "$work/scy.log" && [ ! -e "$work/pwned3" ] &&
    pass "the wrapper runs scy with an odd RUNNER_TEMP, as data" || bad "odd RUNNER_TEMP: $(cat "$work/scy.log")"
}

# A remote a step saved in the job's own scy configuration, as scy auth login does, and made active.
job_saved_remote='[scalary]
active_remote = "jobsaved"

[scalary.remotes]
[scalary.remotes.jobsaved]
name = "jobsaved"
host = "jobsaved.scalary.test"
account_id = "scid_user_jobsaved"
'

test_a_new_identity_takes_precedence_over_a_remote_saved_in_the_job() {
  action "$good"
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp" && save_account
  : >"$work/runner/env" && : >"$work/runner/path"
  local job_home="$work/runner/temp/setup-scy/home" identity_b=scid_wi_b0b0b0b0b0b0b0b0b0b0b0b0b0
  KEEP=job run SETUP_SCY_IDENTITY="$identity_fixture" || { bad "setup-scy with identity A failed: $(cat "$work/out")"; return; }
  mkdir -p "$job_home/.scalary" && printf '%s' "$job_saved_remote" >"$job_home/.scalary/scalary-cli.toml"
  later_step scy deploy && grep -qx 'saved config: present' "$work/scy.log" &&
    pass "a later step sees the remote it saved in the job" || bad "the job's saved remote: $(cat "$work/scy.log")"
  KEEP=job run SETUP_SCY_IDENTITY="$identity_b" || { bad "setup-scy with identity B failed: $(cat "$work/out")"; return; }
  grep -qx 'remote configure-docker' "$work/scy.log" && grep -qx "HOME=$job_home" "$work/scy.log" &&
    grep -qx "SCALARY_ACCOUNT_ID=$identity_b" "$work/scy.log" && grep -qx 'saved config: none' "$work/scy.log" &&
    pass "identity B's setup signs in with no saved remote ahead of it" || bad "identity B's setup: $(cat "$work/scy.log")"
  grep -qxF "Installed scy 9.9.9; this job signs in as $identity_b" "$work/out" &&
    pass "identity B's setup reports identity B" || bad "identity B's message: $(cat "$work/out")"
  [ ! -e "$job_home/.scalary" ] && [ "$({ stat -c %a "$job_home" || stat -f %Lp "$job_home"; } 2>/dev/null)" = 700 ] &&
    pass "identity B starts with an empty, private job HOME" || bad "the job's HOME after identity B: $(ls -la "$job_home")"
  later_step scy bundle --app b && grep -qx "HOME=$job_home" "$work/scy.log" &&
    grep -qx "SCALARY_ACCOUNT_ID=$identity_b" "$work/scy.log" && grep -qx 'saved config: none' "$work/scy.log" &&
    pass "a later step signs in as identity B, not the job's saved remote" || bad "later step after identity B: $(cat "$work/scy.log")"
  later_step bash -c 'echo docker-registry.scalary.com | docker-credential-scy get' &&
    grep -qx "HOME=$job_home" "$work/scy.log" && grep -qx 'saved config: none' "$work/scy.log" &&
    pass "Docker's credential helper signs in as identity B too" || bad "docker-credential-scy after identity B: $(cat "$work/scy.log")"
  saved_account_untouched && pass "the runner's saved account is still as it was" || bad "the runner's saved account changed"
}

test_no_identity_leaves_a_saved_account_alone() {
  action "$good"
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp" && save_account
  : >"$work/runner/env" && : >"$work/runner/path"
  if KEEP=job run SETUP_SCY_IDENTITY=; then bad "setup-scy without an identity accepted"; else
    grep -qxF "$want_msg" "$work/out" && pass "no identity: scy's identity message, with a saved account present" || bad "no identity message: $(cat "$work/out")"
  fi
  saved_account_untouched && [ ! -s "$work/runner/env" ] && ! installed &&
    pass "no identity: the saved account is left alone and nothing is installed" || bad "no identity changed the runner"
}

test_setup_scy_identity_host_version_only
test_setup_scy_refuses_version_before_org_derivation
test_monorepo_two_bundle_steps_write_no_org_id
test_setup_scy_signs_in_as_the_identity_over_a_saved_account
test_later_steps_sign_in_as_the_identity
test_wrappers_quote_the_runner_temp_path
test_a_new_identity_takes_precedence_over_a_remote_saved_in_the_job
test_no_identity_leaves_a_saved_account_alone

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
