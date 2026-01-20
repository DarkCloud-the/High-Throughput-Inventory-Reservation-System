#!/bin/bash
# Quick start script

set -e

echo "🚀 Starting High-Throughput Inventory Reservation System..."
echo ""

# Check prerequisites
if ! command -v docker &> /dev/null; then
    echo "❌ Docker is required but not installed."
    exit 1
fi

if ! command -v docker-compose &> /dev/null; then
    echo "❌ Docker Compose is required but not installed."
    exit 1
fi

# Start services
echo "📦 Starting services..."
docker-compose up --build -d

echo ""
echo "⏳ Waiting for services to be healthy..."
sleep 15

# Check health
echo ""
echo "🏥 Checking health..."
HEALTH=$(curl -s http://localhost:8080/healthz || echo "failed")

if [[ $HEALTH == *"ok"* ]]; then
    echo "✅ System is healthy!"
else
    echo "❌ Health check failed"
    docker-compose logs
    exit 1
fi

echo ""
echo "🎉 System is ready!"
echo ""
echo "📡 Endpoints:"
echo "  - API (load balanced): http://localhost:8080"
echo "  - API Instance 1:      http://localhost:8081"
echo "  - API Instance 2:      http://localhost:8082"
echo "  - API Instance 3:      http://localhost:8083"
echo "  - Metrics (Instance 1): http://localhost:9091/metrics"
echo ""
echo "📊 Try it out:"
echo "  curl http://localhost:8080/inventory/item-003"
echo ""
echo "🧪 Run load test:"
echo "  make loadtest"
echo ""
echo "📖 View logs:"
echo "  docker-compose logs -f"
echo ""
echo "🛑 Stop system:"
echo "  docker-compose down"
echo ""
