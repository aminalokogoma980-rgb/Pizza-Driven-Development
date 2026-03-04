;; title: delivery-time-predictor
;; version: 1.0.0
;; summary: Estimates deployment windows using pizza delivery ETA algorithms
;; description: Predicts optimal deployment times based on various factors and historical data

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-DEPLOYMENT-NOT-FOUND (err u301))
(define-constant ERR-INVALID-COMPLEXITY (err u302))
(define-constant ERR-INVALID-LOAD (err u303))
(define-constant ERR-PREDICTION-FAILED (err u304))
(define-constant MIN-COMPLEXITY u1)
(define-constant MAX-COMPLEXITY u100)
(define-constant MIN-LOAD u0)
(define-constant MAX-LOAD u100)
(define-constant BASE-TIME-ESTIMATE u30)
(define-constant COMPLEXITY-MULTIPLIER u2)
(define-constant LOAD-MULTIPLIER u3)
(define-constant MAX-DEPLOYMENTS u200)
(define-constant CONFIDENCE-HIGH u90)
(define-constant CONFIDENCE-MEDIUM u70)
(define-constant CONFIDENCE-LOW u50)

;; Data Variables
(define-data-var deployment-count uint u0)
(define-data-var prediction-count uint u0)
(define-data-var total-predictions uint u0)
(define-data-var successful-predictions uint u0)
(define-data-var system-load uint u20)
(define-data-var predictor-enabled bool true)

;; Data Maps
(define-map deployments
  { deployment-id: uint }
  {
    name: (string-ascii 50),
    complexity: uint,
    estimated-time: uint,
    actual-time: (optional uint),
    system-load: uint,
    confidence-level: uint,
    created-at: uint,
    completed-at: (optional uint),
    status: (string-ascii 20),
    created-by: principal
  }
)

(define-map deployment-predictions
  { prediction-id: uint }
  {
    deployment-id: uint,
    predicted-time: uint,
    confidence: uint,
    factors: (string-utf8 200),
    predicted-at: uint,
    predicted-by: principal
  }
)

(define-map historical-metrics
  { metric-id: uint }
  {
    average-complexity: uint,
    average-time: uint,
    average-load: uint,
    total-deployments: uint,
    recorded-at: uint
  }
)

(define-map authorized-predictors
  { predictor: principal }
  { authorized: bool }
)

;; Private Functions

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-predictor (caller principal))
  (default-to false
    (get authorized (map-get? authorized-predictors { predictor: caller }))
  )
)

(define-private (can-predict (caller principal))
  (or (is-contract-owner caller) (is-authorized-predictor caller))
)

(define-private (is-valid-complexity (complexity uint))
  (and (>= complexity MIN-COMPLEXITY) (<= complexity MAX-COMPLEXITY))
)

(define-private (is-valid-load (load uint))
  (and (>= load MIN-LOAD) (<= load MAX-LOAD))
)

(define-private (calculate-base-estimate (complexity uint) (load uint))
  (let
    (
      (complexity-factor (* complexity COMPLEXITY-MULTIPLIER))
      (load-factor (* load LOAD-MULTIPLIER))
      (base-estimate (+ BASE-TIME-ESTIMATE complexity-factor load-factor))
    )
    base-estimate
  )
)

(define-private (calculate-confidence (complexity uint) (load uint) (historical-count uint))
  (let
    (
      (base-confidence CONFIDENCE-HIGH)
      (complexity-penalty (if (> complexity u50) u10 u0))
      (load-penalty (if (> load u70) u15 u0))
      (history-bonus (if (> historical-count u10) u5 u0))
      (final-confidence (- (+ base-confidence history-bonus) (+ complexity-penalty load-penalty)))
    )
    (if (< final-confidence CONFIDENCE-LOW) CONFIDENCE-LOW final-confidence)
  )
)

(define-private (record-prediction (deployment-id uint) (predicted-time uint) (confidence uint) (factors (string-utf8 200)))
  (let
    (
      (prediction-id (var-get prediction-count))
    )
    (map-set deployment-predictions
      { prediction-id: prediction-id }
      {
        deployment-id: deployment-id,
        predicted-time: predicted-time,
        confidence: confidence,
        factors: factors,
        predicted-at: stacks-block-height,
        predicted-by: tx-sender
      }
    )
    (var-set prediction-count (+ prediction-id u1))
    (var-set total-predictions (+ (var-get total-predictions) u1))
    true
  )
)

;; Public Functions

(define-public (create-deployment (name (string-ascii 50)) (complexity uint))
  (let
    (
      (deployment-id (var-get deployment-count))
      (current-load (var-get system-load))
      (estimated-time (calculate-base-estimate complexity current-load))
      (confidence (calculate-confidence complexity current-load deployment-id))
    )
    (asserts! (can-predict tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (var-get predictor-enabled) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-complexity complexity) ERR-INVALID-COMPLEXITY)
    (asserts! (< deployment-id MAX-DEPLOYMENTS) ERR-NOT-AUTHORIZED)
    
    (map-set deployments
      { deployment-id: deployment-id }
      {
        name: name,
        complexity: complexity,
        estimated-time: estimated-time,
        actual-time: none,
        system-load: current-load,
        confidence-level: confidence,
        created-at: stacks-block-height,
        completed-at: none,
        status: "pending",
        created-by: tx-sender
      }
    )
    
    (var-set deployment-count (+ deployment-id u1))
    (record-prediction deployment-id estimated-time confidence u"Initial prediction based on complexity and load")
    (ok { deployment-id: deployment-id, estimated-time: estimated-time, confidence: confidence })
  )
)

(define-public (complete-deployment (deployment-id uint) (actual-time uint))
  (let
    (
      (deployment-data (unwrap! (map-get? deployments { deployment-id: deployment-id }) ERR-DEPLOYMENT-NOT-FOUND))
      (estimated-time (get estimated-time deployment-data))
      (prediction-accurate (and (>= actual-time (* estimated-time u8 (/ u10))) (<= actual-time (* estimated-time u12 (/ u10)))))
    )
    (asserts! (can-predict tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status deployment-data) "pending") ERR-PREDICTION-FAILED)
    
    (map-set deployments
      { deployment-id: deployment-id }
      (merge deployment-data {
        actual-time: (some actual-time),
        completed-at: (some stacks-block-height),
        status: "completed"
      })
    )
    
    (if prediction-accurate
      (var-set successful-predictions (+ (var-get successful-predictions) u1))
      true
    )
    
    (ok { accurate: prediction-accurate, variance: (if (> actual-time estimated-time) 
      (- actual-time estimated-time) 
      (- estimated-time actual-time)) })
  )
)

(define-public (update-system-load (new-load uint))
  (begin
    (asserts! (can-predict tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-load new-load) ERR-INVALID-LOAD)
    (var-set system-load new-load)
    (ok true)
  )
)

(define-public (cancel-deployment (deployment-id uint))
  (let
    (
      (deployment-data (unwrap! (map-get? deployments { deployment-id: deployment-id }) ERR-DEPLOYMENT-NOT-FOUND))
    )
    (asserts! (can-predict tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status deployment-data) "pending") ERR-PREDICTION-FAILED)
    
    (map-set deployments
      { deployment-id: deployment-id }
      (merge deployment-data {
        status: "cancelled",
        completed-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

(define-public (record-historical-metric (avg-complexity uint) (avg-time uint) (avg-load uint))
  (let
    (
      (metric-id (var-get prediction-count))
    )
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set historical-metrics
      { metric-id: metric-id }
      {
        average-complexity: avg-complexity,
        average-time: avg-time,
        average-load: avg-load,
        total-deployments: (var-get deployment-count),
        recorded-at: stacks-block-height
      }
    )
    (ok true)
  )
)

(define-public (grant-predictor-access (predictor principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-predictors
      { predictor: predictor }
      { authorized: true }
    )
    (ok true)
  )
)

(define-public (revoke-predictor-access (predictor principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-predictors
      { predictor: predictor }
      { authorized: false }
    )
    (ok true)
  )
)

(define-public (toggle-predictor (enabled bool))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set predictor-enabled enabled)
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-deployment (deployment-id uint))
  (map-get? deployments { deployment-id: deployment-id })
)

(define-read-only (get-prediction (prediction-id uint))
  (map-get? deployment-predictions { prediction-id: prediction-id })
)

(define-read-only (get-historical-metric (metric-id uint))
  (map-get? historical-metrics { metric-id: metric-id })
)

(define-read-only (get-deployment-count)
  (ok (var-get deployment-count))
)

(define-read-only (get-current-system-load)
  (ok (var-get system-load))
)

(define-read-only (get-prediction-accuracy)
  (let
    (
      (total (var-get total-predictions))
      (successful (var-get successful-predictions))
    )
    (if (> total u0)
      (ok (/ (* successful u100) total))
      (ok u0)
    )
  )
)

(define-read-only (estimate-deployment-time (complexity uint))
  (let
    (
      (current-load (var-get system-load))
      (estimated-time (calculate-base-estimate complexity current-load))
      (confidence (calculate-confidence complexity current-load (var-get deployment-count)))
    )
    (ok { estimated-time: estimated-time, confidence: confidence, current-load: current-load })
  )
)

(define-read-only (is-predictor (predictor principal))
  (ok (or 
    (is-contract-owner predictor)
    (is-authorized-predictor predictor)
  ))
)

(define-read-only (is-predictor-enabled)
  (ok (var-get predictor-enabled))
)
