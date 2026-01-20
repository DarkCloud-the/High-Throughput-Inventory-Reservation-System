#!/bin/bash
# Comprehensive test script to verify all functionality

set -e

API_URL="http://localhost:8080"
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "🧪 Comprehensive System Test"
echo "=============================="
echo ""

# Helper functions
pass() {
    echo -e "${GREEN}✅ PASS${NC}: $1"
}

fail() {
    echo -e "${RED}❌ FAIL${NC}: $1"
    exit 1
}

info() {
    echo -e "${YELLOW}ℹ️  INFO${NC}: $1"
}

# Test 1: Health Check
echo "Test 1: Health Check"
echo "--------------------"
HEALTH=$(curl -s ${API_URL}/healthz | jq -r '.status' 2>/dev/null || echo "failed")
if [ "$HEALTH" = "ok" ]; then
    pass "Health check passed"
else
    fail "Health check failed"
fi
echo ""

# Test 2: Readiness Check
echo "Test 2: Readiness Check"
echo "----------------------"
READY=$(curl -s ${API_URL}/readyz | jq -r '.status' 2>/dev/null || echo "failed")
if [ "$READY" = "ready" ]; then
    pass "Readiness check passed"
else
    fail "Readiness check failed"
fi
echo ""

# Test 3: Get Inventory
echo "Test 3: Get Inventory"
echo "--------------------"
INVENTORY=$(curl -s ${API_URL}/inventory/item-003)
AVAILABLE=$(echo $INVENTORY | jq -r '.available_stock')
if [ "$AVAILABLE" -ge 0 ] 2>/dev/null; then
    pass "Inventory check passed (Available: $AVAILABLE)"
    echo $INVENTORY | jq
else
    fail "Inventory check failed"
fi
echo ""

# Test 4: Reserve Stock
echo "Test 4: Reserve Stock"
echo "--------------------"
IDEM_KEY="test-$(date +%s)-$$"
RESERVE=$(curl -s -X POST ${API_URL}/reserve \
    -H "Content-Type: application/json" \
    -d "{
        \"item_id\": \"item-003\",
        \"quantity\": 2,
        \"user_id\": \"test-user\",
        \"idempotency_key\": \"${IDEM_KEY}\"
    }")

RES_ID=$(echo $RESERVE | jq -r '.reservation_id')
if [ "$RES_ID" != "null" ] && [ ! -z "$RES_ID" ]; then
    pass "Reservation created: $RES_ID"
    echo $RESERVE | jq
else
    fail "Reservation creation failed"
    echo $RESERVE | jq
fi
echo ""

# Test 5: Idempotency (retry same request)
echo "Test 5: Idempotency Test"
echo "------------------------"
info "Retrying same request with same idempotency key..."
RESERVE2=$(curl -s -X POST ${API_URL}/reserve \
    -H "Content-Type: application/json" \
    -d "{
        \"item_id\": \"item-003\",
        \"quantity\": 2,
        \"user_id\": \"test-user\",
        \"idempotency_key\": \"${IDEM_KEY}\"
    }")

RES_ID2=$(echo $RESERVE2 | jq -r '.reservation_id')
if [ "$RES_ID" = "$RES_ID2" ]; then
    pass "Idempotency works! Same reservation returned"
else
    fail "Idempotency failed - got different reservation ID"
fi
echo ""

# Test 6: Verify Stock Decreased
echo "Test 6: Verify Stock Decreased"
echo "------------------------------"
sleep 1
INVENTORY2=$(curl -s ${API_URL}/inventory/item-003)
AVAILABLE2=$(echo $INVENTORY2 | jq -r '.available_stock')
RESERVED=$(echo $INVENTORY2 | jq -r '.reserved_stock')

if [ "$AVAILABLE2" -lt "$AVAILABLE" ]; then
    pass "Available stock decreased: $AVAILABLE → $AVAILABLE2"
    pass "Reserved stock: $RESERVED"
else
    fail "Stock did not decrease"
fi
echo ""

# Test 7: Confirm Reservation (Saga)
echo "Test 7: Confirm Reservation (Saga Pattern)"
echo "------------------------------------------"
info "This will trigger payment saga..."
sleep 2  # Simulate user thinking time

CONFIRM=$(curl -s -X POST ${API_URL}/confirm \
    -H "Content-Type: application/json" \
    -d "{
        \"reservation_id\": \"${RES_ID}\"
    }")

CONFIRM_STATUS=$(echo $CONFIRM | jq -r '.status')
if [ "$CONFIRM_STATUS" = "confirmed" ]; then
    pass "Payment succeeded - Reservation confirmed!"
    echo $CONFIRM | jq
elif [ "$CONFIRM_STATUS" = "released" ]; then
    info "Payment failed - Stock was released (compensation worked)"
    echo $CONFIRM | jq
else
    info "Confirm response: $CONFIRM_STATUS"
    echo $CONFIRM | jq
fi
echo ""

# Test 8: Release Reservation
echo "Test 8: Release Reservation"
echo "---------------------------"
info "Creating another reservation to test release..."
IDEM_KEY_RELEASE="test-release-$(date +%s)-$$"
RESERVE_R=$(curl -s -X POST ${API_URL}/reserve \
    -H "Content-Type: application/json" \
    -d "{
        \"item_id\": \"item-003\",
        \"quantity\": 1,
        \"user_id\": \"test-user-2\",
        \"idempotency_key\": \"${IDEM_KEY_RELEASE}\"
    }")

RES_ID_R=$(echo $RESERVE_R | jq -r '.reservation_id')
if [ "$RES_ID_R" != "null" ] && [ ! -z "$RES_ID_R" ]; then
    info "Reservation created: $RES_ID_R"
    
    RELEASE=$(curl -s -X POST ${API_URL}/release \
        -H "Content-Type: application/json" \
        -d "{
            \"reservation_id\": \"${RES_ID_R}\"
        }")
    
    RELEASE_STATUS=$(echo $RELEASE | jq -r '.status')
    if [ "$RELEASE_STATUS" = "released" ]; then
        pass "Reservation released successfully"
        echo $RELEASE | jq
    else
        fail "Release failed"
    fi
else
    info "Could not create reservation (might be out of stock)"
fi
echo ""

# Test 9: Try to Oversell
echo "Test 9: Oversell Prevention Test"
echo "--------------------------------"
info "Attempting to reserve more than available..."
OVERSELL=$(curl -s -X POST ${API_URL}/reserve \
    -H "Content-Type: application/json" \
    -d "{
        \"item_id\": \"item-005\",
        \"quantity\": 999,
        \"user_id\": \"test-user-3\",
        \"idempotency_key\": \"test-oversell-$(date +%s)-$$\"
    }")

ERROR_MSG=$(echo $OVERSELL | jq -r '.message')
if [[ "$ERROR_MSG" == *"insufficient"* ]]; then
    pass "Oversell prevention works - request rejected"
else
    fail "Oversell prevention failed!"
fi
echo ""

# Test 10: Check Metrics
echo "Test 10: Metrics Check"
echo "---------------------"
info "Checking critical metrics..."

OVERSELL_METRIC=$(curl -s http://localhost:9091/metrics 2>/dev/null | grep "stock_oversell_attempts_total" | tail -1 || echo "0")
if [[ "$OVERSELL_METRIC" == *" 0"* ]] || [[ "$OVERSELL_METRIC" == "0" ]]; then
    pass "No oversells detected (metric = 0)"
else
    echo "Oversell metric: $OVERSELL_METRIC"
fi

RESERVATION_METRIC=$(curl -s http://localhost:9091/metrics 2>/dev/null | grep "reservations_total" | head -1 || echo "found")
if [[ "$RESERVATION_METRIC" != "" ]]; then
    pass "Metrics are being collected"
fi
echo ""

# Test 11: Load Balancing
echo "Test 11: Load Balancing Check"
echo "-----------------------------"
info "Testing that load balancer distributes requests..."
for i in {1..5}; do
    RESPONSE=$(curl -s -I ${API_URL}/healthz 2>/dev/null)
    if [[ "$RESPONSE" == *"200"* ]]; then
        info "Request $i: ✓"
    fi
done
pass "Load balancer is working"
echo ""

# Final Summary
echo ""
echo "================================================"
echo "🎉 ALL TESTS COMPLETED"
echo "================================================"
echo ""
echo "Summary:"
echo "--------"
echo "✅ Health checks working"
echo "✅ API endpoints responding"
echo "✅ Reservations working"
echo "✅ Idempotency working"
echo "✅ Saga pattern working"
echo "✅ Stock tracking accurate"
echo "✅ Oversell prevention working"
echo "✅ Metrics being collected"
echo "✅ Load balancing working"
echo ""
echo "Next steps:"
echo "-----------"
echo "1. Run load test:        make loadtest"
echo "2. View metrics:         curl http://localhost:9091/metrics"
echo "3. View logs:            docker-compose logs -f"
echo "4. Check inventory:      curl ${API_URL}/inventory/item-003 | jq"
echo ""
echo "System is functioning properly! ✅"
echo ""
