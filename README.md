# High-Throughput Inventory Reservation System

A production-ready API for managing inventory reservations during flash sales, designed to handle thousands of concurrent requests while guaranteeing no overselling.

## 🎯 Features

- **Zero Overselling**: Multiple concurrency control strategies ensure stock accuracy
- **Saga Pattern**: Payment flow with automatic compensating transactions on failure
- **Horizontal Scaling**: Run multiple API instances behind a load balancer
- **Idempotency**: Safe request retries with idempotency keys
- **Auto-Expiry**: Unconfirmed reservations automatically release stock after TTL
- **Observability**: Structured logs, Prometheus metrics, and OpenTelemetry traces
- **Load Testing**: Integrated k6 tests simulating flash sale traffic

## 🏗️ Architecture Overview

```
┌─────────────┐
│   Clients   │
│  (Flash     │
│   Sale)     │
└──────┬──────┘
       │
       ▼
┌─────────────┐
│    Nginx    │  Load Balancer
│  (Round     │
│   Robin)    │
└──────┬──────┘
       │
       ├──────┬──────┬──────┐
       ▼      ▼      ▼      ▼
    ┌────┐ ┌────┐ ┌────┐
    │API │ │API │ │API │  Multiple Instances
    │ 1  │ │ 2  │ │ 3  │
    └─┬──┘ └─┬──┘ └─┬──┘
      │      │      │
      ├──────┴──────┤
      ▼             ▼
 ┌──────────┐  ┌────────┐
 │PostgreSQL│  │ Redis  │
 │  (ACID)  │  │(Locks) │
 └──────────┘  └────────┘
```

### Components

1. **API Layer** (`internal/api`): HTTP handlers, routing, middleware
2. **Domain Layer** (`internal/domain`): Business models and types
3. **Repository Layer** (`internal/repository`): PostgreSQL and Redis clients
4. **Saga Coordinator** (`internal/saga`): Payment flow orchestration
5. **Instrumentation** (`internal/instrumentation`): Logging, metrics, tracing

## 🔐 Concurrency Control Strategies

The system supports three configurable locking strategies:

### 1. Pessimistic Locking (Default)
- Uses PostgreSQL `SELECT ... FOR UPDATE`
- Guarantees no conflicts by locking rows
- **Trade-off**: Serializes access, higher lock contention
- **Best for**: High-value items, strict accuracy requirements

```sql
SELECT * FROM items WHERE id = $1 FOR UPDATE;
UPDATE items SET available_stock = available_stock - $2 WHERE id = $1;
```

### 2. Optimistic Locking
- Uses version numbers to detect conflicts
- Allows concurrent reads, retries on conflicts
- **Trade-off**: More retries under high contention, better throughput
- **Best for**: Lower contention scenarios, read-heavy workloads

```sql
UPDATE items SET available_stock = available_stock - $1, version = version + 1
WHERE id = $2 AND version = $3;
```

### 3. Redis Distributed Locking
- Uses Redis `SET NX` to acquire distributed locks
- Serializes access across multiple API instances
- **Trade-off**: Network dependency, lock management overhead
- **Best for**: High-traffic items, guaranteed serialization

```
SETNX lock:item:{id} {lock_id} EX 10
... perform reservation ...
DEL lock:item:{id}
```

### Redis Pre-Reservation Layer

Optionally, use Redis as a fast pre-check before hitting the database:

```lua
-- Atomic decrement in Redis
local available = tonumber(redis.call("get", KEYS[1]))
if available >= quantity then
    redis.call("decrby", KEYS[1], quantity)
    return 1
end
return 0
```

**Benefits**:
- Sub-millisecond response for stock checks
- Reduces database load
- Acts as a high-speed filter

**Configuration**:
```bash
USE_REDIS_PRE_RESERVE=true
```

## 💳 Saga Pattern (Payment Flow)

The system implements a Saga pattern for the payment workflow:

```
Reserve → Payment → Confirm
   ↓        ↓         ↑
   └──── Fail ────→ Release (Compensate)
```

### Forward Steps:
1. **Reserve**: Hold stock with pending status and TTL
2. **Payment**: Attempt payment (simulated with configurable success rate)
3. **Confirm**: Mark reservation as confirmed, stock reduction is permanent

### Compensating Transaction:
- **Release**: On payment failure, return stock to available pool
- Automatic retry with exponential backoff (configurable)
- Durable state tracking in `saga_runs` table

### Example Flow:

```json
// Step 1: Reserve
POST /reserve
{
  "item_id": "item-001",
  "quantity": 5,
  "user_id": "user-123",
  "idempotency_key": "idem-abc"
}
→ { "reservation_id": "res-xyz", "status": "pending", "ttl_seconds": 300 }

// Step 2: Confirm (triggers saga)
POST /confirm
{
  "reservation_id": "res-xyz"
}
→ Saga: Payment → Success → Confirm
→ { "status": "confirmed" }

// OR if payment fails:
→ Saga: Payment → Fail → Compensate (Release)
→ Stock returned to pool
```

## 🚀 Quick Start

### Prerequisites
- Docker and Docker Compose
- (Optional) Go 1.21+ for local development

### 1. Start the System

```bash
# Clone the repository
cd "/Users/gustavo/Developer/High-Throughput Inventory Reservation System"

# Start all services (PostgreSQL, Redis, 3 API instances, Nginx)
docker-compose up --build

# Wait for services to be healthy
# API will be available at http://localhost:8080
# Metrics at http://localhost:9091, 9092, 9093
```

### 2. Verify Health

```bash
curl http://localhost:8080/healthz
# → {"status":"ok"}

curl http://localhost:8080/readyz
# → {"status":"ready"}
```

### 3. Test Reservation Flow

```bash
# Reserve stock
curl -X POST http://localhost:8080/reserve \
  -H "Content-Type: application/json" \
  -d '{
    "item_id": "item-003",
    "quantity": 2,
    "user_id": "user-001",
    "idempotency_key": "test-001"
  }'

# Response:
# {
#   "reservation_id": "abc-123",
#   "status": "pending",
#   "ttl_seconds": 300,
#   ...
# }

# Confirm reservation (triggers payment saga)
curl -X POST http://localhost:8080/confirm \
  -H "Content-Type: application/json" \
  -d '{
    "reservation_id": "abc-123"
  }'

# Check inventory
curl http://localhost:8080/inventory/item-003
```

### 4. Run Load Test

```bash
# Run flash sale simulation (100 concurrent users, 2 minutes)
chmod +x loadtest/run.sh
./loadtest/run.sh

# Or with custom parameters:
VUS=200 DURATION=3m ITEM_ID=item-003 ./loadtest/run.sh

# Results saved to ./loadtest/results/
```

## ⚙️ Configuration

All configuration via environment variables:

| Variable | Default | Description |
|----------|---------|-------------|
| `SERVER_PORT` | `8080` | API server port |
| `DATABASE_URL` | `postgres://...` | PostgreSQL connection string |
| `REDIS_URL` | `redis://localhost:6379/0` | Redis connection string |
| `LOCK_STRATEGY` | `pessimistic` | Lock strategy: `pessimistic`, `optimistic`, or `redis` |
| `USE_REDIS_PRE_RESERVE` | `true` | Enable Redis pre-reservation layer |
| `RESERVATION_TTL` | `5m` | Reservation expiry time |
| `EXPIRY_CHECK_INTERVAL` | `30s` | How often to check for expired reservations |
| `MAX_SAGA_RETRIES` | `3` | Maximum saga retry attempts |
| `SAGA_RETRY_DELAY` | `1s` | Initial retry delay (exponential backoff) |
| `PAYMENT_SUCCESS_RATE` | `0.8` | Simulated payment success rate (0.0-1.0) |
| `PAYMENT_TIMEOUT` | `10s` | Payment processing timeout |
| `ALLOW_PARTIAL_RESERVE` | `false` | Allow partial reservations if insufficient stock |
| `ENABLE_METRICS` | `true` | Enable Prometheus metrics |
| `ENABLE_TRACING` | `true` | Enable OpenTelemetry tracing |
| `LOG_LEVEL` | `info` | Log level: `debug`, `info`, `warn`, `error` |

### Example: Switch to Optimistic Locking

```yaml
# docker-compose.yml
api-1:
  environment:
    LOCK_STRATEGY: optimistic
```

## 📊 Observability

### Logs (Structured JSON)

```json
{
  "timestamp": "2024-01-20T12:00:00Z",
  "level": "info",
  "message": "Stock reserved (pessimistic)",
  "request_id": "req-abc-123",
  "reservation_id": "res-xyz-789",
  "item_id": "item-001",
  "quantity": 5,
  "user_id": "user-123"
}
```

### Metrics (Prometheus)

Available at `http://localhost:9091/metrics` (and 9092, 9093):

**Key Metrics**:
- `http_requests_total`: Total HTTP requests by method, endpoint, status
- `http_request_duration_seconds`: Request latency histogram
- `reservations_total`: Reservation attempts by status
- `reservations_expired_total`: Auto-expired reservations
- `db_operations_total`: Database operations by type and status
- `db_lock_wait_seconds`: Time waiting for database locks
- `redis_operations_total`: Redis operations
- `saga_executions_total`: Saga runs by final state
- `saga_retries_total`: Total saga retries
- `stock_oversell_attempts_total`: **Should be 0!**
- `current_available_stock`: Real-time available stock gauge
- `current_reserved_stock`: Real-time reserved stock gauge

### Traces (OpenTelemetry)

Distributed traces exported to stdout (configurable for Jaeger, Zipkin, etc.):

```
Span: HTTP POST /reserve
  ├─ Span: Redis pre-reserve
  └─ Span: PostgreSQL reserve_pessimistic
      ├─ Span: Check idempotency
      ├─ Span: SELECT FOR UPDATE
      └─ Span: INSERT reservation
```

## 🧪 Load Testing

The included k6 tests simulate realistic flash sale traffic:

### Test Scenario

1. **Ramp-up**: 10s to reach target VUs
2. **Sustain**: 2 minutes at full load
3. **Ramp-down**: 10s graceful shutdown

### User Behavior

- Reserve 1-3 units randomly
- 80% confirm (attempt payment), 20% abandon (release)
- Payment success rate: 80% (configurable)
- Retry on idempotency conflicts

### Sample Output

```
=== LOAD TEST RESULTS ===
{
  "Load Test Summary": {
    "Total Reservation Attempts": 12500,
    "Successful Reservations": 850,
    "Failed Reservations": 11650,
    "Success Rate": "6.80%",
    "Confirmed Reservations": 680,
    "Failed Confirmations": 170,
    "Oversell Incidents": 0,
    "Average Reservation Time (ms)": 45.23,
    "P95 HTTP Duration (ms)": 120.5
  }
}
```

**Interpretation**:
- High failure rate is **expected** - item has limited stock (100 units)
- **Zero oversells** confirms correctness
- Low latency despite contention proves high throughput

## 🛡️ Failure Modes & Edge Cases

| Scenario | Handling |
|----------|----------|
| **Duplicate requests** | Idempotency key returns same reservation |
| **Insufficient stock** | Returns 409 Conflict (or partial if configured) |
| **Payment failure** | Saga compensates: releases stock automatically |
| **Payment timeout** | Saga compensates with retry logic |
| **Reservation expiry** | Background worker releases stock every 30s |
| **Redis outage** | Falls back to database-only mode (degrades gracefully) |
| **Database deadlock** | Lock strategy prevents deadlocks; optimistic retries |
| **Clock skew** | TTL based on database timestamps (NOW()) |
| **Network partition** | Redis locks have TTL; saga retries with backoff |

## 🏭 Production Considerations

### Deadlock Avoidance

**Pessimistic Locking**:
- Always lock items in consistent order (by `item_id`)
- Use lock timeout: `SET lock_timeout = '5s'`
- Monitor `db_lock_wait_seconds` metric

**Optimistic Locking**:
- No locks, no deadlocks
- Monitor retry rate

### Scaling

**Horizontal Scaling**:
- Add more API instances in `docker-compose.yml`
- Nginx load balances across all instances
- Stateless design allows infinite scaling

**Database Scaling**:
- Read replicas for inventory queries
- Connection pooling (pgx pool)
- Consider partitioning by item category

**Redis Scaling**:
- Redis Cluster for high availability
- Separate Redis instances per item category

### Schema Migrations

```bash
# Create new migration
cat > migrations/002_add_priority.sql <<EOF
ALTER TABLE reservations ADD COLUMN priority INTEGER DEFAULT 0;
EOF

# Apply
./scripts/migrate.sh
```

**Safety**:
- Use `ADD COLUMN` with defaults (non-blocking)
- Avoid `ALTER TYPE` on high-traffic tables
- Test migrations on replica first

### Blue/Green Deployment

1. **Deploy new version** (green) alongside old (blue)
2. **Run migrations** (must be backward-compatible)
3. **Shift traffic** gradually via load balancer weights
4. **Monitor metrics** for anomalies
5. **Rollback** if needed (shift traffic back to blue)

## 📁 Project Structure

```
.
├── cmd/
│   └── server/           # Application entry point
├── internal/
│   ├── api/              # HTTP handlers, routing
│   ├── config/           # Configuration management
│   ├── domain/           # Business models
│   ├── instrumentation/  # Logging, metrics, tracing
│   ├── repository/       # PostgreSQL and Redis clients
│   └── saga/             # Saga coordinator, payment service
├── migrations/           # Database migrations
├── loadtest/             # k6 load testing
│   ├── script.js
│   ├── Dockerfile
│   └── run.sh
├── scripts/              # Utility scripts
│   └── migrate.sh
├── docker-compose.yml    # Orchestration
├── Dockerfile            # API service container
├── nginx.conf            # Load balancer config
├── openapi.yaml          # API specification
└── README.md
```

## 🔬 Trade-Off Analysis

### Pessimistic vs. Optimistic Locking

| Aspect | Pessimistic | Optimistic |
|--------|-------------|------------|
| **Concurrency** | Low (serialized) | High (parallel) |
| **Latency** | Higher (lock wait) | Lower (but retries) |
| **Throughput** | Limited by locks | Higher under low contention |
| **Retry Rate** | None | High under contention |
| **Correctness** | Guaranteed | Guaranteed (with retries) |
| **Use Case** | High-value items | High-traffic, low contention |

### Redis Pre-Reservation

**Pros**:
- ✅ Sub-millisecond response
- ✅ Reduces database load
- ✅ Fails fast on insufficient stock

**Cons**:
- ❌ Network dependency (Redis)
- ❌ Reconciliation complexity
- ❌ TTL management required

**Recommendation**: Enable for flash sales (bursty traffic), disable for steady traffic.

## 🧩 API Examples

### Reserve with Idempotency

```bash
# First request
curl -X POST http://localhost:8080/reserve \
  -H "Content-Type: application/json" \
  -d '{
    "item_id": "item-001",
    "quantity": 10,
    "user_id": "user-001",
    "idempotency_key": "my-unique-key-123"
  }'
# → 201 Created

# Retry (same key)
curl -X POST http://localhost:8080/reserve \
  -H "Content-Type: application/json" \
  -d '{
    "item_id": "item-001",
    "quantity": 10,
    "user_id": "user-001",
    "idempotency_key": "my-unique-key-123"
  }'
# → 201 Created (same reservation returned)
```

### Manual Release

```bash
curl -X POST http://localhost:8080/release \
  -H "Content-Type: application/json" \
  -d '{
    "reservation_id": "res-abc-123"
  }'
# → Stock returned to pool
```

## 🎓 Learning Resources

**Concurrency Control**:
- [PostgreSQL Locking](https://www.postgresql.org/docs/current/explicit-locking.html)
- [Optimistic Locking Patterns](https://en.wikipedia.org/wiki/Optimistic_concurrency_control)

**Saga Pattern**:
- [Microservices Patterns: Saga](https://microservices.io/patterns/data/saga.html)
- [Compensating Transactions](https://docs.microsoft.com/en-us/azure/architecture/patterns/compensating-transaction)

**Distributed Locking**:
- [Redis Redlock Algorithm](https://redis.io/docs/reference/patterns/distributed-locks/)

## 📝 License

MIT License - feel free to use for production or learning purposes.

## 🤝 Contributing

Suggestions and improvements welcome! Key areas:
- Event-driven saga with message broker (NATS/Kafka)
- Priority queues for VIP users
- Multi-item cart reservations
- Advanced load balancing strategies

---

**Built with ❤️ for high-throughput systems**
