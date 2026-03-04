;; title: crust-boundary-detection
;; version: 1.0.0
;; summary: Monitors edge cases using stuffed crust algorithms
;; description: Detects and handles boundary conditions ensuring robust error handling at system edges

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-BOUNDARY-NOT-FOUND (err u201))
(define-constant ERR-INVALID-THRESHOLD (err u202))
(define-constant ERR-INVALID-VALUE (err u203))
(define-constant ERR-ALERT-ALREADY-EXISTS (err u204))
(define-constant MAX-BOUNDARY-NAME-LENGTH u50)
(define-constant MAX-DESCRIPTION-LENGTH u200)
(define-constant MIN-THRESHOLD u0)
(define-constant MAX-THRESHOLD u1000000)
(define-constant MAX-BOUNDARIES u50)
(define-constant CRITICAL-SEVERITY u3)
(define-constant WARNING-SEVERITY u2)
(define-constant INFO-SEVERITY u1)

;; Data Variables
(define-data-var boundary-count uint u0)
(define-data-var total-violations uint u0)
(define-data-var alert-sequence uint u0)
(define-data-var monitoring-enabled bool true)

;; Data Maps
(define-map boundaries
  { boundary-name: (string-ascii 50) }
  {
    min-threshold: uint,
    max-threshold: uint,
    current-value: uint,
    description: (string-utf8 200),
    violation-count: uint,
    last-checked: uint,
    created-at: uint,
    severity-level: uint
  }
)

(define-map boundary-violations
  { boundary-name: (string-ascii 50), sequence: uint }
  {
    value: uint,
    threshold-breached: uint,
    violation-type: (string-ascii 20),
    detected-at: uint,
    detected-by: principal
  }
)

(define-map boundary-alerts
  { alert-id: uint }
  {
    boundary-name: (string-ascii 50),
    message: (string-utf8 200),
    severity: uint,
    triggered-at: uint,
    acknowledged: bool,
    acknowledged-by: (optional principal),
    acknowledged-at: (optional uint)
  }
)

(define-map authorized-monitors
  { monitor: principal }
  { authorized: bool }
)

;; Private Functions

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-monitor (caller principal))
  (default-to false
    (get authorized (map-get? authorized-monitors { monitor: caller }))
  )
)

(define-private (can-monitor (caller principal))
  (or (is-contract-owner caller) (is-authorized-monitor caller))
)

(define-private (boundary-exists (name (string-ascii 50)))
  (is-some (map-get? boundaries { boundary-name: name }))
)

(define-private (is-valid-threshold (min-val uint) (max-val uint))
  (and 
    (>= min-val MIN-THRESHOLD)
    (<= max-val MAX-THRESHOLD)
    (< min-val max-val)
  )
)

(define-private (determine-violation-type (value uint) (min-threshold uint) (max-threshold uint))
  (if (< value min-threshold)
    "under-threshold"
    (if (> value max-threshold)
      "over-threshold"
      "none"
    )
  )
)

(define-private (record-violation (name (string-ascii 50)) (value uint) (threshold uint) (violation-type (string-ascii 20)))
  (let
    (
      (boundary-data (unwrap! (map-get? boundaries { boundary-name: name }) false))
      (current-violation-count (get violation-count boundary-data))
    )
    (map-set boundary-violations
      { boundary-name: name, sequence: current-violation-count }
      {
        value: value,
        threshold-breached: threshold,
        violation-type: violation-type,
        detected-at: stacks-block-height,
        detected-by: tx-sender
      }
    )
    true
  )
)

(define-private (create-alert (name (string-ascii 50)) (message (string-utf8 200)) (severity uint))
  (let
    (
      (alert-id (var-get alert-sequence))
    )
    (map-set boundary-alerts
      { alert-id: alert-id }
      {
        boundary-name: name,
        message: message,
        severity: severity,
        triggered-at: stacks-block-height,
        acknowledged: false,
        acknowledged-by: none,
        acknowledged-at: none
      }
    )
    (var-set alert-sequence (+ alert-id u1))
    true
  )
)

;; Public Functions

(define-public (create-boundary 
    (name (string-ascii 50)) 
    (min-threshold uint) 
    (max-threshold uint) 
    (description (string-utf8 200))
    (severity uint)
  )
  (begin
    (asserts! (can-monitor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (boundary-exists name)) ERR-BOUNDARY-NOT-FOUND)
    (asserts! (is-valid-threshold min-threshold max-threshold) ERR-INVALID-THRESHOLD)
    (asserts! (<= severity CRITICAL-SEVERITY) ERR-INVALID-VALUE)
    (asserts! (>= severity INFO-SEVERITY) ERR-INVALID-VALUE)
    (asserts! (< (var-get boundary-count) MAX-BOUNDARIES) ERR-NOT-AUTHORIZED)
    
    (map-set boundaries
      { boundary-name: name }
      {
        min-threshold: min-threshold,
        max-threshold: max-threshold,
        current-value: u0,
        description: description,
        violation-count: u0,
        last-checked: stacks-block-height,
        created-at: stacks-block-height,
        severity-level: severity
      }
    )
    
    (var-set boundary-count (+ (var-get boundary-count) u1))
    (ok true)
  )
)

(define-public (check-boundary (name (string-ascii 50)) (value uint))
  (let
    (
      (boundary-data (unwrap! (map-get? boundaries { boundary-name: name }) ERR-BOUNDARY-NOT-FOUND))
      (min-threshold (get min-threshold boundary-data))
      (max-threshold (get max-threshold boundary-data))
      (violation-type (determine-violation-type value min-threshold max-threshold))
      (is-violation (not (is-eq violation-type "none")))
      (current-violation-count (get violation-count boundary-data))
      (severity (get severity-level boundary-data))
    )
    (asserts! (can-monitor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (var-get monitoring-enabled) ERR-NOT-AUTHORIZED)
    
    (map-set boundaries
      { boundary-name: name }
      (merge boundary-data {
        current-value: value,
        last-checked: stacks-block-height,
        violation-count: (if is-violation (+ current-violation-count u1) current-violation-count)
      })
    )
    
    (if is-violation
      (begin
        (var-set total-violations (+ (var-get total-violations) u1))
        (record-violation name value (if (< value min-threshold) min-threshold max-threshold) violation-type)
        (create-alert name u"Boundary violation detected" severity)
        (ok { violated: true, violation-type: violation-type })
      )
      (ok { violated: false, violation-type: "none" })
    )
  )
)

(define-public (update-boundary-thresholds (name (string-ascii 50)) (new-min uint) (new-max uint))
  (let
    (
      (boundary-data (unwrap! (map-get? boundaries { boundary-name: name }) ERR-BOUNDARY-NOT-FOUND))
    )
    (asserts! (can-monitor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-threshold new-min new-max) ERR-INVALID-THRESHOLD)
    
    (map-set boundaries
      { boundary-name: name }
      (merge boundary-data {
        min-threshold: new-min,
        max-threshold: new-max
      })
    )
    (ok true)
  )
)

(define-public (acknowledge-alert (alert-id uint))
  (let
    (
      (alert-data (unwrap! (map-get? boundary-alerts { alert-id: alert-id }) ERR-BOUNDARY-NOT-FOUND))
    )
    (asserts! (can-monitor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (get acknowledged alert-data)) ERR-ALERT-ALREADY-EXISTS)
    
    (map-set boundary-alerts
      { alert-id: alert-id }
      (merge alert-data {
        acknowledged: true,
        acknowledged-by: (some tx-sender),
        acknowledged-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

(define-public (grant-monitor-access (monitor principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-monitors
      { monitor: monitor }
      { authorized: true }
    )
    (ok true)
  )
)

(define-public (revoke-monitor-access (monitor principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-monitors
      { monitor: monitor }
      { authorized: false }
    )
    (ok true)
  )
)

(define-public (toggle-monitoring (enabled bool))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set monitoring-enabled enabled)
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-boundary (name (string-ascii 50)))
  (map-get? boundaries { boundary-name: name })
)

(define-read-only (get-boundary-violation (name (string-ascii 50)) (sequence uint))
  (map-get? boundary-violations { boundary-name: name, sequence: sequence })
)

(define-read-only (get-alert (alert-id uint))
  (map-get? boundary-alerts { alert-id: alert-id })
)

(define-read-only (get-boundary-count)
  (ok (var-get boundary-count))
)

(define-read-only (get-total-violations)
  (ok (var-get total-violations))
)

(define-read-only (is-monitoring-enabled)
  (ok (var-get monitoring-enabled))
)

(define-read-only (is-monitor (monitor principal))
  (ok (or 
    (is-contract-owner monitor)
    (is-authorized-monitor monitor)
  ))
)
