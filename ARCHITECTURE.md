# Architecture & Design Decisions

## Table of Contents
1. [Concurrency Control](#concurrency-control)
2. [Race Conditions & Prevention](#race-conditions--prevention)
3. [Saga Pattern Implementation](#saga-pattern-implementation)
4. [Idempotency](#idempotency)
5. [Failure Modes](#failure-modes)
6. [Performance Optimization](#performance-optimization)

---

## Concurrency Control

### Problem Statement
During a flash sale, thousands of users simultaneously attempt to reserve limited-stock items. Without proper concurrency control, multiple transactions could read the same `available_stock` value and all successfully reserve, leading to **overselling**.

### Solutions Implemented

#### 1. Pessimistic Locking (SELECT FOR UPDATE)

**How it works:**
```sql
BEGIN;
SELECT * FROM items WHERE id = $1 FOR UPDATE;  -- Acquires row lock
UPDATE items SET available_stock = available_stock - $2;
COMMIT;  -- Releases lock
```

**Guarantees:**
- ✅ Serializes all access to the row
- ✅ Impossible to oversell (ACID guarantees)
- ✅ No retry logic needed

**Trade-offs:**
- ❌ High contention: All requests queue for the same item
- ❌ Lock wait time increases linearly with request rate
- ❌ Potential for deadlocks if locking multiple items (mitigated by ordering)

**When to use:**
- High-value items where accuracy is critical
- Low-to-moderate concurrency
- When you need guaranteed sequential processing

---

#### 2. Optimistic Locking (Version-Based)

**How it works:**
```sql
-- Read current version
SELECT version, available_stock FROM items WHERE id = $1;

-- Attempt update with version check
UPDATE items 
SET available_stock = available_stock - $2, version = version + 1
WHERE id = $1 AND version = $3;

-- If RowsAffected == 0, version changed → retry
```

**Guarantees:**
- ✅ High concurrency (no locks during read)
- ✅ Impossible to oversell (atomic CAS operation)
- ✅ Better throughput under low-to-moderate contention

**Trade-offs:**
- ❌ Retry storms under extreme contention
- ❌ Higher CPU usage (retries)
- ❌ Need retry logic with exponential backoff

**When to use:**
- High traffic but not all on same item
- Read-heavy workloads
- When lock contention is a bottleneck

**Implementation Detail:**
```go
for attempt := 0; attempt < maxRetries; attempt++ {
    err := tryReserveOptimistic(ctx, itemID, quantity)
    if err == nil {
        return // Success
    }
    if err == "version conflict" {
        // Exponential backoff
        time.Sleep(50ms * 2^attempt)
        continue
    }
    return err // Other error
}
```

---

#### 3. Redis Distributed Locking (Redlock)

**How it works:**
```
1. SET lock:item:{id} {unique_lock_id} NX EX 10
2. If success: perform reservation
3. Lua script to release: DEL only if value matches
```

**Guarantees:**
- ✅ Distributed lock across multiple API instances
- ✅ Serialized access even in horizontally scaled setup
- ✅ TTL prevents stuck locks

**Trade-offs:**
- ❌ Network dependency (Redis failure = no reservations)
- ❌ Lock acquisition overhead (~1-2ms)
- ❌ Clock skew can cause issues (use Redis server time)

**When to use:**
- Multi-instance deployment
- Need cross-service coordination
- Redis is highly available (cluster mode)

**Failure handling:**
```go
acquired, err := redis.AcquireLock(itemID, lockID, 10*time.Second)
if err != nil {
    logger.Warn("Redis unavailable, falling back to DB lock")
    return pessimisticLock(itemID)
}
```

---

#### 4. Redis Pre-Reservation Layer

**How it works:**
```lua
-- Atomic decrement in Redis
local available = tonumber(redis.call("get", "stock:item:" .. KEYS[1]))
if available >= tonumber(ARGV[1]) then
    redis.call("decrby", "stock:item:" .. KEYS[1], ARGV[1])
    return 1
else
    return 0
end
```

**Benefits:**
- ✅ Sub-millisecond response time
- ✅ Fails fast if insufficient stock (reduces DB load)
- ✅ Acts as a filtering layer

**Architecture:**
```
Client → Redis (pre-check) → PostgreSQL (ACID commit)
              ↓ fail                        ↓ fail
          Reject fast              Rollback Redis counter
```

**Reconciliation:**
- Redis counter synced from DB periodically
- On DB commit failure, increment Redis counter back
- TTL on Redis keys prevents stale data

---

## Race Conditions & Prevention

### Race #1: Double Reservation
**Scenario:** Two requests read `available_stock = 10`, both reserve 10 units → oversell

**Prevention:**
- **Pessimistic:** Lock prevents concurrent reads
- **Optimistic:** Version check fails for one transaction
- **Redis Pre-reserve:** Atomic DECRBY operation

**Test:**
```bash
# Start 1000 concurrent requests for item with 100 stock
# Expected: Exactly 100 reserved, 900 failures, 0 oversells
```

---

### Race #2: Lost Update
**Scenario:** 
```
T1: Read stock = 100
T2: Read stock = 100
T1: Write stock = 90 (reserved 10)
T2: Write stock = 95 (reserved 5)  ← T1's update lost!
```

**Prevention:**
- **Pessimistic:** T2 waits for T1's lock
- **Optimistic:** T2's version check fails → retry
- **Never use:** `available_stock = {old_value - quantity}` without checks

---

### Race #3: Reservation Expiry During Confirmation
**Scenario:**
```
12:00:00 - Reserve with TTL=5min (expires at 12:05:00)
12:04:59 - Start confirmation
12:05:01 - Expiry worker releases stock
12:05:02 - Confirmation commits ← stock already released!
```

**Prevention:**
```sql
UPDATE reservations 
SET status = 'confirmed'
WHERE id = $1 AND status = 'pending';  -- Will fail if already expired

-- Expiry worker only processes 'pending' status
```

---

### Race #4: Idempotency Key Collision
**Scenario:** Multiple threads use same idempotency key

**Prevention:**
```sql
CREATE UNIQUE INDEX idx_reservations_idempotency_key 
ON reservations(idempotency_key);

-- Insert will fail if key exists, then fetch existing
```

**Flow:**
```go
1. Check Redis cache for idempotency result (fast path)
2. If miss, try DB insert
3. If unique constraint violation, fetch existing reservation
4. Cache result in Redis with TTL
```

---

## Saga Pattern Implementation

### Payment Flow State Machine

```
          ┌─────────────┐
          │    INIT     │
          └──────┬──────┘
                 │
                 ▼
      ┌──────────────────┐
      │ PAYMENT_PENDING  │
      └────┬─────────┬───┘
           │         │
      Success      Failure
           │         │
           ▼         ▼
   ┌──────────┐  ┌──────────┐
   │ PAYMENT_ │  │ PAYMENT_ │
   │ SUCCESS  │  │ FAILED   │
   └────┬─────┘  └────┬─────┘
        │             │
        ▼             ▼
   ┌──────────┐  ┌──────────┐
   │CONFIRMED │  │ RELEASED │
   └──────────┘  └──────────┘
```

### Compensation Logic

**Forward Transaction (Happy Path):**
```
1. Reserve stock (pending) → DB commit
2. Attempt payment → External API call
3. Confirm reservation → DB commit
```

**Compensating Transaction (Failure):**
```
1. Reserve stock (pending) → DB commit
2. Attempt payment → FAIL
3. Compensate: Release reservation → Returns stock to pool
```

**Durability:**
- Every saga state stored in `saga_runs` table
- On crash, can resume from last state
- Retries with exponential backoff

**Retry Strategy:**
```go
for attempt := 0; attempt <= maxRetries; attempt++ {
    err := executePayment()
    if err == nil {
        return confirmReservation()
    }
    
    if isRetryableError(err) {
        backoff := retryDelay * (2 ^ attempt)
        time.Sleep(backoff)
        continue
    }
    
    return compensate()  // Non-retryable error
}
return compensate()  // Max retries exceeded
```

---

## Idempotency

### Why It Matters
Networks are unreliable. Clients must be able to retry safely:
```
Client → [timeout] → Server (request succeeded)
Client → [retry]   → Server (must return same result)
```

### Implementation

**Layer 1: Application-level**
```go
// Check DB for existing reservation with this key
existingReservation := db.FindByIdempotencyKey(key)
if existingReservation != nil {
    return existingReservation  // Return cached result
}
```

**Layer 2: Database constraints**
```sql
CREATE UNIQUE INDEX ON reservations(idempotency_key);
-- Prevents duplicate entries at DB level
```

**Layer 3: Redis cache (optional fast path)**
```go
// Check Redis first (sub-ms)
cached := redis.Get("idempotency:" + key)
if cached != nil {
    return cached
}

// Fallback to DB
result := db.CreateReservation(...)
redis.Set("idempotency:" + key, result, TTL)
```

---

## Failure Modes

### Database Connection Loss

**Detection:**
```go
if err := pool.Ping(ctx); err != nil {
    logger.Error("DB ping failed")
    return http.StatusServiceUnavailable
}
```

**Mitigation:**
- Connection pooling with automatic reconnection
- Health check endpoint returns 503 if DB unavailable
- Kubernetes/orchestrator can restart pod

---

### Redis Failure

**Graceful Degradation:**
```go
_, err := redis.PreReserve(itemID, quantity)
if err != nil {
    logger.Warn("Redis unavailable, skipping pre-reserve")
    // Continue with DB-only flow
}
```

**Impact:**
- Pre-reservation layer disabled
- Distributed locking falls back to DB pessimistic locks
- Higher DB load, but still functional

---

### Payment Gateway Timeout

**Handling:**
```go
ctx, cancel := context.WithTimeout(ctx, paymentTimeout)
defer cancel()

err := paymentGateway.Process(ctx, amount)
if err == context.DeadlineExceeded {
    logger.Warn("Payment timed out, will retry")
    return retryOrCompensate()
}
```

**Saga ensures:**
- Timeout triggers compensation (release stock)
- Stock not permanently locked

---

### Clock Skew

**Problem:** TTL calculations depend on accurate time

**Solution:**
- Always use database server time: `expires_at = NOW() + interval`
- Never use application server time for critical calculations
- Expiry worker queries DB time

```sql
-- Good
INSERT INTO reservations (expires_at) VALUES (NOW() + INTERVAL '5 minutes');

-- Bad (if app server clock is wrong)
INSERT INTO reservations (expires_at) VALUES ($1);  -- app calculated
```

---

## Performance Optimization

### 1. Connection Pooling
```go
pool := pgxpool.New(ctx, url)
// Reuse connections across requests
// No overhead of TCP handshake per request
```

### 2. Prepared Statements (Implicit in pgx)
```go
// First call: Parse + execute
pool.Exec(ctx, query, args...)

// Subsequent calls: Execute only (cached plan)
pool.Exec(ctx, query, args...)
```

### 3. Redis Pre-Reservation
- Filters ~90% of requests before hitting DB
- Sub-millisecond response for insufficient stock

### 4. Indexing Strategy
```sql
-- Critical indexes
CREATE INDEX idx_items_available_stock ON items(available_stock);
CREATE INDEX idx_reservations_expires_at ON reservations(expires_at);
CREATE INDEX idx_reservations_status ON reservations(status);

-- Composite index for expiry worker
CREATE INDEX idx_reservations_status_expires 
ON reservations(status, expires_at) 
WHERE status = 'pending';
```

### 5. Batch Expiry Processing
```go
// Process up to 100 expired reservations per batch
SELECT id, item_id, quantity 
FROM reservations 
WHERE status = 'pending' AND expires_at < NOW()
LIMIT 100;
```

---

## Metrics for Monitoring

**Critical Metrics:**
- `stock_oversell_attempts_total`: **MUST BE 0**
- `db_lock_wait_seconds`: Indicates contention
- `reservation_duration`: End-to-end latency
- `saga_retries_total`: High → payment issues or contention

**Performance Metrics:**
- `http_req_duration`: P50, P95, P99
- `redis_operations_total`: Cache hit rate
- `db_operations_total`: Query volume by type

**Business Metrics:**
- `reservations_total{status="success"}`: Conversion funnel
- `reservations_expired_total`: Cart abandonment proxy
- `current_available_stock`: Real-time inventory

---

## Testing Strategy

### Unit Tests
- Repository layer: Mock DB, test SQL logic
- Saga coordinator: Mock payment gateway, test compensation

### Integration Tests
- Full flow: Reserve → Confirm → Check stock
- Idempotency: Same key → same result
- Expiry: Wait for TTL → verify stock released

### Load Tests
- Simulate flash sale: 1000 users, 100 stock
- Verify: 0 oversells, predictable failure rate
- Measure: P95 latency, throughput

### Chaos Tests (future)
- Kill random API instance mid-request
- Disconnect Redis during reservation
- Slow down DB with `pg_sleep`

---

**This design ensures correctness under extreme concurrency while maintaining high throughput and operational visibility.**
