;; title: cheese-pull-orchestrator
;; version: 1.0.0
;; summary: Manages container stretching proportional to mozzarella elasticity
;; description: This contract tracks elasticity metrics and orchestrates container scaling
;;              based on cheese-pull factors, implementing auto-scaling logic.

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-ELASTICITY (err u101))
(define-constant ERR-CONTAINER-NOT-FOUND (err u102))
(define-constant ERR-INVALID-THRESHOLD (err u103))
(define-constant ERR-ALREADY-EXISTS (err u104))
(define-constant ERR-INVALID-CAPACITY (err u105))

;; Elasticity thresholds (0-100 scale)
(define-constant MIN-ELASTICITY u0)
(define-constant MAX-ELASTICITY u100)
(define-constant DEFAULT-STRETCH-THRESHOLD u75)
(define-constant CRITICAL-ELASTICITY u90)

;; Data Variables
(define-data-var total-containers uint u0)
(define-data-var global-stretch-threshold uint DEFAULT-STRETCH-THRESHOLD)
(define-data-var total-stretch-events uint u0)
(define-data-var emergency-mode bool false)

;; Data Maps
;; Container registry with elasticity metrics
(define-map containers
  { container-id: uint }
  {
    owner: principal,
    elasticity-score: uint,
    memory-allocation: uint,
    cpu-allocation: uint,
    last-stretch-height: uint,
    stretch-count: uint,
    active: bool
  }
)

;; Historical elasticity data
(define-map elasticity-history
  { container-id: uint, block-height: uint }
  {
    elasticity-score: uint,
    memory-used: uint,
    cpu-used: uint,
    stretched: bool
  }
)

;; Scaling policies per container
(define-map scaling-policies
  { container-id: uint }
  {
    min-memory: uint,
    max-memory: uint,
    min-cpu: uint,
    max-cpu: uint,
    auto-scale-enabled: bool
  }
)

;; Public Functions

;; Register a new container with initial elasticity metrics
(define-public (register-container 
    (container-id uint)
    (elasticity-score uint)
    (memory-allocation uint)
    (cpu-allocation uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= elasticity-score MIN-ELASTICITY) 
                   (<= elasticity-score MAX-ELASTICITY)) 
              ERR-INVALID-ELASTICITY)
    (asserts! (is-none (map-get? containers { container-id: container-id })) 
              ERR-ALREADY-EXISTS)
    
    (map-set containers
      { container-id: container-id }
      {
        owner: tx-sender,
        elasticity-score: elasticity-score,
        memory-allocation: memory-allocation,
        cpu-allocation: cpu-allocation,
        last-stretch-height: stacks-block-height,
        stretch-count: u0,
        active: true
      }
    )
    
    (var-set total-containers (+ (var-get total-containers) u1))
    (ok container-id)
  )
)

;; Update elasticity score and trigger auto-scaling if needed
(define-public (update-elasticity
    (container-id uint)
    (new-elasticity-score uint))
  (let (
    (container (unwrap! (map-get? containers { container-id: container-id }) 
                        ERR-CONTAINER-NOT-FOUND))
    (threshold (var-get global-stretch-threshold))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= new-elasticity-score MIN-ELASTICITY) 
                   (<= new-elasticity-score MAX-ELASTICITY)) 
              ERR-INVALID-ELASTICITY)
    
    ;; Record historical data
    (map-set elasticity-history
      { container-id: container-id, block-height: stacks-block-height }
      {
        elasticity-score: new-elasticity-score,
        memory-used: (get memory-allocation container),
        cpu-used: (get cpu-allocation container),
        stretched: (>= new-elasticity-score threshold)
      }
    )
    
    ;; Update container metrics
    (map-set containers
      { container-id: container-id }
      (merge container { elasticity-score: new-elasticity-score })
    )
    
    ;; Auto-scale if threshold exceeded
    (if (>= new-elasticity-score threshold)
      (begin
        (try! (trigger-stretch container-id))
        (ok true)
      )
      (ok true)
    )
  )
)

;; Trigger container stretch (scaling operation)
(define-public (trigger-stretch (container-id uint))
  (let (
    (container (unwrap! (map-get? containers { container-id: container-id }) 
                        ERR-CONTAINER-NOT-FOUND))
    (policy (map-get? scaling-policies { container-id: container-id }))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (get active container) ERR-CONTAINER-NOT-FOUND)
    
    (let (
      (new-memory (calculate-stretched-memory (get memory-allocation container) policy))
      (new-cpu (calculate-stretched-cpu (get cpu-allocation container) policy))
    )
      (map-set containers
        { container-id: container-id }
        (merge container {
          memory-allocation: new-memory,
          cpu-allocation: new-cpu,
          last-stretch-height: stacks-block-height,
          stretch-count: (+ (get stretch-count container) u1)
        })
      )
      
      (var-set total-stretch-events (+ (var-get total-stretch-events) u1))
      (ok { memory: new-memory, cpu: new-cpu })
    )
  )
)

;; Set scaling policy for a container
(define-public (set-scaling-policy
    (container-id uint)
    (min-memory uint)
    (max-memory uint)
    (min-cpu uint)
    (max-cpu uint)
    (auto-scale bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? containers { container-id: container-id })) 
              ERR-CONTAINER-NOT-FOUND)
    (asserts! (and (< min-memory max-memory) (< min-cpu max-cpu)) 
              ERR-INVALID-CAPACITY)
    
    (map-set scaling-policies
      { container-id: container-id }
      {
        min-memory: min-memory,
        max-memory: max-memory,
        min-cpu: min-cpu,
        max-cpu: max-cpu,
        auto-scale-enabled: auto-scale
      }
    )
    (ok true)
  )
)

;; Update global stretch threshold
(define-public (set-stretch-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= new-threshold MIN-ELASTICITY) 
                   (<= new-threshold MAX-ELASTICITY)) 
              ERR-INVALID-THRESHOLD)
    (var-set global-stretch-threshold new-threshold)
    (ok new-threshold)
  )
)

;; Deactivate container
(define-public (deactivate-container (container-id uint))
  (let (
    (container (unwrap! (map-get? containers { container-id: container-id }) 
                        ERR-CONTAINER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set containers
      { container-id: container-id }
      (merge container { active: false })
    )
    (ok true)
  )
)

;; Toggle emergency mode
(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))
  )
)

;; Read-Only Functions

;; Get container details
(define-read-only (get-container (container-id uint))
  (ok (map-get? containers { container-id: container-id }))
)

;; Get elasticity history
(define-read-only (get-elasticity-history (container-id uint) (height uint))
  (ok (map-get? elasticity-history { container-id: container-id, block-height: height }))
)

;; Get scaling policy
(define-read-only (get-scaling-policy (container-id uint))
  (ok (map-get? scaling-policies { container-id: container-id }))
)

;; Get total containers
(define-read-only (get-total-containers)
  (ok (var-get total-containers))
)

;; Get global threshold
(define-read-only (get-stretch-threshold)
  (ok (var-get global-stretch-threshold))
)

;; Get total stretch events
(define-read-only (get-total-stretch-events)
  (ok (var-get total-stretch-events))
)

;; Check if in emergency mode
(define-read-only (is-emergency-mode)
  (ok (var-get emergency-mode))
)

;; Check if container needs stretching
(define-read-only (needs-stretch (container-id uint))
  (let (
    (container (map-get? containers { container-id: container-id }))
  )
    (match container
      container-data
        (ok (>= (get elasticity-score container-data) 
                (var-get global-stretch-threshold)))
      (ok false)
    )
  )
)

;; Private Functions

;; Calculate stretched memory allocation
(define-private (calculate-stretched-memory 
    (current-memory uint) 
    (policy (optional { min-memory: uint, max-memory: uint, min-cpu: uint, max-cpu: uint, auto-scale-enabled: bool })))
  (match policy
    policy-data
      (let (
        (new-memory (* current-memory u2))
      )
        (if (<= new-memory (get max-memory policy-data))
          new-memory
          (get max-memory policy-data)
        )
      )
    (* current-memory u2)  ;; Default: double the memory
  )
)

;; Calculate stretched CPU allocation
(define-private (calculate-stretched-cpu 
    (current-cpu uint) 
    (policy (optional { min-memory: uint, max-memory: uint, min-cpu: uint, max-cpu: uint, auto-scale-enabled: bool })))
  (match policy
    policy-data
      (let (
        (new-cpu (+ current-cpu (/ current-cpu u2)))  ;; Increase by 50%
      )
        (if (<= new-cpu (get max-cpu policy-data))
          new-cpu
          (get max-cpu policy-data)
        )
      )
    (+ current-cpu (/ current-cpu u2))  ;; Default: increase by 50%
  )
)


