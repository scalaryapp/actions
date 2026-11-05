#!/usr/bin/env bash
# The payloads are literal on purpose (SC2016), and pass/bad never fail (SC2015).
# shellcheck disable=SC2016,SC2015
# Self-test for the scy-bundle action's scripts. Runs them against a stub scy
# in a throwaway HOME: no network, no Scalary, no real credentials.
#
#   bash scy-bundle/test/selftest.sh
#
# PYTHON may name a Python 3.11+ interpreter (for tomllib); default python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
python="${PYTHON:-python3}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

pass() { echo "ok   $*"; }
bad() {
  echo "FAIL $*"
  failures=$((failures + 1))
}

# A stub scy that records its arguments, NUL-separated.
mkdir -p "$work/bin"
cat >"$work/bin/scy" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@" >"$SCY_STUB_ARGS"
STUB
chmod +x "$work/bin/scy"

# A git repository for bundle.sh's rev-parse.
git -C "$work" init -q repo
git -C "$work/repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
revision="$(git -C "$work/repo" rev-parse HEAD)"

configure() {
  env -i PATH="$PATH" HOME="$work/home" "$@" bash "$here/configure.sh"
}

bundle() {
  (cd "$work/repo" && env -i PATH="$work/bin:$PATH" HOME="$work/home" SCY_STUB_ARGS="$work/args" \
    SCY_APP="my-app" SCY_EXTRA_ARGS="$1" bash "$here/bundle.sh")
}

toml_get() {
  "$python" -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["scalary"]["remotes"]["ci"].get(sys.argv[2], "<absent>"), end="")' "$1" "$2"
}

# --- The config file holds the token exactly, and only its owner can read it.
token='tok$HOME`id`$(touch '"$work"'/pwned-token)"q\b'
rm -rf "${work:?}/home"
umask 022 # a runner's usual umask, under which a plain write is world-readable
configure SCALARY_AUTH_TYPE=token SCALARY_TOKEN="$token" SCALARY_HOST=scalary.com \
  SCALARY_ACCOUNT_ID=acct SCALARY_ORG_ID=org SCALARY_ORG_NAME='Org "Name"'
config="$work/home/.scalary/scalary-cli.toml"
mode="$(stat -c %a "$config")"
[ "$mode" = 600 ] && pass "config file mode is 0600" || bad "config file mode is $mode, want 600"
dmode="$(stat -c %a "$work/home/.scalary")"
[ "$dmode" = 700 ] && pass "config directory mode is 0700" || bad "config directory mode is $dmode, want 700"
[ "$(toml_get "$config" token)" = "$token" ] && pass "token written byte-for-byte" || bad "token was changed"
[ "$(toml_get "$config" org_name)" = 'Org "Name"' ] && pass "quoted org name stays one value" || bad "org name was changed"
[ ! -e "$work/pwned-token" ] && pass "token text never ran" || bad "token text ran as shell code"
[ -z "$(find "$work/home/.scalary" -name '.scalary-cli.toml.*')" ] && pass "no temporary file left" || bad "temporary file left behind"

# --- OIDC writes no token.
rm -rf "${work:?}/home"
configure SCALARY_AUTH_TYPE=oidc SCALARY_HOST=scalary.com SCALARY_ACCOUNT_ID=a SCALARY_ORG_ID=o SCALARY_ORG_NAME=n
[ "$(toml_get "$config" token)" = "<absent>" ] && pass "oidc config has no token" || bad "oidc config has a token"
"$python" -c 'import sys, tomllib; assert tomllib.load(open(sys.argv[1], "rb"))["scalary"]["remotes"]["ci"]["oidc_federation"]["provider"] == "github-actions"' "$config" &&
  pass "oidc config names github-actions" || bad "oidc config lacks oidc_federation"

# --- Refusals.
refuse() {
  local what="$1"
  shift
  rm -rf "${work:?}/home"
  if configure "$@" >/dev/null 2>&1; then bad "$what was accepted"; else pass "$what is refused"; fi
}
refuse "a token with auth-type oidc" SCALARY_AUTH_TYPE=oidc SCALARY_TOKEN=t SCALARY_HOST=h SCALARY_ACCOUNT_ID=a SCALARY_ORG_ID=o SCALARY_ORG_NAME=n
refuse "auth-type token without a token" SCALARY_AUTH_TYPE=token SCALARY_HOST=h SCALARY_ACCOUNT_ID=a SCALARY_ORG_ID=o SCALARY_ORG_NAME=n
refuse "an unknown auth-type" SCALARY_AUTH_TYPE=password SCALARY_HOST=h SCALARY_ACCOUNT_ID=a SCALARY_ORG_ID=o SCALARY_ORG_NAME=n
refuse "a line break that would add a TOML key" SCALARY_AUTH_TYPE=oidc SCALARY_HOST=$'h"\ntoken = "x' SCALARY_ACCOUNT_ID=a SCALARY_ORG_ID=o SCALARY_ORG_NAME=n

# --- An injection payload in extra-args reaches scy as inert arguments.
payload='--push-bundle=false --docker-registry-host "nscr.io/a b" $(touch '"$work"'/pwned-subst) ; touch '"$work"'/pwned-semi `touch '"$work"'/pwned-tick` '"'"'$HOME'"'"' *'
bundle "$payload"
mapfile -d '' got <"$work/args"
want=(bundle --app my-app --revision "$revision" --push-bundle=false --docker-registry-host "nscr.io/a b"
  '$(touch' "$work/pwned-subst)" ';' touch "$work/pwned-semi" '`touch' "$work/pwned-tick\`" '$HOME' '*')
if [ "${got[*]}" = "${want[*]}" ] && [ "${#got[@]}" = "${#want[@]}" ]; then
  pass "extra-args split into literal arguments"
else
  bad "extra-args split as [${got[*]}] (${#got[@]}), want [${want[*]}] (${#want[@]})"
fi
if [ -z "$(find "$work" -maxdepth 1 -name 'pwned-*')" ]; then pass "extra-args payload never ran"; else bad "extra-args payload ran"; fi

bundle ""
mapfile -d '' got <"$work/args"
[ "${#got[@]}" = 5 ] && pass "empty extra-args adds no arguments" || bad "empty extra-args gave ${#got[@]} arguments"

if bundle '--app "unterminated' >/dev/null 2>&1; then bad "unmatched quote accepted"; else pass "unmatched quote is refused"; fi

# --- No input is expanded into run: text.
if grep -n '\${{ *inputs\.' "$here/action.yml" | grep -vE '^[0-9]+: +[A-Z_]+: \$\{\{ inputs\.[a-z-]+ \}\}$'; then
  bad "action.yml uses an input outside an env: mapping (lines above)"
else
  pass "action.yml uses inputs only in env: mappings"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
