#!/usr/bin/env bash
# Writes scy's remote configuration for this job.
#
# Every value arrives in the environment, never in this script's text, so a
# value can't run as shell code and is written exactly as given: a token with
# "$" or a backtick in it stays intact. The file holds a credential, so it is
# written 0600 in a 0700 directory, like scy writes it itself.
set -euo pipefail

fail() {
  echo "::error::$*" >&2
  exit 1
}

# toml_string prints value as a TOML basic string. It refuses control
# characters, which includes newlines, so a value can't add TOML keys.
toml_string() {
  local name="$1" value="$2"
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    fail "$name must not contain control characters or line breaks"
  fi
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '"%s"' "$value"
}

case "${SCALARY_AUTH_TYPE:-}" in
  oidc)
    if [ -n "${SCALARY_TOKEN:-}" ]; then
      fail "a token was given, but auth-type is oidc (the default), which doesn't use it. To keep using the token, add 'auth-type: token' to this action's inputs. To use OIDC federation instead, remove the token input."
    fi
    ;;
  token)
    [ -n "${SCALARY_TOKEN:-}" ] || fail "token is required for auth-type: token"
    ;;
  *)
    fail 'auth-type must be "oidc" or "token"'
    ;;
esac

host="$(toml_string host "${SCALARY_HOST:-}")"
account_id="$(toml_string account-id "${SCALARY_ACCOUNT_ID:-}")"
org_id="$(toml_string org-id "${SCALARY_ORG_ID:-}")"
org_name="$(toml_string org-name "${SCALARY_ORG_NAME:-}")"
token=""
if [ "$SCALARY_AUTH_TYPE" = token ]; then
  token="$(toml_string token "$SCALARY_TOKEN")"
fi

umask 077
dir="$HOME/.scalary"
mkdir -p "$dir"
chmod 700 "$dir"
tmp="$(mktemp "$dir/.scalary-cli.toml.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
{
  printf '[scalary]\nactive_remote = "ci"\n[scalary.remotes.ci]\nname = "ci"\n'
  printf 'host = %s\naccount_id = %s\norg_id = %s\norg_name = %s\n' "$host" "$account_id" "$org_id" "$org_name"
  if [ -n "$token" ]; then
    printf 'token = %s\n' "$token"
  else
    printf '[scalary.remotes.ci.oidc_federation]\nprovider = "github-actions"\n'
  fi
} >"$tmp"
chmod 600 "$tmp"
mv -f "$tmp" "$dir/scalary-cli.toml"
