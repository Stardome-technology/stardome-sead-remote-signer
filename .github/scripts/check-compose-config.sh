#!/usr/bin/env bash
# Validates docker-compose.remote.yml against an env file, without starting
# anything. Adapted from the stardome-sead sibling script (same structure:
# scrubbed `compose` wrapper, per-target checks, jq exposure guard, self-test
# overlays, PASS/FAIL counters), narrowed to the single remote-signer target.
#
# Usage: .github/scripts/check-compose-config.sh [env-file]
#
# The env file defaults to `.env` in the repository root; CI copies
# `.env.example` there first. The script never writes to the env file: each
# "unset" case runs against a temporary copy with one variable removed.
#
# Checks, for docker-compose.remote.yml:
#   1. `config --quiet` exits 0 with the env file as is;
#   2. the resolved config has the top-level `name: stardome-sead-remote-signer`;
#   3. `config --images` lists every image as `<image>:<tag>@sha256:<digest>`,
#      so nothing runs an image by a tag alone (the all-zero placeholder
#      digest in .env.example matches the format; real pinning is task 5.2);
#   4. with each required variable removed, `config --quiet` exits non-zero and
#      its output names the variable (BEARER_TOKEN_FILE is optional — the
#      compose keeps it commented out — so it is not required here).
#
# The exposure guard, on the resolved config (mesh-only, stricter than the
# stardome-sead allow-list):
#   - NO published ports anywhere;
#   - no published port binds a 127.* host_ip (belt-and-braces);
#   - the `sead-network` network is `external: true` and named `sead-network`;
#   - the `signer` service is on `sead-network` alone.
# SIGNER_LISTEN_HOST=0.0.0.0 inside the service environment is INTENTIONAL
# (bind inside the container; the mesh provides reachability) — not flagged.
# Two self-tests then add an overlay that publishes one port, and one that
# binds a port to 127.0.0.1, and pass only if the guard rejects each of them.
set -u

cd "$(dirname "$0")/../.."
env_file="${1:-.env}"
if [ ! -f "$env_file" ]; then
  echo "env file not found: $env_file (copy .env.example to .env first)" >&2
  exit 2
fi

required="SIGNER_ORG_ID SIGNER_SIGNING_KEY_FILE SIGNER_SIGNING_PUB_FILE TLS_CA_FILE TLS_SERVER_CERT_FILE TLS_SERVER_KEY_FILE"
compose_file="docker-compose.remote.yml"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

# Runs `docker compose` with only the given env file, so variables exported in
# the caller's shell can't mask a missing one (the image-reference variables
# are scrubbed too, so the pin check reads the env file, not the shell).
compose() {
  local file="$1"; shift
  env -u COMPOSE_FILE -u COMPOSE_PROJECT_NAME -u COMPOSE_PROFILES \
    $(for v in $required IMAGE_REGISTRY SIGNER_IMAGE_TAG SIGNER_IMAGE_DIGEST; do printf -- '-u %s ' "$v"; done) \
    docker compose --env-file "$file" "$@"
}

if compose "$env_file" -f "$compose_file" config --quiet >"$tmp/out" 2>&1; then
  pass "remote: config --quiet exits 0"
else
  fail "remote: config --quiet exits non-zero"; cat "$tmp/out"
fi

if compose "$env_file" -f "$compose_file" config >"$tmp/config.yaml" 2>"$tmp/out"; then
  if grep -qx 'name: stardome-sead-remote-signer' "$tmp/config.yaml"; then
    pass "remote: config shows name: stardome-sead-remote-signer"
  else
    fail "remote: config lacks name: stardome-sead-remote-signer"
  fi
else
  fail "remote: config exits non-zero"; cat "$tmp/out"
fi

if compose "$env_file" -f "$compose_file" config --images >"$tmp/images" 2>"$tmp/out"; then
  echo "remote: config --images lists:"
  sed 's/^/  /' "$tmp/images"
  unpinned="$(grep -Ev '^[^@[:space:]]+:[^@[:space:]]+@sha256:[0-9a-f]{64}$' "$tmp/images")"
  if [ ! -s "$tmp/images" ]; then
    fail "remote: config --images lists no image"
  elif [ -n "$unpinned" ]; then
    fail "remote: images without a tag and an @sha256: digest: $(printf '%s' "$unpinned" | tr '\n' ' ')"
  else
    pass "remote: every image is pinned as <tag>@sha256:<digest>"
  fi
else
  fail "remote: config --images exits non-zero"; cat "$tmp/out"
fi

for var in $required; do
  grep -v "^${var}=" "$env_file" >"$tmp/env.unset"
  compose "$tmp/env.unset" -f "$compose_file" config --quiet >"$tmp/out" 2>&1
  status=$?
  if [ "$status" -ne 0 ] && grep -q "$var" "$tmp/out"; then
    pass "remote: with $var unset, exits $status naming it: $(tr '\n' ' ' <"$tmp/out")"
  else
    fail "remote: with $var unset, exits $status: $(tr '\n' ' ' <"$tmp/out")"
  fi
done

# Prints one "guard:" line per broken rule of the resolved config in $1, and
# fails when any rule is broken or jq can't read the config.
exposure_guard() {
  local config="$1" broken=0 msg
  if ! jq -r '
    def nets($s): (.services[$s].networks // {} | keys);
    ([.services | to_entries[] | .key as $svc | (.value.ports // [])[]
      | "\($svc):\(.published // "?")->\(.target // "?")"] | unique) as $published
    | (if ($published | length) > 0
       then "published ports found (\($published | join(", "))); the remote-signer compose is mesh-only and must publish no ports" else empty end),
      (.services | to_entries[] | .key as $svc | (.value.ports // [])[]
       | select((.host_ip // "") | startswith("127."))
       | "\($svc) binds \(.host_ip):\(.published) to the loopback interface"),
      (if .networks."sead-network".external != true then "network sead-network is not external: true" else empty end),
      (if .networks."sead-network".name != "sead-network" then "network sead-network is named \(.networks."sead-network".name), not sead-network" else empty end),
      (if nets("signer") != ["sead-network"] then "signer is on \(nets("signer") | join(", ")), not on sead-network alone" else empty end)
  ' "$config" >"$config.guard"; then
    echo "  guard: jq can't read $config"
    return 1
  fi
  while IFS= read -r msg; do
    [ -n "$msg" ] || continue
    echo "  guard: $msg"
    broken=$((broken + 1))
  done <"$config.guard"
  [ "$broken" -eq 0 ]
}

if compose "$env_file" -f "$compose_file" config --format json >"$tmp/remote.json" 2>"$tmp/out"; then
  if exposure_guard "$tmp/remote.json"; then
    pass "remote: exposure guard holds (no published ports, no loopback binds, sead-network external, signer on it alone)"
  else
    fail "remote: exposure guard broken (lines above)"
  fi
else
  fail "remote: config --format json exits non-zero"; cat "$tmp/out"
fi

# Self-tests: each overlay breaks one rule, and the guard must reject it.
cat >"$tmp/extra-port.yaml" <<'YAML'
services:
  signer:
    ports:
      - "8443:8443"
YAML
cat >"$tmp/loopback.yaml" <<'YAML'
services:
  signer:
    ports:
      - "127.0.0.1:8443:8443"
YAML
for test in "extra-port:must publish no ports" "loopback:to the loopback interface"; do
  name="${test%%:*}" expect="${test#*:}"
  echo "self-test $name: the guard must reject this config:"
  if ! compose "$env_file" -f "$compose_file" -f "$tmp/$name.yaml" config --format json >"$tmp/$name.json" 2>"$tmp/out"; then
    fail "self-test $name: config --format json exits non-zero"; cat "$tmp/out"
  elif exposure_guard "$tmp/$name.json" >"$tmp/$name.out"; then
    cat "$tmp/$name.out"
    fail "self-test $name: the guard accepts a config it must reject"
  elif ! grep -q "$expect" "$tmp/$name.out"; then
    cat "$tmp/$name.out"
    fail "self-test $name: the guard rejects it, but not with \"$expect\""
  else
    cat "$tmp/$name.out"
    pass "self-test $name: the guard rejects it"
  fi
done

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
