;; Cold Chain Monitor - Vaccine Temperature Monitoring System
;; Monitor storage temperatures, alert to excursions, document corrective actions,
;; assess vaccine viability, and prevent waste

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-temperature (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-alert-not-active (err u106))

;; Temperature thresholds (in tenths of degrees Celsius)
(define-constant min-temp-standard 20)  ;; 2.0C
(define-constant max-temp-standard 80)  ;; 8.0C
(define-constant min-temp-freezer -500) ;; -50.0C
(define-constant max-temp-freezer -150) ;; -15.0C

;; Data Variables
(define-data-var storage-unit-nonce uint u0)
(define-data-var temperature-record-nonce uint u0)
(define-data-var alert-nonce uint u0)
(define-data-var corrective-action-nonce uint u0)
(define-data-var vaccine-batch-nonce uint u0)

;; Data Maps

;; Storage Units Registry
(define-map storage-units
  { unit-id: uint }
  {
    location: (string-ascii 100),
    unit-type: (string-ascii 20),
    min-temp: int,
    max-temp: int,
    active: bool,
    operator: principal,
    last-calibration: uint
  }
)

;; Temperature Records
(define-map temperature-records
  { record-id: uint }
  {
    unit-id: uint,
    temperature: int,
    timestamp: uint,
    recorded-by: principal,
    is-excursion: bool,
    notes: (string-ascii 200)
  }
)

;; Excursion Alerts
(define-map excursion-alerts
  { alert-id: uint }
  {
    unit-id: uint,
    record-id: uint,
    temperature: int,
    severity: (string-ascii 20),
    status: (string-ascii 20),
    created-at: uint,
    resolved-at: (optional uint),
    resolved-by: (optional principal)
  }
)

;; Corrective Actions
(define-map corrective-actions
  { action-id: uint }
  {
    alert-id: uint,
    action-type: (string-ascii 50),
    description: (string-ascii 500),
    taken-by: principal,
    timestamp: uint,
    effective: bool
  }
)

;; Vaccine Batches
(define-map vaccine-batches
  { batch-id: uint }
  {
    batch-number: (string-ascii 50),
    unit-id: uint,
    manufacturer: (string-ascii 100),
    expiry-date: uint,
    quantity: uint,
    viability-status: (string-ascii 20),
    last-assessment: uint,
    disposition: (string-ascii 20)
  }
)

;; Authorized Operators
(define-map authorized-operators
  { operator: principal }
  { authorized: bool, role: (string-ascii 20) }
)

;; Unit Temperature History (tracks latest record per unit)
(define-map unit-latest-record
  { unit-id: uint }
  { record-id: uint, temperature: int, timestamp: uint }
)

;; Alert Counter per Unit
(define-map unit-alert-count
  { unit-id: uint }
  { total-alerts: uint, active-alerts: uint }
)

;; Private Functions

(define-private (is-temperature-in-range (temp int) (min-temp int) (max-temp int))
  (and (>= temp min-temp) (<= temp max-temp))
)

(define-private (calculate-severity (temp int) (min-temp int) (max-temp int))
  (let
    (
      (deviation (if (< temp min-temp)
                    (- min-temp temp)
                    (if (> temp max-temp)
                       (- temp max-temp)
                       0)))
    )
    (if (>= deviation 50)
      "critical"
      (if (>= deviation 20)
        "high"
        "medium"))
  )
)

;; Public Functions

;; Admin Functions

(define-public (authorize-operator (operator principal) (role (string-ascii 20)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-operators
      { operator: operator }
      { authorized: true, role: role }
    ))
  )
)

(define-public (revoke-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-operators
      { operator: operator }
      { authorized: false, role: "" }
    ))
  )
)

;; Storage Unit Management

(define-public (register-storage-unit
    (location (string-ascii 100))
    (unit-type (string-ascii 20))
    (min-temp int)
    (max-temp int))
  (let
    (
      (new-unit-id (+ (var-get storage-unit-nonce) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (< min-temp max-temp) err-invalid-temperature)
    (var-set storage-unit-nonce new-unit-id)
    (ok (map-set storage-units
      { unit-id: new-unit-id }
      {
        location: location,
        unit-type: unit-type,
        min-temp: min-temp,
        max-temp: max-temp,
        active: true,
        operator: tx-sender,
        last-calibration: block-height
      }
    ))
  )
)

(define-public (update-storage-unit-status (unit-id uint) (active bool))
  (let
    (
      (unit (unwrap! (map-get? storage-units { unit-id: unit-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set storage-units
      { unit-id: unit-id }
      (merge unit { active: active })
    ))
  )
)

;; Temperature Recording

(define-public (record-temperature
    (unit-id uint)
    (temperature int)
    (notes (string-ascii 200)))
  (let
    (
      (unit (unwrap! (map-get? storage-units { unit-id: unit-id }) err-not-found))
      (new-record-id (+ (var-get temperature-record-nonce) u1))
      (is-excursion (not (is-temperature-in-range temperature (get min-temp unit) (get max-temp unit))))
      (operator-data (map-get? authorized-operators { operator: tx-sender }))
    )
    (asserts! (get active unit) err-invalid-status)
    (asserts!
      (or (is-eq tx-sender contract-owner)
          (is-eq tx-sender (get operator unit))
          (match operator-data op-data (get authorized op-data) false))
      err-unauthorized)
    
    (var-set temperature-record-nonce new-record-id)
    
    ;; Store temperature record
    (map-set temperature-records
      { record-id: new-record-id }
      {
        unit-id: unit-id,
        temperature: temperature,
        timestamp: block-height,
        recorded-by: tx-sender,
        is-excursion: is-excursion,
        notes: notes
      }
    )
    
    ;; Update latest record for unit
    (map-set unit-latest-record
      { unit-id: unit-id }
      { record-id: new-record-id, temperature: temperature, timestamp: block-height }
    )
    
    ;; Create alert if excursion detected
    (if is-excursion
      (begin
        (unwrap! (create-excursion-alert unit-id new-record-id temperature (get min-temp unit) (get max-temp unit)) err-invalid-status)
        true
      )
      true
    )
    
    (ok new-record-id)
  )
)

;; Alert Management

(define-private (create-excursion-alert (unit-id uint) (record-id uint) (temperature int) (min-temp int) (max-temp int))
  (let
    (
      (new-alert-id (+ (var-get alert-nonce) u1))
      (severity (calculate-severity temperature min-temp max-temp))
      (alert-count-data (default-to { total-alerts: u0, active-alerts: u0 }
                                     (map-get? unit-alert-count { unit-id: unit-id })))
    )
    (var-set alert-nonce new-alert-id)
    
    ;; Create alert
    (map-set excursion-alerts
      { alert-id: new-alert-id }
      {
        unit-id: unit-id,
        record-id: record-id,
        temperature: temperature,
        severity: severity,
        status: "active",
        created-at: block-height,
        resolved-at: none,
        resolved-by: none
      }
    )
    
    ;; Update alert count
    (map-set unit-alert-count
      { unit-id: unit-id }
      {
        total-alerts: (+ (get total-alerts alert-count-data) u1),
        active-alerts: (+ (get active-alerts alert-count-data) u1)
      }
    )
    
    (ok new-alert-id)
  )
)

(define-public (resolve-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? excursion-alerts { alert-id: alert-id }) err-not-found))
      (operator-data (map-get? authorized-operators { operator: tx-sender }))
      (alert-count-data (unwrap! (map-get? unit-alert-count { unit-id: (get unit-id alert) }) err-not-found))
    )
    (asserts! (is-eq (get status alert) "active") err-alert-not-active)
    (asserts!
      (or (is-eq tx-sender contract-owner)
          (match operator-data op-data (get authorized op-data) false))
      err-unauthorized)
    
    ;; Update alert status
    (map-set excursion-alerts
      { alert-id: alert-id }
      (merge alert {
        status: "resolved",
        resolved-at: (some block-height),
        resolved-by: (some tx-sender)
      })
    )
    
    ;; Update alert count
    (map-set unit-alert-count
      { unit-id: (get unit-id alert) }
      (merge alert-count-data {
        active-alerts: (- (get active-alerts alert-count-data) u1)
      })
    )
    
    (ok true)
  )
)

;; Corrective Action Documentation

(define-public (document-corrective-action
    (alert-id uint)
    (action-type (string-ascii 50))
    (description (string-ascii 500))
    (effective bool))
  (let
    (
      (alert (unwrap! (map-get? excursion-alerts { alert-id: alert-id }) err-not-found))
      (new-action-id (+ (var-get corrective-action-nonce) u1))
      (operator-data (map-get? authorized-operators { operator: tx-sender }))
    )
    (asserts!
      (or (is-eq tx-sender contract-owner)
          (match operator-data op-data (get authorized op-data) false))
      err-unauthorized)
    
    (var-set corrective-action-nonce new-action-id)
    
    (ok (map-set corrective-actions
      { action-id: new-action-id }
      {
        alert-id: alert-id,
        action-type: action-type,
        description: description,
        taken-by: tx-sender,
        timestamp: block-height,
        effective: effective
      }
    ))
  )
)

;; Vaccine Batch Management

(define-public (register-vaccine-batch
    (batch-number (string-ascii 50))
    (unit-id uint)
    (manufacturer (string-ascii 100))
    (expiry-date uint)
    (quantity uint))
  (let
    (
      (unit (unwrap! (map-get? storage-units { unit-id: unit-id }) err-not-found))
      (new-batch-id (+ (var-get vaccine-batch-nonce) u1))
      (operator-data (map-get? authorized-operators { operator: tx-sender }))
    )
    (asserts! (get active unit) err-invalid-status)
    (asserts!
      (or (is-eq tx-sender contract-owner)
          (match operator-data op-data (get authorized op-data) false))
      err-unauthorized)
    
    (var-set vaccine-batch-nonce new-batch-id)
    
    (ok (map-set vaccine-batches
      { batch-id: new-batch-id }
      {
        batch-number: batch-number,
        unit-id: unit-id,
        manufacturer: manufacturer,
        expiry-date: expiry-date,
        quantity: quantity,
        viability-status: "viable",
        last-assessment: block-height,
        disposition: "approved"
      }
    ))
  )
)

(define-public (update-batch-viability
    (batch-id uint)
    (viability-status (string-ascii 20))
    (disposition (string-ascii 20)))
  (let
    (
      (batch (unwrap! (map-get? vaccine-batches { batch-id: batch-id }) err-not-found))
      (operator-data (map-get? authorized-operators { operator: tx-sender }))
    )
    (asserts!
      (or (is-eq tx-sender contract-owner)
          (match operator-data op-data (get authorized op-data) false))
      err-unauthorized)
    
    (ok (map-set vaccine-batches
      { batch-id: batch-id }
      (merge batch {
        viability-status: viability-status,
        disposition: disposition,
        last-assessment: block-height
      })
    ))
  )
)

;; Read-only Functions

(define-read-only (get-storage-unit (unit-id uint))
  (map-get? storage-units { unit-id: unit-id })
)

(define-read-only (get-temperature-record (record-id uint))
  (map-get? temperature-records { record-id: record-id })
)

(define-read-only (get-excursion-alert (alert-id uint))
  (map-get? excursion-alerts { alert-id: alert-id })
)

(define-read-only (get-corrective-action (action-id uint))
  (map-get? corrective-actions { action-id: action-id })
)

(define-read-only (get-vaccine-batch (batch-id uint))
  (map-get? vaccine-batches { batch-id: batch-id })
)

(define-read-only (get-latest-temperature (unit-id uint))
  (map-get? unit-latest-record { unit-id: unit-id })
)

(define-read-only (get-unit-alert-stats (unit-id uint))
  (map-get? unit-alert-count { unit-id: unit-id })
)

(define-read-only (is-operator-authorized (operator principal))
  (match (map-get? authorized-operators { operator: operator })
    op-data (get authorized op-data)
    false
  )
)

(define-read-only (get-contract-stats)
  (ok {
    total-units: (var-get storage-unit-nonce),
    total-records: (var-get temperature-record-nonce),
    total-alerts: (var-get alert-nonce),
    total-actions: (var-get corrective-action-nonce),
    total-batches: (var-get vaccine-batch-nonce)
  })
)


;; title: cold-chain-monitor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

