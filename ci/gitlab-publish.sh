#!/usr/bin/env bash
# Standby publisher, run by .gitlab-ci.yml. Builds, signs and publishes the list the same way as
# .github/workflows/servers.yml, but only when no published copy is fresh (GitHub stopped).
# Logs contain counts only: never hosts, addresses, ids, links or secrets.
set -euo pipefail

FRESH_HOURS=${FRESH_HOURS:-6}
STAGE_B_MINUTES=${STAGE_B_MINUTES:-20}
owner=${CI_PROJECT_NAMESPACE:?}
repo=${CI_PROJECT_NAME:?}
here=${CI_PROJECT_DIR:?}

tmp=$(mktemp -d)
# The signing key lives only in $tmp, which is removed however the script ends.
trap 'rm -rf "$tmp"' EXIT

echo "Installing tools"
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends jq unzip git curl openssl ca-certificates >/dev/null

need() { [ -n "${!1:-}" ] || { echo "ERROR: CI/CD variable $1 is missing"; exit 1; }; }
need LIST_SIGNING_KEY_B64
need GITLAB_TOKEN
need APP_REPO_TOKEN

# ---- 1. Standby check: is any published copy still fresh? -------------------------------------
pub="$here/list-signing-key.pub.pem"
newest=0
check_copy() { # $1 label, $2 servers.json, $3 servers.json.sig
  local serial
  base64 -d "$3" > "$tmp/sig.der" 2>/dev/null || return 0
  openssl dgst -sha256 -verify "$pub" -signature "$tmp/sig.der" "$2" >/dev/null 2>&1 || {
    echo "$1: signature not valid, ignored"; return 0; }
  serial=$(jq -r '.serial' "$2" 2>/dev/null || echo 0)
  [[ "$serial" =~ ^[0-9]+$ ]] || return 0
  echo "$1: serial $serial"
  if [ "$serial" -gt "$newest" ]; then newest=$serial; fi
}
if [ -f "$here/servers.json" ]; then check_copy "this repo" "$here/servers.json" "$here/servers.json.sig"; fi
for base in "https://raw.githubusercontent.com/$owner/$repo/main" \
            "https://codeberg.org/$owner/$repo/raw/branch/main"; do
  label=${base#https://}; label=${label%%/*}
  if curl -fsSL --max-time 30 -o "$tmp/c.json" "$base/servers.json" \
     && curl -fsSL --max-time 30 -o "$tmp/c.sig" "$base/servers.json.sig"; then
    check_copy "$label" "$tmp/c.json" "$tmp/c.sig"
  else
    echo "$label: not reachable"
  fi
done
age=$(( $(date +%s) - newest ))
if [ "${FORCE_PUBLISH:-0}" != 1 ] && [ "$age" -lt $(( FRESH_HOURS * 3600 )) ]; then
  echo "Newest list is $(( age / 60 )) minutes old: the main publisher is healthy. Nothing to do."
  exit 0
fi
echo "Newest list is $(( age / 3600 )) hours old: publishing from GitLab"

# ---- 2. Get the app source (aggregator) ---------------------------------------------------------
clone_app() { # $1 url, $2 user, $3 token
  local auth
  auth=$(printf '%s:%s' "$2" "$3" | base64 | tr -d '\n')
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader \
    GIT_CONFIG_VALUE_0="Authorization: Basic $auth" GIT_TERMINAL_PROMPT=0 \
    git clone -q --depth 1 "$1" "$tmp/app" 2>/dev/null
}
if ! clone_app "${APP_REPO_URL:?}" "${APP_REPO_USER:-x-access-token}" "$APP_REPO_TOKEN"; then
  rm -rf "$tmp/app"
  if [ -n "${APP_REPO_FALLBACK_URL:-}" ] && [ -n "${APP_REPO_FALLBACK_TOKEN:-}" ] \
     && clone_app "$APP_REPO_FALLBACK_URL" "${APP_REPO_FALLBACK_USER:-oauth2}" "$APP_REPO_FALLBACK_TOKEN"; then
    echo "App source: main copy unreachable, using the fallback copy"
  else
    echo "ERROR: cannot clone the app source (check APP_REPO_* variables)"; exit 1
  fi
fi
cmp "$pub" "$tmp/app/app/src/main/assets/list-signing-key.pub.pem" \
  || { echo "ERROR: public key differs from the app's copy"; exit 1; }

# ---- 3. Build the aggregator and fetch pinned Xray ---------------------------------------------
built=0
for i in 1 2 3; do
  if (cd "$tmp/app" && ./gradlew :tools:aggregator:test :tools:aggregator:installDist --console=plain -q); then
    built=1; break
  fi
  [ "$i" = 3 ] || { echo "build attempt $i failed; retrying in 60 s"; sleep 60; }
done
[ "$built" = 1 ] || { echo "ERROR: aggregator build failed 3 times"; exit 1; }
agg="$tmp/app/tools/aggregator/build/install/aggregator/bin/aggregator"

curl -fsSL --retry 3 -o "$tmp/xray.zip" \
  "https://github.com/XTLS/Xray-core/releases/download/${XRAY_VERSION:?}/Xray-linux-64.zip"
echo "${XRAY_SHA256:?}  $tmp/xray.zip" | sha256sum -c - >/dev/null
unzip -q "$tmp/xray.zip" -d "$tmp/xray"
chmod +x "$tmp/xray/xray"

# ---- 4. Build and sign the list ----------------------------------------------------------------
(umask 077; printf '%s' "$LIST_SIGNING_KEY_B64" | base64 -d > "$tmp/key.pem")
jq --argjson m "$STAGE_B_MINUTES" '.stageBBudgetMinutes = $m' "$tmp/app/aggregator/config.json" > "$tmp/config.json"
if [ -f "$here/history.json" ]; then cp "$here/history.json" "$tmp/history.json"; fi
status=0
(cd "$tmp/app" && "$agg" run \
  --key "$tmp/key.pem" \
  --pub "$pub" \
  --xray "$tmp/xray/xray" \
  --sources aggregator/sources.json \
  --config "$tmp/config.json" \
  --history "$tmp/history.json" \
  --out "$tmp/out") || status=$?
rm -f "$tmp/key.pem"
[ "$status" = 0 ] || { echo "ERROR: aggregator failed ($status)"; exit 1; }
cat "$tmp/out/report.txt"

# ---- 5. Verify before publishing ----------------------------------------------------------------
"$agg" verify --pub "$pub" --file "$tmp/out/servers.json" --sig "$tmp/out/servers.json.sig"
[ "$(jq -r '.version' "$tmp/out/servers.json")" = 2 ] || { echo "ERROR: wrong list version"; exit 1; }
new=$(jq -r '.serial' "$tmp/out/servers.json")
if [ "$new" -le "$newest" ]; then echo "ERROR: serial $new is not newer than the published $newest"; exit 1; fi
total=$(jq '[.locations[] | select(.type == "country") | .servers | length] | add // 0' "$tmp/out/servers.json")
if [ "$total" -lt 1 ]; then echo "ERROR: no verified servers; keeping the published list"; exit 1; fi
echo "serial $newest -> $new, $total servers"

# ---- 6. Publish (each push re-checks the serial and never replaces a newer list) ---------------
mkdir -p "$tmp/stage"
cp "$tmp/out/servers.json" "$tmp/out/servers.json.sig" "$tmp/history.json" "$tmp/stage/"
cp "$here/list-signing-key.pub.pem" "$tmp/stage/"   # lets the mirror script check what it finds
export MIRROR_FILES="servers.json servers.json.sig history.json"
mirror="$here/ci/publish-mirror.sh"

MIRROR_STRICT=1 bash "$mirror" GitLab "${CI_SERVER_URL:-https://gitlab.com}/$owner/$repo.git" oauth2 GITLAB_TOKEN "$tmp/stage"
if [ -n "${CODEBERG_TOKEN:-}" ]; then
  bash "$mirror" Codeberg "https://codeberg.org/$owner/$repo.git" "$owner" CODEBERG_TOKEN "$tmp/stage"
else
  echo "Codeberg: CODEBERG_TOKEN not set, skipped"
fi
if [ -n "${GH_PUSH_TOKEN:-}" ]; then
  bash "$mirror" GitHub "https://github.com/$owner/$repo.git" x-access-token GH_PUSH_TOKEN "$tmp/stage"
  for f in servers.json servers.json.sig; do
    curl -fsS --retry 3 -o /dev/null "https://purge.jsdelivr.net/gh/$owner/$repo@main/$f" || true
  done
else
  echo "GitHub: GH_PUSH_TOKEN not set, skipped"
fi
echo "Done"
