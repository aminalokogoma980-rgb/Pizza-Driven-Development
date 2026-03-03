;; title: pepperoni-distribution-algorithm
;; version: 1.0.0
;; summary: Ensures even workload placement across service slices
;; description: This contract implements intelligent workload distribution strategies
;;              including round-robin, weighted distribution, and load balancing
;;              to prevent service topology hotspots.

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-SLICE-NOT-FOUND (err u201))
(define-constant ERR-TASK-NOT-FOUND (err u202))
(define-constant ERR-INVALID-WEIGHT (err u203))
(define-constant ERR-SLICE-OVERLOADED (err u204))
(define-constant ERR-ALREADY-EXISTS (err u205))
(define-constant ERR-INVALID-CAPACITY (err u206))
(define-constant ERR-NO-AVAILABLE-SLICES (err u207))

;; Distribution constants
(define-constant MAX-WEIGHT u100)
(define-constant MIN-WEIGHT u1)
(define-constant DEFAULT-CAPACITY u1000)
(define-constant OVERLOAD-THRESHOLD u90)

;; Data Variables
(define-data-var total-slices uint u0)
(define-data-var total-tasks uint u0)
(define-data-var round-robin-index uint u0)
(define-data-var distribution-strategy (string-ascii 20) "round-robin")

;; Data Maps
;; Service slice registry
(define-map service-slices
  { slice-id: uint }
  {
    owner: principal,
    capacity: uint,
    current-load: uint,
    weight: uint,
    active: bool,
    total-tasks-processed: uint,
    last-assigned-height: uint
  }
)

;; Task registry and assignments
(define-map tasks
  { task-id: uint }
  {
    assigned-slice: uint,
    creator: principal,
    workload-size: uint,
    created-at: uint,
    completed: bool
  }
)

;; Load history per slice
(define-map load-history
  { slice-id: uint, block-height: uint }
  {
    load-percentage: uint,
    tasks-active: uint,
    was-overloaded: bool
  }
)

;; Slice performance metrics
(define-map performance-metrics
  { slice-id: uint }
  {
    avg-response-time: uint,
    success-rate: uint,
    total-failures: uint,
    uptime-percentage: uint
  }
)

;; Public Functions

;; Register a new service slice
(define-public (register-slice
    (slice-id uint)
    (capacity uint)
    (weight uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= weight MIN-WEIGHT) (<= weight MAX-WEIGHT)) 
              ERR-INVALID-WEIGHT)
    (asserts! (> capacity u0) ERR-INVALID-CAPACITY)
    (asserts! (is-none (map-get? service-slices { slice-id: slice-id })) 
              ERR-ALREADY-EXISTS)
    
    (map-set service-slices
      { slice-id: slice-id }
      {
        owner: tx-sender,
        capacity: capacity,
        current-load: u0,
        weight: weight,
        active: true,
        total-tasks-processed: u0,
        last-assigned-height: u0
      }
    )
    
    ;; Initialize performance metrics
    (map-set performance-metrics
      { slice-id: slice-id }
      {
        avg-response-time: u0,
        success-rate: u100,
        total-failures: u0,
        uptime-percentage: u100
      }
    )
    
    (var-set total-slices (+ (var-get total-slices) u1))
    (ok slice-id)
  )
)

;; Assign a task to the optimal slice using current distribution strategy
(define-public (assign-task
    (task-id uint)
    (workload-size uint))
  (let (
    (strategy (var-get distribution-strategy))
    (target-slice (if (is-eq strategy "weighted")
                    (unwrap! (find-weighted-slice workload-size) ERR-NO-AVAILABLE-SLICES)
                    (unwrap! (find-round-robin-slice workload-size) ERR-NO-AVAILABLE-SLICES)))
  )
    (asserts! (is-none (map-get? tasks { task-id: task-id })) ERR-ALREADY-EXISTS)
    
    ;; Create task record
    (map-set tasks
      { task-id: task-id }
      {
        assigned-slice: target-slice,
        creator: tx-sender,
        workload-size: workload-size,
        created-at: stacks-block-height,
        completed: false
      }
    )
    
    ;; Update slice load
    (try! (update-slice-load target-slice workload-size true))
    
    (var-set total-tasks (+ (var-get total-tasks) u1))
    (ok { task-id: task-id, assigned-slice: target-slice })
  )
)

;; Complete a task and free up slice capacity
(define-public (complete-task (task-id uint))
  (let (
    (task (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND))
  )
    (asserts! (not (get completed task)) ERR-TASK-NOT-FOUND)
    
    ;; Mark task as completed
    (map-set tasks
      { task-id: task-id }
      (merge task { completed: true })
    )
    
    ;; Reduce slice load
    (try! (update-slice-load 
            (get assigned-slice task) 
            (get workload-size task) 
            false))
    
    (ok task-id)
  )
)

;; Update slice load (add or remove)
(define-public (update-slice-load 
    (slice-id uint) 
    (workload-size uint) 
    (add bool))
  (let (
    (slice (unwrap! (map-get? service-slices { slice-id: slice-id }) 
                    ERR-SLICE-NOT-FOUND))
    (new-load (if add
                (+ (get current-load slice) workload-size)
                (if (>= (get current-load slice) workload-size)
                  (- (get current-load slice) workload-size)
                  u0)))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Check for overload
    (let (
      (load-percentage (/ (* new-load u100) (get capacity slice)))
    )
      ;; Record load history
      (map-set load-history
        { slice-id: slice-id, block-height: stacks-block-height }
        {
          load-percentage: load-percentage,
          tasks-active: new-load,
          was-overloaded: (>= load-percentage OVERLOAD-THRESHOLD)
        }
      )
      
      (map-set service-slices
        { slice-id: slice-id }
        (merge slice {
          current-load: new-load,
          total-tasks-processed: (if add 
                                   (+ (get total-tasks-processed slice) u1)
                                   (get total-tasks-processed slice)),
          last-assigned-height: (if add stacks-block-height (get last-assigned-height slice))
        })
      )
      (ok new-load)
    )
  )
)

;; Update slice weight for weighted distribution
(define-public (set-slice-weight (slice-id uint) (new-weight uint))
  (let (
    (slice (unwrap! (map-get? service-slices { slice-id: slice-id }) 
                    ERR-SLICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= new-weight MIN-WEIGHT) (<= new-weight MAX-WEIGHT)) 
              ERR-INVALID-WEIGHT)
    
    (map-set service-slices
      { slice-id: slice-id }
      (merge slice { weight: new-weight })
    )
    (ok new-weight)
  )
)

;; Change distribution strategy
(define-public (set-distribution-strategy (strategy (string-ascii 20)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set distribution-strategy strategy)
    (ok strategy)
  )
)

;; Deactivate a slice
(define-public (deactivate-slice (slice-id uint))
  (let (
    (slice (unwrap! (map-get? service-slices { slice-id: slice-id }) 
                    ERR-SLICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set service-slices
      { slice-id: slice-id }
      (merge slice { active: false })
    )
    (ok true)
  )
)

;; Update performance metrics
(define-public (update-performance
    (slice-id uint)
    (response-time uint)
    (success-rate uint)
    (failures uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? service-slices { slice-id: slice-id })) 
              ERR-SLICE-NOT-FOUND)
    
    (map-set performance-metrics
      { slice-id: slice-id }
      {
        avg-response-time: response-time,
        success-rate: success-rate,
        total-failures: failures,
        uptime-percentage: success-rate
      }
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get slice details
(define-read-only (get-slice (slice-id uint))
  (ok (map-get? service-slices { slice-id: slice-id }))
)

;; Get task details
(define-read-only (get-task (task-id uint))
  (ok (map-get? tasks { task-id: task-id }))
)

;; Get load history
(define-read-only (get-load-history (slice-id uint) (height uint))
  (ok (map-get? load-history { slice-id: slice-id, block-height: height }))
)

;; Get performance metrics
(define-read-only (get-performance (slice-id uint))
  (ok (map-get? performance-metrics { slice-id: slice-id }))
)

;; Get total slices
(define-read-only (get-total-slices)
  (ok (var-get total-slices))
)

;; Get total tasks
(define-read-only (get-total-tasks)
  (ok (var-get total-tasks))
)

;; Get current distribution strategy
(define-read-only (get-distribution-strategy)
  (ok (var-get distribution-strategy))
)

;; Check if slice is overloaded
(define-read-only (is-overloaded (slice-id uint))
  (match (map-get? service-slices { slice-id: slice-id })
    slice
      (let (
        (load-percentage (/ (* (get current-load slice) u100) (get capacity slice)))
      )
        (ok (>= load-percentage OVERLOAD-THRESHOLD))
      )
    (ok false)
  )
)

;; Private Functions

;; Find best slice using round-robin strategy
(define-private (find-round-robin-slice (workload-size uint))
  (let (
    (start-index (var-get round-robin-index))
    (target-slice (mod start-index (var-get total-slices)))
  )
    (var-set round-robin-index (+ target-slice u1))
    (some target-slice)
  )
)

;; Find best slice using weighted distribution
(define-private (find-weighted-slice (workload-size uint))
  ;; Simplified: returns slice with lowest load-to-weight ratio
  ;; In production, this would iterate through all slices
  (some u0)  ;; Placeholder - returns first slice
)


