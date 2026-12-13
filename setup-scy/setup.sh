#!/usr/bin/env bash
# Installs a checksum-verified scy and signs this job in to Scalary as a workload identity.
#
# Every input arrives in the environment, never in this script's text, so no input can run as shell
# code. The identity is exported as SCALARY_ACCOUNT_ID, which scy reads to sign in.
set -euo pipefail

fail() {
  echo "::error::$*" >&2
  exit 1
}

# no_control refuses a value with control characters, which includes line breaks, so a value can't
# add lines to $GITHUB_ENV.
no_control() {
  local name="$1" value="$2"
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    fail "$name must not contain control characters or line breaks"
  fi
}

identity="${SETUP_SCY_IDENTITY:-}"
identity="${identity#"${identity%%[![:space:]]*}"}"
identity="${identity%"${identity##*[![:space:]]}"}"
if [ -z "$identity" ]; then
  # scy's own message for a job that names no identity.
  fail "Name the workload identity this job signs in as: the setup-scy step's \`identity\` input, or SCALARY_ACCOUNT_ID. The app's Source settings show it."
fi
no_control identity "$identity"
org_id="${SETUP_SCY_ORG_ID:-}"
no_control org-id "$org_id"
org_id="${org_id#"${org_id%%[![:space:]]*}"}"
org_id="${org_id%"${org_id##*[![:space:]]}"}"
if [ -z "$org_id" ]; then
  fail "Name the organization this job builds for: the setup-scy step's \`org-id\` input, or SCALARY_ORG_ID. The organization's Settings page shows it. Missing: SCALARY_ORG_ID."
fi
host="${SETUP_SCY_HOST:-scalary.com}"
no_control host "$host"
[ -n "${RUNNER_TEMP:-}" ] || fail "RUNNER_TEMP is not set: setup-scy runs only in GitHub Actions"

case "${RUNNER_OS:-}" in
  Linux) os=linux ext=tar.gz ;;
  macOS) os=darwin ext=zip ;;
  *) fail "setup-scy supports Linux and macOS runners, not ${RUNNER_OS:-an unknown OS}" ;;
esac
case "${RUNNER_ARCH:-}" in
  X64) arch=amd64 ;;
  ARM64) arch=arm64 ;;
  *) fail "setup-scy supports X64 and ARM64 runners, not ${RUNNER_ARCH:-an unknown architecture}" ;;
esac

# The scy release is a required, explicit choice: an exact version, or "latest". The input's name
# differs between setup-scy (version) and scy-bundle (scy-version), so messages name the one the
# caller set. Both checks run before anything is downloaded.
version_input="${SETUP_SCY_VERSION_INPUT:-version}"
version_choices="an exact version such as 0.0.50"
version="${SETUP_SCY_VERSION:-}"
[ -n "${version//[[:space:]]/}" ] ||
  fail "$version_input is required: set it to $version_choices (recommended for credentialed CI) or to 'latest'"
exact_version='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.(0|[1-9][0-9]*))?$'
if [ "$version" != latest ] && ! [[ "$version" =~ $exact_version ]]; then
  fail "$version_input must be $version_choices or 0.0.50-rc.1 (recommended for credentialed CI), or 'latest'"
fi

releases="${SETUP_SCY_TEST_RELEASES_URL:-https://scalary-binary-releases.s3.us-east-1.amazonaws.com/scy}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ "$version" = latest ]; then
  version="$(curl -fsSL --retry 3 "$releases/latest-version" | tr -d '\r\n[:space:]')" ||
    fail "couldn't resolve the latest scy release"
  [[ "$version" =~ $exact_version ]] || fail "the latest scy release pointer doesn't hold an exact version"
fi

# Every install is checked against the release's own SHA256SUMS. Objects under scy/<version>/ are
# write-once in the release bucket, so a published version's sums and archives can't be replaced.
archive="scy-$version-$os-$arch.$ext"
curl -fsSL --retry 3 "$releases/$version/scy-$version-SHA256SUMS" -o "$work/SHA256SUMS" ||
  fail "couldn't download the checksums for scy $version"
want="$(awk -v f="$archive" '$2 == f {print $1}' "$work/SHA256SUMS")"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || fail "no checksum for $archive"

curl -fsSL --retry 3 "$releases/$version/$archive" -o "$work/$archive" || fail "couldn't download $archive"
if command -v sha256sum >/dev/null; then
  got="$(sha256sum "$work/$archive" | awk '{print $1}')"
else
  got="$(shasum -a 256 "$work/$archive" | awk '{print $1}')"
fi
[ "$got" = "$want" ] || fail "$archive failed its checksum: got $got, want $want. Nothing was installed."

bin="$RUNNER_TEMP/setup-scy/bin"
mkdir -p "$bin"
if [ "$ext" = tar.gz ]; then
  tar -xzf "$work/$archive" -C "$bin" scy docker-credential-scy
else
  unzip -o -q "$work/$archive" scy docker-credential-scy -d "$bin"
fi
chmod 0755 "$bin/scy" "$bin/docker-credential-scy"

echo "$bin" >>"$GITHUB_PATH"
{
  echo "SCALARY_ACCOUNT_ID=$identity"
  echo "SCALARY_ORG_ID=$org_id"
  echo "SCALARY_HOST=$host"
} >>"$GITHUB_ENV"

# Point Docker at docker-credential-scy for this host's registry. This also proves the job can sign
# in: scy refuses here, with its own message, when the job lacks id-token: write.
SCALARY_ACCOUNT_ID="$identity" SCALARY_HOST="$host" PATH="$bin:$PATH" scy remote configure-docker
echo "Installed scy $version; this job signs in as $identity"
