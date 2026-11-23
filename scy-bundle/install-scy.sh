#!/usr/bin/env bash
# Installs scy and docker-credential-scy from the scy release bucket into
# /usr/local/bin, after checking the release tarball against the SHA256SUMS
# file published with it. Nothing is extracted or installed unless the
# tarball's sha256 matches its single entry in that file.
#
# SCY_VERSION: a release version, or "latest" (the default) for the version
# the bucket's latest-version pointer names.
set -euo pipefail

RELEASE_BASE="https://scalary-binary-releases.s3.us-east-1.amazonaws.com/scy"

VERSION="${SCY_VERSION:-latest}"
if [ "$VERSION" = "latest" ]; then
  VERSION="$(curl -fsSL "$RELEASE_BASE/latest-version" | tr -d '\r\n[:space:]')"
  if [ -z "$VERSION" ]; then
    echo "::error::latest-version endpoint returned empty version"
    exit 1
  fi
fi

TARBALL="scy-${VERSION}-linux-amd64.tar.gz"
SUMS="scy-${VERSION}-SHA256SUMS"
WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT

curl -fsSL "$RELEASE_BASE/${VERSION}/${TARBALL}" -o "$WORKDIR/$TARBALL"
curl -fsSL "$RELEASE_BASE/${VERSION}/${SUMS}" -o "$WORKDIR/$SUMS"

# Exactly one entry for the tarball, as sha256sum writes it.
EXPECTED="$(awk -v f="$TARBALL" '$2 == f || $2 == "*" f { print $1 }' "$WORKDIR/$SUMS")"
if ! [[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::no checksum for ${TARBALL} in ${SUMS}"
  exit 1
fi
ACTUAL="$(sha256sum "$WORKDIR/$TARBALL" | awk '{ print $1 }')"
if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "::error::checksum verification failed for ${TARBALL}: expected ${EXPECTED}, got ${ACTUAL}"
  exit 1
fi

tar -xzf "$WORKDIR/$TARBALL" -C "$WORKDIR"
sudo mkdir -p /usr/local/bin
install_bin() {
  local name="$1"
  local path=""
  if [ -f "$WORKDIR/$name" ]; then
    path="$WORKDIR/$name"
  else
    path=$(find "$WORKDIR" -name "$name" -type f -print -quit)
  fi
  if [ -z "$path" ] || [ ! -f "$path" ]; then
    echo "::error::Could not find ${name} in extracted archive"
    exit 1
  fi
  sudo install -m 0755 "$path" "/usr/local/bin/$name"
}
install_bin scy
install_bin docker-credential-scy
