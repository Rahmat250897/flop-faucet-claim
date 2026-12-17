#!/usr/bin/env bash
# Flop testnet agent faucet claim loop.
# POSTs a pre-signed claim payload in bursts of 10, sleeping 10s between
# bursts, until the grant lands or the loop budget runs out.
# The payload is signed for one address + nonce; replaying it can only
# ever fund that address. No seed/private key involved.
set -u

ENDPOINT="https://faucet.flop.network/v1/testnet/agent-claims"
ADDRESS="5GBND1qWJ89aRsnxugVyFwB2oJtZDbNNHETqRMehp8uH1KHn"
LOOP_MINUTES="${LOOP_MINUTES:-55}"
DEADLINE=$(( $(date +%s) + LOOP_MINUTES * 60 ))
PAYLOAD="$(cat payload.json)"

balance() {
  curl -s --max-time 15 "https://testnet.flopscan.io/api/accounts/$ADDRESS" \
    | grep -o '"balance":"[0-9]*"' | grep -o '[0-9]*' | head -1
}

# Stop once whole-FLOP balance reaches TARGET_FLOP (default 1 = first grant;
# set 10 for the refill claim, where the wallet already holds >0).
TARGET_FLOP="${TARGET_FLOP:-1}"
whole() { local b="$1"; if [ "${#b}" -le 18 ]; then echo 0; else echo "${b:0:${#b}-18}"; fi; }
funded() { [ -n "${1:-}" ] && [ "$(whole "$1")" -ge "$TARGET_FLOP" ]; }

BAL="$(balance)"
echo "$(date -u +%FT%TZ) start balance=${BAL:-unknown} target=${TARGET_FLOP} FLOP"
if funded "${BAL:-}"; then
  echo "Already funded ($BAL). Nothing to do."
  exit 0
fi

shot=0
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  for i in $(seq 1 10); do
    shot=$((shot + 1))
    RESP="$(curl -s --max-time 15 -w $'\n%{http_code}' -X POST "$ENDPOINT" \
      -H 'Content-Type: application/json' -d "$PAYLOAD")"
    CODE="$(printf '%s' "$RESP" | tail -1)"
    BODY="$(printf '%s' "$RESP" | sed '$d')"
    echo "$(date -u +%FT%TZ) shot=$shot http=$CODE body=$(printf '%s' "$BODY" | head -c 300)"
    if [ "$CODE" = "200" ] || [ "$CODE" = "202" ]; then
      echo "GRANT/ASYNC RESPONSE: $BODY"
      RECEIPT="$(printf '%s' "$BODY" | grep -o '"receipt":"[^"]*"' | head -1 | cut -d'"' -f4)"
      if [ -n "$RECEIPT" ]; then
        for p in $(seq 1 30); do
          sleep 10
          ST="$(curl -s --max-time 15 -H "Authorization: Bearer $RECEIPT" "https://faucet.flop.network/v1/testnet/agent-claims/status")"
          echo "$(date -u +%FT%TZ) status poll=$p body=$(printf '%s' "$ST" | head -c 300)"
          BAL="$(balance)"; if funded "${BAL:-}"; then echo "Funded: balance=$BAL"; exit 0; fi
          case "$ST" in *granted*|*completed*|*paid*) sleep 5; echo "balance after: $(balance)"; exit 0;; esac
          case "$ST" in *failed*|*rejected*|*low_balance*) break;; esac
        done
      else
        sleep 5
        BAL="$(balance)"; echo "balance after: ${BAL:-unknown}"
        if funded "${BAL:-}"; then exit 0; fi
      fi
    fi
    if [ "$CODE" = "429" ]; then
      # Cooldown: body carries retryAfter/clear time. Sleep a bounded chunk.
      echo "429 cooldown, sleeping 120s"
      sleep 120
      break
    fi
    if [ "$CODE" = "403" ] || [ "$CODE" = "503" ]; then
      # 403 may be Cloudflare 1015 edge limit; 503 is faucet queue-full.
      # Short pause inside the burst, keep going.
      sleep 2
    fi
  done
  # Balance re-check once per burst in case a grant landed silently.
  BAL="$(balance)"
  if funded "${BAL:-}"; then
    echo "Funded mid-loop: balance=$BAL after $shot shots"
    exit 0
  fi
  sleep 10
done

echo "$(date -u +%FT%TZ) loop budget exhausted after $shot shots, balance=$(balance)"
exit 0
