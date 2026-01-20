# Quick Reference

## 🚀 Getting Started (30 seconds)

```bash
cd "/Users/gustavo/Developer/High-Throughput Inventory Reservation System"

# Start everything
./start.sh

# Or manually
docker-compose up --build
```

**API Ready at:** http://localhost:8080

---

## 📝 Common Commands

```bash
# Start system
docker-compose up --build

# Stop system
docker-compose down

# View logs
docker-compose logs -f

# Run demo
./demo.sh

# Run load test
make loadtest

# Check inventory
curl http://localhost:8080/inventory/item-003 | jq

# Make a reservation
curl -X POST http://localhost:8080/reserve \
  -H "Content-Type: application/json" \
  -d '{
    "item_id": "item-003",
    "quantity": 1,
    "user_id": "test-user",
    "idempotency_key": "test-'$(date +%s)'"
  }' | jq
```

---

## 🔧 Configuration Changes

### Switch to Optimistic Locking
Edit `docker-compose.yml`:
```yaml
environment:
  LOCK_STRATEGY: optimistic  # was: pessimistic
```

### Increase Reservation TTL
```yaml
environment:
  RESERVATION_TTL: 10m  # was: 5m
```

### Adjust Payment Success Rate
```yaml
environment:
  PAYMENT_SUCCESS_RATE: "0.5"  # was: 0.8 (50% success)
```

### Add More API Instances
```yaml
# Copy api-1, api-2, api-3 block and add:
api-4:
  # ... same config
  ports:
    - "8084:8080"
    - "9094:9090"
```

Then update `nginx.conf`:
```nginx
upstream api_backend {
    server api-1:8080;
    server api-2:8080;
    server api-3:8080;
    server api-4:8080;  # Add this
}
```

---

## 📊 Monitoring

### View Metrics
```bash
# All metrics
curl http://localhost:9091/metrics

# Reservation metrics only
curl http://localhost:9091/metrics | grep reservation

# Stock metrics
curl http://localhost:9091/metrics | grep stock

# Saga metrics
curl http://localhost:9091/metrics | grep saga
```

### Key Metrics to Watch
```bash
# MUST BE ZERO (no overselling)
curl -s http://localhost:9091/metrics | grep stock_oversell_attempts_total

# Reservation success rate
curl -s http://localhost:9091/metrics | grep reservations_total

# Lock contention
curl -s http://localhost:9091/metrics | grep db_lock_wait_seconds
```

---

## 🧪 Testing Scenarios

### Test Idempotency
```bash
KEY="test-$(date +%s)"

# First request
curl -X POST http://localhost:8080/reserve \
  -d "{\"item_id\":\"item-003\",\"quantity\":1,\"user_id\":\"user1\",\"idempotency_key\":\"$KEY\"}"

# Retry (should return same reservation)
curl -X POST http://localhost:8080/reserve \
  -d "{\"item_id\":\"item-003\",\"quantity\":1,\"user_id\":\"user1\",\"idempotency_key\":\"$KEY\"}"
```

### Test Insufficient Stock
```bash
# Try to reserve more than available
curl -X POST http://localhost:8080/reserve \
  -d '{"item_id":"item-005","quantity":999,"user_id":"user1","idempotency_key":"'$(uuidgen)'"}'
# Should return 409 Conflict
```

### Test Saga Compensation
```bash
# Reserve
RES_ID=$(curl -s -X POST http://localhost:8080/reserve \
  -d '{"item_id":"item-003","quantity":1,"user_id":"user1","idempotency_key":"'$(uuidgen)'"}' \
  | jq -r '.reservation_id')

# Confirm (may fail payment, triggering compensation)
curl -X POST http://localhost:8080/confirm \
  -d "{\"reservation_id\":\"$RES_ID\"}"

# Check logs to see saga execution
docker-compose logs api-1 | grep -i saga
```

### Test Reservation Expiry
```bash
# Set short TTL
RESERVATION_TTL=10s docker-compose up -d

# Make reservation
curl -X POST http://localhost:8080/reserve ...

# Wait 15 seconds
sleep 15

# Check inventory (stock should be returned)
curl http://localhost:8080/inventory/item-003
```

---

## 🐛 Troubleshooting

### Services Won't Start
```bash
# Check if ports are in use
lsof -i :8080
lsof -i :5432
lsof -i :6379

# Clean everything
docker-compose down -v
docker system prune -f

# Restart
docker-compose up --build
```

### Database Connection Errors
```bash
# Check PostgreSQL health
docker-compose exec postgres pg_isready

# View PostgreSQL logs
docker-compose logs postgres

# Connect manually
docker-compose exec postgres psql -U postgres -d inventory
```

### Redis Connection Errors
```bash
# Check Redis health
docker-compose exec redis redis-cli ping

# View Redis logs
docker-compose logs redis
```

### Load Test Fails
```bash
# Ensure system is healthy first
curl http://localhost:8080/healthz

# Check nginx is routing
curl http://localhost:8080/healthz
curl http://localhost:8081/healthz
curl http://localhost:8082/healthz

# View load test output
docker-compose --profile loadtest logs loadtest
```

---

## 📁 File Reference

| Path | Purpose |
|------|---------|
| `cmd/server/main.go` | Application entry point |
| `internal/api/server.go` | HTTP handlers |
| `internal/repository/postgres.go` | Database layer (locking strategies) |
| `internal/repository/redis.go` | Redis layer (distributed locks) |
| `internal/saga/coordinator.go` | Saga pattern implementation |
| `internal/instrumentation/` | Logging, metrics, tracing |
| `migrations/001_initial_schema.sql` | Database schema |
| `docker-compose.yml` | Service orchestration |
| `loadtest/script.js` | k6 load test |
| `openapi.yaml` | API specification |
| `README.md` | Full documentation |
| `ARCHITECTURE.md` | Design decisions |

---

## 🎯 Performance Tuning

### For Higher Throughput
1. Increase API instances (add api-4, api-5, etc.)
2. Enable Redis pre-reservation: `USE_REDIS_PRE_RESERVE=true`
3. Use optimistic locking: `LOCK_STRATEGY=optimistic`
4. Increase database connections in pgxpool config

### For Lower Latency
1. Use pessimistic locking (serialized but predictable)
2. Reduce reservation TTL to free stock faster
3. Increase expiry check frequency

### For High Accuracy
1. Use pessimistic locking: `LOCK_STRATEGY=pessimistic`
2. Disable partial reservations: `ALLOW_PARTIAL_RESERVE=false`
3. Monitor `stock_oversell_attempts_total` (should be 0)

---

## 🔐 Security Considerations (Production)

```yaml
# Don't use in production:
POSTGRES_PASSWORD: postgres  # Use secrets management
DATABASE_URL: contains plain password  # Use IAM auth or vault

# Add in production:
- TLS/SSL for all connections
- Rate limiting middleware
- Authentication/authorization
- Input validation
- SQL injection prevention (already using parameterized queries ✅)
```

---

## 🌐 Alternative Deployments

### Kubernetes
The system can be deployed to Kubernetes with minimal changes:
- Each service becomes a Deployment
- Use StatefulSet for PostgreSQL
- Redis with PersistentVolumeClaim
- Nginx → Ingress controller

### Cloud Native
- **Database**: Amazon RDS, Google Cloud SQL, or Azure Database
- **Redis**: ElastiCache, MemoryStore, or Azure Cache
- **API**: ECS, Cloud Run, or App Service
- **Load Balancer**: ALB, Cloud Load Balancing, or Azure Load Balancer

---

## 📚 Learning Path

1. **Start Here**: Run `./start.sh` and `./demo.sh`
2. **Read**: `README.md` for overview
3. **Deep Dive**: `ARCHITECTURE.md` for design decisions
4. **Explore**: View `openapi.yaml` in Swagger Editor
5. **Test**: Run `make loadtest` and analyze metrics
6. **Modify**: Change `LOCK_STRATEGY` and compare results

---

**Ready to go!** 🚀

Start with: `./start.sh`
