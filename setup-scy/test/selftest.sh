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
STUB
printf '#!/bin/sh\nexit 0\n' >"$work/stage/docker-credential-scy"
chmod +x "$work/stage/scy" "$work/stage/docker-credential-scy"
tar -C "$work/stage" -czf "$work/releases/9.9.9/scy-9.9.9-linux-amd64.tar.gz" scy docker-credential-scy
good="$(sha "$work/releases/9.9.9/scy-9.9.9-linux-amd64.tar.gz")"
printf '%s  scy-9.9.9-linux-amd64.tar.gz\n' "$good" >"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"

# action copies the action with a release.env pinning 9.9.9 at the given hash.
action() {
  rm -rf "$work/action"
  mkdir -p "$work/action"
  cp "$here/setup.sh" "$here/action.yml" "$work/action/"
  printf 'SCY_VERSION=9.9.9\nSHA256_linux_amd64=%s\n' "$1" >"$work/action/release.env"
}

org_id_fixture=scid_org_tam2ku7l8nap5rql5jvp6dpc5k

run() {
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp"
  : >"$work/runner/env" && : >"$work/runner/path" && : >"$work/scy.log"
  (cd "$work/runner" && env -i PATH="/usr/bin:/bin" HOME="$work/runner" RUNNER_TEMP="$work/runner/temp" \
    RUNNER_OS="${OS:-Linux}" RUNNER_ARCH="${ARCH:-X64}" GITHUB_ENV="$work/runner/env" GITHUB_PATH="$work/runner/path" \
    GITHUB_ACTION_PATH="$work/action" SETUP_SCY_TEST_RELEASES_URL="file://$work/releases" SCY_STUB_LOG="$work/scy.log" \
    SETUP_SCY_ORG_ID="$org_id_fixture" "$@" bash "$work/action/setup.sh") >"$work/out" 2>&1
}

installed() { [ -x "$work/runner/temp/setup-scy/bin/scy" ] && [ -x "$work/runner/temp/setup-scy/bin/docker-credential-scy" ]; }

# --- The pinned release installs, the identity is exported, and Docker is configured.
action "$good"
run SETUP_SCY_IDENTITY=scid_wi_756750k975uol2bkch5t5ci8p0 SETUP_SCY_HOST=scalary.com && pass "pinned install succeeds" || bad "pinned install failed: $(cat "$work/out")"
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

# --- An explicit version is checked against that release's SHA256SUMS.
action "$good"
run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=9.9.9 && installed && pass "explicit version installs" || bad "explicit version: $(cat "$work/out")"
printf '%s  scy-9.9.9-linux-amd64.tar.gz\n' "$(printf '1%.0s' {1..64})" >"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION=9.9.9; then bad "explicit version with a wrong sum accepted"; else pass "explicit version with a wrong sum refused"; fi
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION='9.9.9;id'; then bad "malformed version accepted"; else pass "malformed version refused"; fi

# --- Unsupported runners are refused.
if OS=Windows run SETUP_SCY_IDENTITY=scid_wi_x; then bad "Windows accepted"; else pass "Windows refused"; fi

# --- action.yml puts no expression in run: text; inputs reach the script only through env.
if grep -n '\${{' "$here/action.yml" | grep -vE '^[0-9]+:        (SETUP_SCY_[A-Z]+: \$\{\{ inputs\.[a-z]+ \}\}|SETUP_SCY_ORG_ID: \$\{\{ inputs\.org-id \}\})$' | grep -q .; then
  bad "action.yml has an expression outside the env mapping"
else
  pass "action.yml expressions only in env"
fi

# --- Platform selection. The real-runner job runs Linux X64 only, so macOS and ARM64 are proven here.
# Each case pins only its own platform's sum; every other platform's pin is wrong.
zeros="$(printf '0%.0s' {1..64})"
platform_action() {
  action "$zeros"
  printf '%s=%s\n' "$1" "$2" >>"$work/action/release.env"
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
platform_installed() { installed && grep -qF "# $1" "$work/runner/temp/setup-scy/bin/docker-credential-scy"; }

platform_action SHA256_darwin_amd64 "$(platform_archive scy-9.9.9-darwin-amd64.zip)"
OS=macOS run SETUP_SCY_IDENTITY=scid_wi_x && platform_installed scy-9.9.9-darwin-amd64.zip &&
  pass "macOS selects darwin zip and installs through unzip" || bad "macOS selects darwin zip and installs through unzip: $(cat "$work/out")"
platform_action SHA256_linux_arm64 "$(platform_archive scy-9.9.9-linux-arm64.tar.gz)"
ARCH=ARM64 run SETUP_SCY_IDENTITY=scid_wi_x && platform_installed scy-9.9.9-linux-arm64.tar.gz &&
  pass "ARM64 selects arm64" || bad "ARM64 selects arm64: $(cat "$work/out")"

# --- The host and version guards refuse before anything reaches GITHUB_ENV or the network.
action "$good"
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_HOST=$'scalary.com\nPATH=/evil'; then bad "host input guard refuses invalid input"; else
  grep -qF 'host must not contain control characters or line breaks' "$work/out" && [ ! -s "$work/runner/env" ] &&
    pass "host input guard refuses invalid input" || bad "host input guard refuses invalid input: $(cat "$work/out")"
fi
if run SETUP_SCY_IDENTITY=scid_wi_x SETUP_SCY_VERSION='9.9.9;id'; then bad "version input guard refuses invalid input"; else
  grep -qxF '::error::version must look like 0.0.46' "$work/out" &&
    pass "version input guard refuses invalid input" || bad "version input guard refuses invalid input: $(cat "$work/out")"
fi
identity_fixture=scid_wi_756750k975uol2bkch5t5ci8p0

test_setup_scy_requires_org_id() {
  if run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_ORG_ID=''; then bad "missing org id accepted"; else pass "missing org id refused"; fi
  local want="::error::Name the organization this job builds for: the setup-scy step's \`org-id\` input, or SCALARY_ORG_ID. The organization's Settings page shows it. Missing: SCALARY_ORG_ID."
  grep -qxF "$want" "$work/out" >/dev/null && pass "missing org id gets id-only message" || bad "missing org id gets id-only message"
  [ ! -s "$work/runner/env" ] && pass "missing org id leaves GITHUB_ENV empty" || bad "missing org id wrote GITHUB_ENV"
  installed && bad "installed without org id" || pass "nothing installed without org id"
}

test_setup_scy_exports_only_org_id() {
  run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_ORG_ID="$org_id_fixture" && pass "id-only setup accepted" || bad "id-only setup refused"
  grep -qxF "SCALARY_ORG_ID=$org_id_fixture" "$work/runner/env" >/dev/null && pass "org id exported" || bad "org id not exported"
  grep -q '^SCALARY_ORG_NAME=' "$work/runner/env" >/dev/null && bad "org name exported" || pass "org name not exported"
  grep -q '^  org-name:' "$here/action.yml" >/dev/null && bad "org-name input retained" || pass "no org-name input"
}

test_setup_scy_rejects_org_id_control_characters() {
  if run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_ORG_ID=$'valid\r'; then bad "org id CR accepted"; else pass "org id CR refused"; fi
  [ ! -s "$work/runner/env" ] && pass "CR leaves GITHUB_ENV empty" || bad "CR wrote GITHUB_ENV"
  if run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_ORG_ID=$'valid\n'; then bad "org id LF accepted"; else pass "org id LF refused"; fi
  [ ! -s "$work/runner/env" ] && pass "LF leaves GITHUB_ENV empty" || bad "LF wrote GITHUB_ENV"
}

test_setup_scy_trims_org_id() {
  run SETUP_SCY_IDENTITY="$identity_fixture" SETUP_SCY_ORG_ID="  $org_id_fixture  " && pass "trimmed org id accepted" || bad "trimmed org id refused"
  grep -qxF "SCALARY_ORG_ID=$org_id_fixture" "$work/runner/env" >/dev/null && pass "org id trimmed" || bad "org id not trimmed"
}

test_setup_scy_requires_org_id
test_setup_scy_exports_only_org_id
test_setup_scy_rejects_org_id_control_characters
test_setup_scy_trims_org_id

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
