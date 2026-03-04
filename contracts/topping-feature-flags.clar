;; title: topping-feature-flags
;; version: 1.0.0
;; summary: Feature flag management system inspired by pizza toppings
;; description: Each topping toggles a different feature in production, allowing granular control over feature enablement

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-FEATURE-NOT-FOUND (err u101))
(define-constant ERR-FEATURE-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-NAME (err u103))
(define-constant ERR-INVALID-DESCRIPTION (err u104))
(define-constant MAX-FEATURE-NAME-LENGTH u50)
(define-constant MAX-DESCRIPTION-LENGTH u200)
(define-constant MAX-FEATURES u100)

;; Data Variables
(define-data-var feature-count uint u0)
(define-data-var contract-paused bool false)

;; Data Maps
(define-map features
  { feature-name: (string-ascii 50) }
  {
    enabled: bool,
    description: (string-utf8 200),
    created-at: uint,
    updated-at: uint,
    toggle-count: uint,
    creator: principal
  }
)

(define-map feature-access
  { feature-name: (string-ascii 50), user: principal }
  { can-toggle: bool }
)

(define-map feature-history
  { feature-name: (string-ascii 50), sequence: uint }
  {
    enabled: bool,
    toggled-by: principal,
    toggled-at: uint
  }
)

(define-map authorized-operators
  { operator: principal }
  { authorized: bool }
)

;; Private Functions

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-operator (caller principal))
  (default-to false
    (get authorized (map-get? authorized-operators { operator: caller }))
  )
)

(define-private (can-modify (caller principal))
  (or (is-contract-owner caller) (is-authorized-operator caller))
)

(define-private (feature-exists (name (string-ascii 50)))
  (is-some (map-get? features { feature-name: name }))
)

(define-private (record-feature-history (name (string-ascii 50)) (enabled bool) (caller principal))
  (let
    (
      (feature-data (unwrap! (map-get? features { feature-name: name }) false))
      (current-toggle-count (get toggle-count feature-data))
    )
    (map-set feature-history
      { feature-name: name, sequence: current-toggle-count }
      {
        enabled: enabled,
        toggled-by: caller,
        toggled-at: stacks-block-height
      }
    )
    true
  )
)

;; Public Functions

(define-public (create-feature (name (string-ascii 50)) (description (string-utf8 200)) (initial-state bool))
  (begin
    (asserts! (can-modify tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
    (asserts! (not (feature-exists name)) ERR-FEATURE-ALREADY-EXISTS)
    (asserts! (> (len name) u0) ERR-INVALID-NAME)
    (asserts! (<= (len name) MAX-FEATURE-NAME-LENGTH) ERR-INVALID-NAME)
    (asserts! (<= (len description) MAX-DESCRIPTION-LENGTH) ERR-INVALID-DESCRIPTION)
    (asserts! (< (var-get feature-count) MAX-FEATURES) ERR-NOT-AUTHORIZED)
    
    (map-set features
      { feature-name: name }
      {
        enabled: initial-state,
        description: description,
        created-at: stacks-block-height,
        updated-at: stacks-block-height,
        toggle-count: u0,
        creator: tx-sender
      }
    )
    
    (var-set feature-count (+ (var-get feature-count) u1))
    (record-feature-history name initial-state tx-sender)
    (ok true)
  )
)

(define-public (toggle-feature (name (string-ascii 50)) (new-state bool))
  (let
    (
      (feature-data (unwrap! (map-get? features { feature-name: name }) ERR-FEATURE-NOT-FOUND))
      (current-toggle-count (get toggle-count feature-data))
    )
    (asserts! (can-modify tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
    
    (map-set features
      { feature-name: name }
      (merge feature-data {
        enabled: new-state,
        updated-at: stacks-block-height,
        toggle-count: (+ current-toggle-count u1)
      })
    )
    
    (record-feature-history name new-state tx-sender)
    (ok true)
  )
)

(define-public (update-feature-description (name (string-ascii 50)) (new-description (string-utf8 200)))
  (let
    (
      (feature-data (unwrap! (map-get? features { feature-name: name }) ERR-FEATURE-NOT-FOUND))
    )
    (asserts! (can-modify tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (<= (len new-description) MAX-DESCRIPTION-LENGTH) ERR-INVALID-DESCRIPTION)
    
    (map-set features
      { feature-name: name }
      (merge feature-data {
        description: new-description,
        updated-at: stacks-block-height
      })
    )
    (ok true)
  )
)

(define-public (grant-operator-access (operator principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-operators
      { operator: operator }
      { authorized: true }
    )
    (ok true)
  )
)

(define-public (revoke-operator-access (operator principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set authorized-operators
      { operator: operator }
      { authorized: false }
    )
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-feature (name (string-ascii 50)))
  (map-get? features { feature-name: name })
)

(define-read-only (is-feature-enabled (name (string-ascii 50)))
  (match (map-get? features { feature-name: name })
    feature-data (ok (get enabled feature-data))
    ERR-FEATURE-NOT-FOUND
  )
)

(define-read-only (get-feature-count)
  (ok (var-get feature-count))
)

(define-read-only (is-contract-paused)
  (ok (var-get contract-paused))
)

(define-read-only (get-feature-history (name (string-ascii 50)) (sequence uint))
  (map-get? feature-history { feature-name: name, sequence: sequence })
)

(define-read-only (is-operator (operator principal))
  (ok (or 
    (is-contract-owner operator)
    (is-authorized-operator operator)
  ))
)
