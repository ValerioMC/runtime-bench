#!/usr/bin/env bash
# Sends 500 POST /api/orders to each of the 4 services in parallel.
# Exercises all discount tiers: none (< 5 items), 5% (5-9), 10% (>= 10).

set -euo pipefail

SERVICES=(
  "java-service    http://localhost:8081"
  "python-service  http://localhost:8082"
  "node-service    http://localhost:8083"
  "rust-service    http://localhost:8084"
)

PRODUCTS=("Laptop" "Mouse" "Keyboard" "Monitor" "Headset" "Webcam" "Docking Station" "USB Hub" "Cable" "Charger")
CUSTOMERS=("Alice Rossi" "Marco Bianchi" "Giulia Ferrari" "Luca Conti" "Sara Esposito" "Pietro Romano" "Elena Marino" "Giovanni Greco")
EMAILS=("alice@example.com" "marco@example.com" "giulia@example.com" "luca@example.com"
        "sara@example.com" "pietro@example.com" "elena@example.com" "giovanni@example.com")

TOTAL_REQUESTS=500

# Build a JSON order body. Cycles through three order sizes to hit all discount tiers.
# $1 = request index (1-based)
build_order() {
  local idx="$1"
  local customer_idx=$(( (idx - 1) % ${#CUSTOMERS[@]} ))
  local customer_name="${CUSTOMERS[$customer_idx]}"
  local customer_email="${EMAILS[$customer_idx]}"

  local bucket=$(( (idx - 1) % 3 ))

  if [ "$bucket" -eq 0 ]; then
    local p1="${PRODUCTS[$(( idx % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 3) % ${#PRODUCTS[@]} ))]}"
    cat <<JSON
{
  "customerName": "$customer_name",
  "customerEmail": "$customer_email",
  "items": [
    {"productName": "$p1", "unitPrice": 49.99, "quantity": 2},
    {"productName": "$p2", "unitPrice": 19.99, "quantity": 1}
  ]
}
JSON
  elif [ "$bucket" -eq 1 ]; then
    local p1="${PRODUCTS[$(( (idx + 1) % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 4) % ${#PRODUCTS[@]} ))]}"
    local p3="${PRODUCTS[$(( (idx + 7) % ${#PRODUCTS[@]} ))]}"
    cat <<JSON
{
  "customerName": "$customer_name",
  "customerEmail": "$customer_email",
  "items": [
    {"productName": "$p1", "unitPrice": 999.99, "quantity": 2},
    {"productName": "$p2", "unitPrice": 29.99,  "quantity": 3},
    {"productName": "$p3", "unitPrice": 9.99,   "quantity": 2}
  ]
}
JSON
  else
    local p1="${PRODUCTS[$(( (idx + 2) % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 5) % ${#PRODUCTS[@]} ))]}"
    local p3="${PRODUCTS[$(( (idx + 8) % ${#PRODUCTS[@]} ))]}"
    local p4="${PRODUCTS[$(( (idx + 1) % ${#PRODUCTS[@]} ))]}"
    cat <<JSON
{
  "customerName": "$customer_name",
  "customerEmail": "$customer_email",
  "items": [
    {"productName": "$p1", "unitPrice": 1299.00, "quantity": 4},
    {"productName": "$p2", "unitPrice": 49.99,   "quantity": 3},
    {"productName": "$p3", "unitPrice": 24.99,   "quantity": 5},
    {"productName": "$p4", "unitPrice": 9.99,    "quantity": 2}
  ]
}
JSON
  fi
}

seed_service() {
  local svc_entry="$1"
  local svc_name
  local svc_url
  svc_name=$(echo "$svc_entry" | awk '{print $1}')
  svc_url=$(echo "$svc_entry" | awk '{print $2}')

  echo "==> Seeding $svc_name at $svc_url"

  if ! curl -sf "$svc_url/health" > /dev/null 2>&1; then
    echo "    WARNING: $svc_name not reachable at $svc_url/health — skipping"
    return 1
  fi

  local SUCCESS=0
  for i in $(seq 1 $TOTAL_REQUESTS); do
    BODY=$(build_order "$i")
    HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" \
      -X POST "$svc_url/api/orders" \
      -H "Content-Type: application/json" \
      -d "$BODY")

    if [ "$HTTP_STATUS" -ge 200 ] && [ "$HTTP_STATUS" -lt 300 ]; then
      SUCCESS=$((SUCCESS + 1))
    fi

    if [ $(( i % 100 )) -eq 0 ]; then
      echo "    [$svc_name] $i/$TOTAL_REQUESTS sent (${SUCCESS} ok)"
    fi
  done

  echo "    [$svc_name] Done: ${SUCCESS}/${TOTAL_REQUESTS} succeeded"
}

# Launch all services in parallel
PIDS=()
FAILED_SERVICES=()

for svc_entry in "${SERVICES[@]}"; do
  seed_service "$svc_entry" &
  PIDS+=($!)
done

# Wait for all background jobs and collect exit codes
for i in "${!PIDS[@]}"; do
  if ! wait "${PIDS[$i]}"; then
    FAILED_SERVICES+=("${SERVICES[$i]}")
  fi
done

echo ""
if [ ${#FAILED_SERVICES[@]} -gt 0 ]; then
  echo "WARNING: ${#FAILED_SERVICES[@]} service(s) had errors. Run 'make port-forward' and retry."
else
  echo "Seed complete: 500 orders seeded across all 4 services. Run 'make status' to check pod health."
fi
