#!/usr/bin/env bash
# CollisionProtocol external check (SIX-549). Read-only probes, public endpoints only.
# Runs from a GitHub Actions runner, never cogswell or haxxxk.
# Prints one JSON line per run. Exit 0 = PASS, 1 = FAIL.
# Env: CP_PREV_SOFT  comma list of soft flags seen on the previous run (from published status.json)
#      CP_FORCE_FAIL 1 adds failure forced_failure_test
#      CP_RUN_ID, CP_RUN_URL  copied into the output
set -u
HOST=${CP_HOST:-collisionprotocol.com}
POOLHOST=${CP_POOLHOST:-pool.collisionprotocol.com}
TIMEOUT=${CP_TIMEOUT:-10}
prev=${CP_PREV_SOFT:-}
ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
fails=()
soft=()

for p in 443 17403; do
  if ! timeout "$TIMEOUT" bash -c "echo | openssl s_client -connect $POOLHOST:$p -servername $POOLHOST -verify_return_error >/dev/null 2>&1"; then
    fails+=("tls_${p}_handshake")
  fi
done

site_code=$(curl -s -o /dev/null -m "$TIMEOUT" --retry 2 --retry-delay 2 -w '%{http_code}' "https://$HOST/") || true
[ -n "$site_code" ] || site_code=000
[ "$site_code" = "200" ] || fails+=("site_http_${site_code}")

pool=$(curl -s -m "$TIMEOUT" --retry 2 --retry-delay 2 "https://$HOST/api/pool" || true)
active=$(printf '%s' "$pool" | jq -r 'if (.pool.active_workers|type)=="number" then .pool.active_workers else empty end' 2>/dev/null)
dps=$(printf '%s' "$pool" | jq -r 'if (.pool.dps_per_second|type)=="number" then .pool.dps_per_second else empty end' 2>/dev/null)
if [ -z "$active" ] || [ -z "$dps" ]; then
  fails+=("pool_api_unhealthy"); active=null; dps=null
else
  jq -en "$active > 0" >/dev/null || soft+=("workers_zero")
  jq -en "$dps > 0" >/dev/null || soft+=("share_rate_zero")
fi

# Soft conditions (quiet worker reads 0 for up to 300s) become failures only
# when the same flag was also set on the previous run (CP_PREV_SOFT).
for s in "${soft[@]:-}"; do
  [ -z "$s" ] && continue
  case ",$prev," in *",$s,"*) fails+=("$s");; esac
done

wcount=$(curl -s -m "$TIMEOUT" --retry 2 --retry-delay 2 "https://$HOST/api/workers" | jq -r 'if (.count|type)=="number" then .count else empty end' 2>/dev/null)
[ -n "$wcount" ] || fails+=("workers_api_unhealthy")

[ "${CP_FORCE_FAIL:-0}" = 1 ] && fails+=("forced_failure_test")

status=PASS; [ ${#fails[@]} -gt 0 ] && status=FAIL
jq -nc --arg ts "$ts" --arg st "$status" --arg site "$site_code" \
  --argjson active "${active:-null}" --argjson dps "${dps:-null}" \
  --argjson wc "${wcount:-null}" \
  --arg f "$(IFS=,; echo "${fails[*]:-}")" --arg s "$(IFS=,; echo "${soft[*]:-}")" \
  --arg rid "${CP_RUN_ID:-}" --arg rurl "${CP_RUN_URL:-}" \
  '{ts:$ts,status:$st,site:$site,active_workers:$active,dps_per_second:$dps,workers_api_count:$wc,failures:($f|split(",")|map(select(length>0))),soft_state:($s|split(",")|map(select(length>0))),run_id:$rid,run_url:$rurl}'
[ "$status" = PASS ] && exit 0 || exit 1
