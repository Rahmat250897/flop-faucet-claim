#!/usr/bin/env bash
# Gentle Flop refill claim: ONE async POST per attempt, 90s apart,
# max 20 attempts. Stop on grant, 429, or persistent 503 low_balance.
set -u
ENDPOINT="https://faucet.flop.network/v1/testnet/agent-claims"
STATUS="https://faucet.flop.network/v1/testnet/agent-claims/status"
ADDRESS="5GBND1qWJ89aRsnxugVyFwB2oJtZDbNNHETqRMehp8uH1KHn"
TARGET_FLOP="${TARGET_FLOP:-10}"
PAYLOAD="$(cat payload.json)"
balance() { curl -s --max-time 15 "https://testnet.flopscan.io/api/accounts/$ADDRESS" | grep -o '"balance":"[0-9]*"' | grep -o '[0-9]*' | head -1; }
whole() { local b="$1"; if [ "${#b}" -le 18 ]; then echo 0; else echo "${b:0:${#b}-18}"; fi; }
funded() { [ -n "${1:-}" ] && [ "$(whole "$1")" -ge "$TARGET_FLOP" ]; }
BAL="$(balance)"; echo "$(date -u +%FT%TZ) start balance=${BAL:-unknown} target=${TARGET_FLOP}"
if funded "${BAL:-}"; then echo "Already funded. Nothing to do."; exit 0; fi
low=0
for attempt in $(seq 1 20); do
  RESP="$(curl -s --max-time 20 -w $'\n%{http_code}' -X POST "$ENDPOINT" -H 'Content-Type: application/json' -d "$PAYLOAD")"
  CODE="$(printf '%s' "$RESP" | tail -1)"; BODY="$(printf '%s' "$RESP" | sed '$d')"
  echo "$(date -u +%FT%TZ) attempt=$attempt http=$CODE body=$(printf '%s' "$BODY" | head -c 400)"
  case "$CODE" in
    200|202)
      RECEIPT="$(printf '%s' "$BODY" | grep -o '"receipt":"[^"]*"' | head -1 | cut -d'"' -f4)"
      if [ -n "$RECEIPT" ]; then
        for p in $(seq 1 24); do
          sleep 15
          ST="$(curl -s --max-time 15 -H "Authorization: Bearer $RECEIPT" "$STATUS")"
          echo "$(date -u +%FT%TZ) status poll=$p body=$(printf '%s' "$ST" | head -c 400)"
          BAL="$(balance)"; if funded "${BAL:-}"; then echo "FUNDED balance=$BAL"; exit 0; fi
          case "$ST" in *granted*|*completed*|*paid*|*settled*) sleep 5; echo "GRANT balance=$(balance)"; exit 0;; esac
          case "$ST" in *failed*|*rejected*|*low_balance*|*error*) break 2;; esac
        done
      fi
      sleep 5; BAL="$(balance)"; echo "balance after: ${BAL:-unknown}"
      if funded "${BAL:-}"; then echo "FUNDED balance=$BAL"; exit 0; fi
      ;;
    429) echo "429 STOP body=$BODY"; exit 0;;
    503)
      case "$BODY" in *low_balance*) low=$((low+1)); echo "503 low_balance count=$low"; if [ "$low" -ge 3 ]; then echo "PERSISTENT low_balance STOP"; exit 0; fi;; esac
      ;;
  esac
  [ "$attempt" -lt 20 ] && sleep 90
done
echo "$(date -u +%FT%TZ) attempts exhausted balance=$(balance)"
