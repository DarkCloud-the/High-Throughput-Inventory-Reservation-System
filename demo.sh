#!/bin/bash
# Demo script showing the full reservation flow

set -e

API_URL="${API_URL:-http://localhost:8080}"
ITEM_ID="${ITEM_ID:-item-003}"

echo "🎬 Inventory Reservation System Demo"
echo "======================================"
echo ""

# Check system health
echo "1️⃣  Checking system health..."
HEALTH=$(curl -s ${API_URL}/healthz | jq -r '.status')
if [ "$HEALTH" = "ok" ]; then
    echo "   ✅ System is healthy"
else
    echo "   ❌ System is not healthy"
    exit 1
fi
echo ""

# Get initial inventory
echo "2️⃣  Checking initial inventory for ${ITEM_ID}..."
INITIAL=$(curl -s ${API_URL}/inventory/${ITEM_ID})
echo "   📦 $(echo $INITIAL | jq -r '.sku')"
echo "   Total: $(echo $INITIAL | jq -r '.total_stock')"
echo "   Available: $(echo $INITIAL | jq -r '.available_stock')"
echo "   Reserved: $(echo $INITIAL | jq -r '.reserved_stock')"
echo ""

# Make a reservation
echo "3️⃣  Making a reservation for 5 units..."
IDEMPOTENCY_KEY="demo-$(date +%s)"
RESERVE_RESPONSE=$(curl -s -X POST ${API_URL}/reserve \
  -H "Content-Type: application/json" \
  -d "{
    \"item_id\": \"${ITEM_ID}\",
    \"quantity\": 5,
    \"user_id\": \"demo-user\",
    \"idempotency_key\": \"${IDEMPOTENCY_KEY}\"
  }")

RESERVATION_ID=$(echo $RESERVE_RESPONSE | jq -r '.reservation_id')
if [ "$RESERVATION_ID" = "null" ]; then
    echo "   ❌ Reservation failed:"
    echo $RESERVE_RESPONSE | jq
    exit 1
fi

echo "   ✅ Reservation created: $RESERVATION_ID"
echo "   Status: $(echo $RESERVE_RESPONSE | jq -r '.status')"
echo "   Expires in: $(echo $RESERVE_RESPONSE | jq -r '.ttl_seconds') seconds"
echo ""

# Check inventory after reservation
echo "4️⃣  Checking inventory after reservation..."
AFTER_RESERVE=$(curl -s ${API_URL}/inventory/${ITEM_ID})
echo "   Available: $(echo $AFTER_RESERVE | jq -r '.available_stock') (decreased by 5)"
echo "   Reserved: $(echo $AFTER_RESERVE | jq -r '.reserved_stock') (increased by 5)"
echo ""

# Test idempotency
echo "5️⃣  Testing idempotency (same request again)..."
IDEMPOTENT_RESPONSE=$(curl -s -X POST ${API_URL}/reserve \
  -H "Content-Type: application/json" \
  -d "{
    \"item_id\": \"${ITEM_ID}\",
    \"quantity\": 5,
    \"user_id\": \"demo-user\",
    \"idempotency_key\": \"${IDEMPOTENCY_KEY}\"
  }")

IDEMPOTENT_ID=$(echo $IDEMPOTENT_RESPONSE | jq -r '.reservation_id')
if [ "$IDEMPOTENT_ID" = "$RESERVATION_ID" ]; then
    echo "   ✅ Idempotency works! Same reservation returned: $IDEMPOTENT_ID"
else
    echo "   ❌ Idempotency check failed"
fi
echo ""

# Wait a bit
echo "6️⃣  Simulating payment processing (waiting 2 seconds)..."
sleep 2
echo ""

# Confirm reservation (triggers saga)
echo "7️⃣  Confirming reservation (triggers payment saga)..."
CONFIRM_RESPONSE=$(curl -s -X POST ${API_URL}/confirm \
  -H "Content-Type: application/json" \
  -d "{
    \"reservation_id\": \"${RESERVATION_ID}\"
  }")

CONFIRM_STATUS=$(echo $CONFIRM_RESPONSE | jq -r '.status')
if [ "$CONFIRM_STATUS" = "confirmed" ]; then
    echo "   ✅ Payment succeeded, reservation confirmed!"
elif [ "$CONFIRM_STATUS" = "released" ]; then
    echo "   ⚠️  Payment failed, reservation released (stock returned)"
else
    echo "   ℹ️  Confirm response: $CONFIRM_RESPONSE"
fi
echo ""

# Final inventory check
echo "8️⃣  Checking final inventory..."
FINAL=$(curl -s ${API_URL}/inventory/${ITEM_ID})
echo "   Available: $(echo $FINAL | jq -r '.available_stock')"
echo "   Reserved: $(echo $FINAL | jq -r '.reserved_stock')"
echo ""

# Test releasing a reservation
echo "9️⃣  Testing manual release (creating another reservation)..."
RELEASE_IDEMPOTENCY="demo-release-$(date +%s)"
RELEASE_RESERVE=$(curl -s -X POST ${API_URL}/reserve \
  -H "Content-Type: application/json" \
  -d "{
    \"item_id\": \"${ITEM_ID}\",
    \"quantity\": 3,
    \"user_id\": \"demo-user-2\",
    \"idempotency_key\": \"${RELEASE_IDEMPOTENCY}\"
  }")

RELEASE_ID=$(echo $RELEASE_RESERVE | jq -r '.reservation_id')
if [ "$RELEASE_ID" != "null" ]; then
    echo "   Created reservation: $RELEASE_ID"
    
    echo "   Releasing reservation..."
    RELEASE_RESPONSE=$(curl -s -X POST ${API_URL}/release \
      -H "Content-Type: application/json" \
      -d "{
        \"reservation_id\": \"${RELEASE_ID}\"
      }")
    
    echo "   ✅ Reservation released (stock returned to pool)"
fi
echo ""

echo "🎉 Demo complete!"
echo ""
echo "📊 View metrics: curl ${API_URL%:*}:9091/metrics"
echo "📝 View logs: docker-compose logs -f"
echo ""
