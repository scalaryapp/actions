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

# action copies the action and publishes 9.9.9's SHA256SUMS with the given linux-amd64 hash.
action() {
  rm -rf "$work/action"
  mkdir -p "$work/action"
  cp "$here/setup.sh" "$here/action.yml" "$work/action/"
  printf '%s  scy-9.9.9-linux-amd64.tar.gz\n' "$1" >"$work/releases/9.9.9/scy-9.9.9-SHA256SUMS"
}

org_id_fixture=scid_org_tam2ku7l8nap5rql5jvp6dpc5k

run() {
  rm -rf "$work/runner" && mkdir -p "$work/runner/temp"
  : >"$work/runner/env" && : >"$work/runner/path" && : >"$work/scy.log"
  (cd "$work/runner" && env -i PATH="/usr/bin:/bin" HOME="$work/runner" RUNNER_TEMP="$work/runner/temp" \
    RUNNER_OS="${OS:-Linux}" RUNNER_ARCH="${ARCH:-X64}" GITHUB_ENV="$work/runner/env" GITHUB_PATH="$work/runner/path" \
    GITHUB_ACTION_PATH="$work/action" SETUP_SCY_TEST_RELEASES_URL="file://$work/releases" SCY_STUB_LOG="$work/scy.log" \
    SETUP_SCY_ORG_ID="$org_id_fixture" SETUP_SCY_VERSION=9.9.9 "$@" bash "$work/action/setup.sh") >"$work/out" 2>&1
}

installed() { [ -x "$work/runner/temp/setup-scy/bin/scy" ] && [ -x "$work/runner/temp/setup-scy/bin/docker-credential-scy" ]; }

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
missing_msg="::error::version is required: set it to an exact version such as 0.0.50 (recommended for credentialed CI) or to 'latest'"
malformed_msg="::error::version must be an exact version such as 0.0.50 or 0.0.50-rc.1 (recommended for credentialed CI), or 'latest'"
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
if grep -n '\${{' "$here/action.yml" | grep -vE '^[0-9]+:        (SETUP_SCY_[A-Z]+: \$\{\{ inputs\.[a-z]+ \}\}|SETUP_SCY_ORG_ID: \$\{\{ inputs\.org-id \}\})$' | grep -q .; then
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
platform_installed() { installed && grep -qF "# $1" "$work/runner/temp/setup-scy/bin/docker-credential-scy"; }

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
