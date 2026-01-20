# System Flow Diagrams

## 1. Full Reservation Flow (Pessimistic Locking + Saga)

```
┌─────────┐
│ Client  │
└────┬────┘
     │
     │ POST /reserve
     ▼
┌─────────────────────────────────────────┐
│         Nginx Load Balancer             │
│    (Round-robin to API instances)       │
└────┬────────────────────────────────────┘
     │
     ├──────┬──────┬──────┐
     ▼      ▼      ▼      ▼
  ┌─────┐┌─────┐┌─────┐
  │API-1││API-2││API-3│
  └──┬──┘└──┬──┘└──┬──┘
     │      │      │
     └──────┴──────┘
            │
     ┌──────┴──────┐
     │             │
     ▼             ▼
┌─────────┐   ┌─────────┐
│  Redis  │   │PostgreSQL│
│         │   │          │
│1. Check │   │2. BEGIN  │
│   cache │   │          │
│         │   │3. SELECT │
│2. Pre-  │   │   ... FOR│
│   reserve│   │   UPDATE │
│   (atomic)│   │          │
│         │   │4. Stock  │
│3. Cache │   │   check  │
│   result│   │          │
└─────────┘   │5. UPDATE │
              │   items  │
              │          │
              │6. INSERT │
              │   reserv.│
              │          │
              │7. COMMIT │
              └──────────┘
                    │
                    ▼
              ┌──────────┐
              │Response: │
              │{         │
              │ res_id,  │
              │ status,  │
              │ ttl      │
              │}         │
              └──────────┘

───────────────────────────────────

Client confirms:
     │
     │ POST /confirm
     ▼
┌──────────────────┐
│ Saga Coordinator │
└────┬─────────────┘
     │
     │1. Create saga_run
     ▼
┌────────────────────────┐
│  Saga State Machine    │
│                        │
│ INIT                   │
│   ↓                    │
│ PAYMENT_PENDING        │
│   ↓                    │
│ [Call Payment API]     │
│   ↓                    │
│  Success?              │
│   ├─ YES → CONFIRMED   │
│   └─ NO  → COMPENSATE  │
│              ↓         │
│           RELEASED     │
└────────────────────────┘
```

---

## 2. Concurrency Control Comparison

### A) Pessimistic Locking

```
Time  Thread-1              Thread-2
────────────────────────────────────
t0    BEGIN
t1    SELECT ... FOR UPDATE
t2    [Acquired lock]
t3                          BEGIN
t4                          SELECT ... FOR UPDATE
t5    UPDATE items          [Waiting for lock...]
t6    INSERT reservation    [Still waiting...]
t7    COMMIT                
t8    [Lock released]       [Acquired lock!]
t9                          UPDATE items
t10                         INSERT reservation
t11                         COMMIT

Result: Serialized, no conflicts ✅
```

### B) Optimistic Locking

```
Time  Thread-1              Thread-2
────────────────────────────────────
t0    BEGIN                 BEGIN
t1    SELECT (version=5)    SELECT (version=5)
t2    Check stock           Check stock
t3    UPDATE                UPDATE
      version=6             version=6
                            WHERE version=5
t4    ✅ Success            ❌ 0 rows affected
t5    COMMIT                ROLLBACK
t6                          [Retry]
t7                          SELECT (version=6)
t8                          UPDATE version=7
t9                          ✅ Success

Result: Parallel but retry needed
```

---

## 3. Saga Pattern Flow

### Happy Path (Payment Succeeds)

```
┌──────────┐
│ Reserve  │ ──────────────────┐
│  Stock   │  Inventory held   │
└─────┬────┘  (pending)        │
      │                        │
      ▼                        │
┌──────────┐                   │
│ Attempt  │                   │
│ Payment  │                   │
└─────┬────┘                   │
      │                        │
      │ ✅ Success             │
      ▼                        │
┌──────────┐                   │
│ Confirm  │ ──────────────────┘
│Reservation│  Stock permanently
└──────────┘  reduced
```

### Failure Path (Payment Fails)

```
┌──────────┐
│ Reserve  │ ──────────────────┐
│  Stock   │  Inventory held   │
└─────┬────┘  (pending)        │
      │                        │
      ▼                        │
┌──────────┐                   │
│ Attempt  │                   │
│ Payment  │                   │
└─────┬────┘                   │
      │                        │
      │ ❌ Failure             │
      ▼                        │
┌──────────┐                   │
│Compensate│ ──────────────────┘
│ (Release)│  Stock returned
└──────────┘  to pool
```

---

## 4. Race Condition Prevention

### Without Locking (BROKEN ❌)

```
Time  Thread-1         Thread-2         Stock
────────────────────────────────────────────
t0    Read: stock=10   
t1                     Read: stock=10
t2    Reserve 10
t3                     Reserve 10
t4    Write: stock=0
t5                     Write: stock=0   0 ❌
                                        
Expected: -10 (oversold!)
```

### With Pessimistic Lock (CORRECT ✅)

```
Time  Thread-1         Thread-2         Stock
────────────────────────────────────────────
t0    LOCK
t1    Read: stock=10   
t2    Reserve 10       [Waiting...]
t3    Write: stock=0   [Waiting...]
t4    UNLOCK           
t5                     LOCK
t6                     Read: stock=0
t7                     Reject (insufficient)
                                        0 ✅
Correct: No oversell
```

---

## 5. Idempotency Flow

```
Client                API                   Database
  │                    │                       │
  │ POST /reserve     │                       │
  │ key=ABC-123       │                       │
  ├──────────────────►│                       │
  │                   │ Check cache (Redis)   │
  │                   ├──────────────────────►│
  │                   │ Cache miss            │
  │                   │◄──────────────────────┤
  │                   │                       │
  │                   │ INSERT reservation    │
  │                   │ key=ABC-123           │
  │                   ├──────────────────────►│
  │                   │ Success, id=XYZ-789   │
  │                   │◄──────────────────────┤
  │ 201 Created      │                       │
  │ {id: XYZ-789}    │ Cache result          │
  │◄─────────────────┤──────────────────────►│
  │                   │                       │
  
  [Network timeout, client retries]
  
  │ POST /reserve     │                       │
  │ key=ABC-123       │                       │
  │ (retry)          │                       │
  ├──────────────────►│                       │
  │                   │ Check cache           │
  │                   ├──────────────────────►│
  │                   │ HIT! id=XYZ-789       │
  │                   │◄──────────────────────┤
  │ 201 Created      │                       │
  │ {id: XYZ-789}    │ (same as before)     │
  │◄─────────────────┤                       │
  │                   │                       │
  
Result: Same reservation returned ✅
```

---

## 6. Load Balancing & Scaling

```
                  ┌──────────────┐
                  │    Client    │
              ┌───┤ (100 users)  │
              │   └──────────────┘
              │
        ┌─────▼──────┐
        │   Nginx    │  Requests distributed
        │(least_conn)│  by least connections
        └─────┬──────┘
              │
    ┌─────────┼─────────┐
    │         │         │
    ▼         ▼         ▼
┌───────┐ ┌───────┐ ┌───────┐
│ API-1 │ │ API-2 │ │ API-3 │  Stateless
└───┬───┘ └───┬───┘ └───┬───┘  instances
    │         │         │
    └─────────┼─────────┘
              │
    ┌─────────┴─────────┐
    │                   │
    ▼                   ▼
┌────────┐          ┌──────────┐
│  Redis │          │PostgreSQL│  Shared
│(Locks) │          │  (Data)  │  state
└────────┘          └──────────┘

Add more API instances:
  docker-compose scale api=10
  
No code changes needed! ✅
```

---

## 7. Metrics & Monitoring

```
┌─────────────────────────────────────────┐
│         Application Metrics             │
└─────────────────────────────────────────┘
                    │
                    │ /metrics endpoint
                    │
                    ▼
┌─────────────────────────────────────────┐
│         Prometheus Server               │
│  - Scrapes every 15s                    │
│  - Stores time series                   │
│  - Evaluates alerts                     │
└─────────────────────────────────────────┘
                    │
                    │
                    ▼
┌─────────────────────────────────────────┐
│         Grafana Dashboard               │
│  ┌────────────┐  ┌──────────────┐       │
│  │ Throughput │  │ P95 Latency  │       │
│  │  2,500/s   │  │   45ms       │       │
│  └────────────┘  └──────────────┘       │
│  ┌────────────┐  ┌──────────────┐       │
│  │ Oversells  │  │ Error Rate   │       │
│  │     0      │  │    2.5%      │       │
│  └────────────┘  └──────────────┘       │
└─────────────────────────────────────────┘

Critical Alerts:
  - stock_oversell_attempts_total > 0 🚨
  - reservation_failure_rate > 50% ⚠️
  - db_lock_wait_seconds > 5s ⚠️
```

---

## 8. Deployment Architecture

```
┌──────────────────────────────────────────────────┐
│              Production Environment              │
│                                                  │
│  ┌────────────────────────────────────────────┐ │
│  │         Load Balancer (ALB/NLB)            │ │
│  │         SSL Termination                    │ │
│  └─────────────────┬──────────────────────────┘ │
│                    │                             │
│  ┌─────────────────┴──────────────────────────┐ │
│  │                                             │ │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────┐ │ │
│  │  │   API    │  │   API    │  │   API    │ │ │
│  │  │Container │  │Container │  │Container │ │ │
│  │  │  (ECS/   │  │  (ECS/   │  │  (ECS/   │ │ │
│  │  │   K8s)   │  │   K8s)   │  │   K8s)   │ │ │
│  │  └────┬─────┘  └────┬─────┘  └────┬─────┘ │ │
│  │       │             │             │        │ │
│  │       └─────────────┼─────────────┘        │ │
│  │                     │                      │ │
│  └─────────────────────┼──────────────────────┘ │
│                        │                         │
│  ┌─────────────────────┴──────────────────────┐ │
│  │                                             │ │
│  │  ┌──────────────┐      ┌─────────────────┐ │ │
│  │  │  PostgreSQL  │      │  ElastiCache    │ │ │
│  │  │     RDS      │      │    (Redis)      │ │ │
│  │  │  Multi-AZ    │      │   Cluster       │ │ │
│  │  │  Read Replica│      │                 │ │ │
│  │  └──────────────┘      └─────────────────┘ │ │
│  │                                             │ │
│  └─────────────────────────────────────────────┘ │
│                                                  │
│  ┌─────────────────────────────────────────────┐ │
│  │         Monitoring & Logging                │ │
│  │  - CloudWatch / Prometheus / Datadog        │ │
│  │  - ELK Stack / Loki                         │ │
│  │  - Jaeger / Zipkin                          │ │
│  └─────────────────────────────────────────────┘ │
└──────────────────────────────────────────────────┘
```

---

These diagrams illustrate the key architectural decisions and flows in the system.
