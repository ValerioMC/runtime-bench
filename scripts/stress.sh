#!/usr/bin/env bash
# Sustained concurrent load generator for all services.
# Sends POST /api/orders continuously for DURATION seconds with CONCURRENCY workers per service.
# Designed to produce visible CPU curves in Grafana.

set -euo pipefail

DURATION="${DURATION:-120}"      # seconds; override with: DURATION=300 make stress
CONCURRENCY="${CONCURRENCY:-8}"  # parallel workers per service

SERVICES=(
  "java-service    http://localhost:8081"
  "python-service  http://localhost:8082"
  "node-service    http://localhost:8083"
  "rust-service    http://localhost:8084"
)

PRODUCTS=("Laptop" "Mouse" "Keyboard" "Monitor" "Headset" "Webcam" "Docking Station" "USB Hub" "Cable" "Charger")
CUSTOMERS=("Alice Rossi" "Marco Bianchi" "Giulia Ferrari" "Luca Conti" "Sara Esposito" "Pietro Romano")
EMAILS=("alice@example.com" "marco@example.com" "giulia@example.com" "luca@example.com" "sara@example.com" "pietro@example.com")

build_order() {
  local idx="$1"
  local cidx=$(( idx % ${#CUSTOMERS[@]} ))
  local bucket=$(( idx % 3 ))

  if [ "$bucket" -eq 0 ]; then
    local p1="${PRODUCTS[$(( idx % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 3) % ${#PRODUCTS[@]} ))]}"
    printf '{"customerName":"%s","customerEmail":"%s","items":[{"productName":"%s","unitPrice":49.99,"quantity":2},{"productName":"%s","unitPrice":19.99,"quantity":1}]}' \
      "${CUSTOMERS[$cidx]}" "${EMAILS[$cidx]}" "$p1" "$p2"
  elif [ "$bucket" -eq 1 ]; then
    local p1="${PRODUCTS[$(( (idx + 1) % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 4) % ${#PRODUCTS[@]} ))]}"
    local p3="${PRODUCTS[$(( (idx + 7) % ${#PRODUCTS[@]} ))]}"
    printf '{"customerName":"%s","customerEmail":"%s","items":[{"productName":"%s","unitPrice":999.99,"quantity":2},{"productName":"%s","unitPrice":29.99,"quantity":3},{"productName":"%s","unitPrice":9.99,"quantity":2}]}' \
      "${CUSTOMERS[$cidx]}" "${EMAILS[$cidx]}" "$p1" "$p2" "$p3"
  else
    local p1="${PRODUCTS[$(( (idx + 2) % ${#PRODUCTS[@]} ))]}"
    local p2="${PRODUCTS[$(( (idx + 5) % ${#PRODUCTS[@]} ))]}"
    local p3="${PRODUCTS[$(( (idx + 8) % ${#PRODUCTS[@]} ))]}"
    local p4="${PRODUCTS[$(( (idx + 1) % ${#PRODUCTS[@]} ))]}"
    printf '{"customerName":"%s","customerEmail":"%s","items":[{"productName":"%s","unitPrice":1299.00,"quantity":4},{"productName":"%s","unitPrice":49.99,"quantity":3},{"productName":"%s","unitPrice":24.99,"quantity":5},{"productName":"%s","unitPrice":9.99,"quantity":2}]}' \
      "${CUSTOMERS[$cidx]}" "${EMAILS[$cidx]}" "$p1" "$p2" "$p3" "$p4"
  fi
}

# Single worker: loop sending requests until the deadline file disappears
worker() {
  local svc_url="$1"
  local stop_file="$2"
  local worker_id="$3"
  local count=0

  while [ -f "$stop_file" ]; do
    local body
    body=$(build_order "$count")
    curl -s -o /dev/null -X POST "$svc_url/api/orders" \
      -H "Content-Type: application/json" \
      -d "$body" || true
    count=$(( count + 1 ))
    worker_id=$worker_id  # suppress unused-var warning
  done
}

stress_service() {
  local svc_entry="$1"
  local svc_name
  local svc_url
  svc_name=$(echo "$svc_entry" | awk '{print $1}')
  svc_url=$(echo "$svc_entry" | awk '{print $2}')

  if ! curl -sf "$svc_url/health" > /dev/null 2>&1; then
    echo "  [skip] $svc_name not reachable — skipping"
    return
  fi

  local stop_file
  stop_file=$(mktemp)
  local pids=()

  for i in $(seq 1 "$CONCURRENCY"); do
    worker "$svc_url" "$stop_file" "$i" &
    pids+=($!)
  done

  echo "  [run]  $svc_name — $CONCURRENCY workers started"

  sleep "$DURATION"
  rm -f "$stop_file"

  for pid in "${pids[@]}"; do
    wait "$pid" 2>/dev/null || true
  done

  echo "  [done] $svc_name"
}

echo ""
echo "==> Stress test: ${DURATION}s × ${CONCURRENCY} workers/service"
echo "    Open Grafana at http://localhost:3000 to watch CPU and memory"
echo ""

ALL_PIDS=()

for svc_entry in "${SERVICES[@]}"; do
  stress_service "$svc_entry" &
  ALL_PIDS+=($!)
done

for pid in "${ALL_PIDS[@]}"; do
  wait "$pid" 2>/dev/null || true
done

echo ""
echo "==> Stress test complete. Check Grafana for sustained load curves."
echo ""
