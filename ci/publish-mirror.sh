#!/usr/bin/env bash
# Copies the signed list to one mirror repo. Used by .github/workflows/servers.yml and .gitlab-ci.yml.
#
#   publish-mirror.sh NAME REPO_URL USER TOKEN_VAR SRC_DIR
#
#   NAME       label for the log, e.g. GitLab
#   REPO_URL   https clone URL WITHOUT credentials
#   USER       login name for the token (oauth2 for GitLab, the account name for Codeberg,
#              x-access-token for GitHub)
#   TOKEN_VAR  name of the environment variable that holds the token (the token itself never
#              appears on a command line, in a URL or in the log)
#   SRC_DIR    folder holding the new servers.json, servers.json.sig and friends
#
# Never replaces a newer or equal list: it reads the mirror's current serial first and pushes
# only a strictly newer one, with a normal (never forced) push. If another publisher pushed in
# between, the push is rejected and the check runs again.
#
# Exit code: always 0, with a clear warning when the mirror could not be updated, so one broken
# mirror never stops the main publish. Set MIRROR_STRICT=1 to exit 1 instead (used where this
# mirror is the main home of the list). MIRROR_FILES overrides the list of files copied (the
# GitLab standby copies only the list files, so it never reverts newer CI scripts elsewhere).
set -uo pipefail

name=$1 url=$2 user=$3 token_var=$4 src=$5
token=${!token_var:-}
strict=${MIRROR_STRICT:-0}

warn() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning::$*"; else echo "WARNING: $*"; fi
}
give_up() {
  warn "$name mirror NOT updated: $*. The other mirrors are not affected."
  if [ "$strict" = 1 ]; then exit 1; fi
  exit 0
}

[ -n "$token" ] || give_up "secret $token_var is not set"
case "$url" in *@*) give_up "REPO_URL must not contain credentials" ;; esac

new=$(jq -r '.serial' "$src/servers.json" 2>/dev/null)
[[ "$new" =~ ^[0-9]+$ ]] || give_up "cannot read the serial of the new list"

# Credentials go in an HTTP header passed through the environment (git 2.31+), not in the URL,
# so git error messages and the process list never contain the token.
auth=$(printf '%s:%s' "$user" "$token" | base64 | tr -d '\n')
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader
export GIT_CONFIG_VALUE_0="Authorization: Basic $auth"
export GIT_TERMINAL_PROMPT=0
unset auth

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
files=${MIRROR_FILES:-"servers.json servers.json.sig history.json list-signing-key.pub.pem README.md
.gitattributes .gitlab-ci.yml ci/publish-mirror.sh ci/gitlab-publish.sh"}

for attempt in 1 2 3; do
  rm -rf "$work/repo"
  # A brand-new empty repo has no main branch yet, so fall back to a plain clone.
  if ! git clone -q --depth 1 --branch main "$url" "$work/repo" 2>"$work/err" \
    && ! { rm -rf "$work/repo"; git clone -q --depth 1 "$url" "$work/repo" 2>"$work/err"; }; then
    give_up "clone failed ($(grep -m1 -i 'fatal' "$work/err" || tail -n 1 "$work/err"))"
  fi
  git -C "$work/repo" checkout -q -B main

  old=0
  if [ -f "$work/repo/servers.json" ]; then
    old=$(jq -r '.serial // 0' "$work/repo/servers.json" 2>/dev/null || echo 0)
    [[ "$old" =~ ^[0-9]+$ ]] || old=0
    # Only a correctly signed copy may hold the mirror back; a damaged or hand-edited file
    # with a huge serial must not block every later update.
    pub="$src/list-signing-key.pub.pem"
    if [ "$old" != 0 ] && [ -f "$pub" ] && command -v openssl >/dev/null; then
      if ! base64 -d "$work/repo/servers.json.sig" >"$work/sig.der" 2>/dev/null \
        || ! openssl dgst -sha256 -verify "$pub" -signature "$work/sig.der" \
             "$work/repo/servers.json" >/dev/null 2>&1; then
        echo "$name mirror holds a list with a bad signature (serial $old); replacing it"
        old=0
      fi
    fi
  fi
  if [ "$new" -le "$old" ]; then
    echo "$name mirror already has serial $old (this run made $new); leaving it as it is"
    exit 0
  fi

  for f in $files; do
    if [ -f "$src/$f" ]; then
      mkdir -p "$work/repo/$(dirname "$f")"
      cp "$src/$f" "$work/repo/$f"
    fi
  done
  git -C "$work/repo" add -A
  git -C "$work/repo" -c user.name="list-publisher" -c user.email="list-publisher@users.noreply.invalid" \
    commit -q -m "servers: serial $new"
  if git -C "$work/repo" push -q origin HEAD:main 2>"$work/err"; then
    echo "$name mirror updated: serial $old -> $new"
    exit 0
  fi
  echo "$name mirror: push attempt $attempt rejected ($(tail -n 1 "$work/err")); checking again"
  sleep 10
done
give_up "push rejected 3 times"
