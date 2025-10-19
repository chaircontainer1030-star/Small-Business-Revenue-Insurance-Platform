;; Business Activity Oracle Contract
;; This contract serves as the primary data ingestion and validation layer
;; for the Small Business Revenue Insurance Platform

;; Constants
(define-constant ERR-UNAUTHORIZED u100)
(define-constant ERR-INVALID-DATA u101)
(define-constant ERR-DATA-SOURCE-NOT-FOUND u102)
(define-constant ERR-INVALID-BUSINESS-ID u103)
(define-constant ERR-INSUFFICIENT-BALANCE u104)
(define-constant ERR-ORACLE-PAUSED u105)
(define-constant ERR-INVALID-BASELINE u106)
(define-constant ERR-DATA-TOO-OLD u107)

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-DATA-POINTS u30) ;; Minimum data points for baseline calculation
(define-constant MAX-DATA-AGE u86400) ;; 24 hours in seconds
(define-constant BASELINE-PERIOD u30) ;; 30 days for baseline calculation

;; Data Variables
(define-data-var oracle-paused bool false)
(define-data-var next-business-id uint u1)
(define-data-var next-data-source-id uint u1)
(define-data-var data-submission-fee uint u1000) ;; Fee in microSTX

;; Data Structures
(define-map businesses
  uint ;; business-id
  {
    owner: principal,
    name: (string-ascii 100),
    location: (string-ascii 200),
    business-type: (string-ascii 50),
    created-at: uint,
    active: bool,
    revenue-baseline: uint,
    traffic-baseline: uint,
    baseline-updated-at: uint
  }
)

(define-map data-sources
  uint ;; data-source-id
  {
    business-id: uint,
    source-type: (string-ascii 20), ;; "POS", "TRAFFIC", "MANUAL"
    source-name: (string-ascii 100),
    api-endpoint: (string-ascii 200),
    created-at: uint,
    active: bool,
    last-update: uint,
    validation-key: (buff 32)
  }
)

(define-map business-activity-data
  { business-id: uint, timestamp: uint }
  {
    revenue-amount: uint,
    customer-count: uint,
    foot-traffic: uint,
    data-source-id: uint,
    submitted-by: principal,
    validated: bool,
    validation-score: uint ;; 0-100
  }
)

(define-map daily-aggregates
  { business-id: uint, date: uint } ;; date as YYYY-MM-DD integer
  {
    total-revenue: uint,
    total-customers: uint,
    total-traffic: uint,
    data-points: uint,
    average-validation-score: uint
  }
)

(define-map business-owners
  principal
  (list 10 uint) ;; List of business IDs owned
)

;; Authorization Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-business-owner (business-id uint))
  (match (map-get? businesses business-id)
    business (is-eq tx-sender (get owner business))
    false
  )
)

(define-private (is-oracle-active)
  (not (var-get oracle-paused))
)

;; Business Registration Functions
(define-public (register-business
  (name (string-ascii 100))
  (location (string-ascii 200))
  (business-type (string-ascii 50))
)
  (let
    (
      (business-id (var-get next-business-id))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (is-oracle-active) (err ERR-ORACLE-PAUSED))
    (asserts! (> (len name) u0) (err ERR-INVALID-DATA))
    (asserts! (> (len location) u0) (err ERR-INVALID-DATA))
    
    ;; Create business record
    (map-set businesses business-id
      {
        owner: tx-sender,
        name: name,
        location: location,
        business-type: business-type,
        created-at: current-time,
        active: true,
        revenue-baseline: u0,
        traffic-baseline: u0,
        baseline-updated-at: u0
      }
    )
    
    ;; Update business owner mapping
    (match (map-get? business-owners tx-sender)
      existing-list (map-set business-owners tx-sender
        (unwrap-panic (as-max-len? (append existing-list business-id) u10))
      )
      (map-set business-owners tx-sender (list business-id))
    )
    
    ;; Increment counter
    (var-set next-business-id (+ business-id u1))
    (ok business-id)
  )
)

;; Data Source Management
(define-public (register-data-source
  (business-id uint)
  (source-type (string-ascii 20))
  (source-name (string-ascii 100))
  (api-endpoint (string-ascii 200))
  (validation-key (buff 32))
)
  (let
    (
      (data-source-id (var-get next-data-source-id))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (is-oracle-active) (err ERR-ORACLE-PAUSED))
    (asserts! (is-business-owner business-id) (err ERR-UNAUTHORIZED))
    (asserts! (is-some (map-get? businesses business-id)) (err ERR-INVALID-BUSINESS-ID))
    
    (map-set data-sources data-source-id
      {
        business-id: business-id,
        source-type: source-type,
        source-name: source-name,
        api-endpoint: api-endpoint,
        created-at: current-time,
        active: true,
        last-update: u0,
        validation-key: validation-key
      }
    )
    
    (var-set next-data-source-id (+ data-source-id u1))
    (ok data-source-id)
  )
)

;; Data Submission Functions
(define-public (submit-activity-data
  (business-id uint)
  (timestamp uint)
  (revenue-amount uint)
  (customer-count uint)
  (foot-traffic uint)
  (data-source-id uint)
)
  (let
    (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (data-age (- current-time timestamp))
      (fee (var-get data-submission-fee))
    )
    (asserts! (is-oracle-active) (err ERR-ORACLE-PAUSED))
    (asserts! (is-some (map-get? businesses business-id)) (err ERR-INVALID-BUSINESS-ID))
    (asserts! (is-some (map-get? data-sources data-source-id)) (err ERR-DATA-SOURCE-NOT-FOUND))
    (asserts! (<= data-age MAX-DATA-AGE) (err ERR-DATA-TOO-OLD))
    (asserts! (> timestamp u0) (err ERR-INVALID-DATA))
    
    ;; Charge submission fee
    (try! (stx-transfer? fee tx-sender CONTRACT-OWNER))
    
    ;; Store activity data
    (map-set business-activity-data
      { business-id: business-id, timestamp: timestamp }
      {
        revenue-amount: revenue-amount,
        customer-count: customer-count,
        foot-traffic: foot-traffic,
        data-source-id: data-source-id,
        submitted-by: tx-sender,
        validated: false,
        validation-score: u0
      }
    )
    
    ;; Update data source last update time
    (match (map-get? data-sources data-source-id)
      source-info (map-set data-sources data-source-id
        (merge source-info { last-update: current-time })
      )
      false
    )
    
    ;; Update daily aggregates
    (update-daily-aggregates business-id timestamp revenue-amount customer-count foot-traffic)
    
    (ok true)
  )
)

;; Helper function to update daily aggregates
(define-private (update-daily-aggregates
  (business-id uint)
  (timestamp uint)
  (revenue uint)
  (customers uint)
  (traffic uint)
)
  (let
    (
      (date (/ timestamp u86400)) ;; Convert to days since epoch
      (data-key { business-id: business-id, date: date })
    )
    (match (map-get? daily-aggregates data-key)
      existing-data (map-set daily-aggregates data-key
        {
          total-revenue: (+ (get total-revenue existing-data) revenue),
          total-customers: (+ (get total-customers existing-data) customers),
          total-traffic: (+ (get total-traffic existing-data) traffic),
          data-points: (+ (get data-points existing-data) u1),
          average-validation-score: (get average-validation-score existing-data)
        }
      )
      (map-set daily-aggregates data-key
        {
          total-revenue: revenue,
          total-customers: customers,
          total-traffic: traffic,
          data-points: u1,
          average-validation-score: u0
        }
      )
    )
    true
  )
)

;; Baseline Calculation Functions
(define-public (calculate-baseline (business-id uint))
  (let
    (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (baseline-start (- current-time (* BASELINE-PERIOD u86400)))
    )
    (asserts! (is-oracle-active) (err ERR-ORACLE-PAUSED))
    (asserts! (is-business-owner business-id) (err ERR-UNAUTHORIZED))
    (asserts! (is-some (map-get? businesses business-id)) (err ERR-INVALID-BUSINESS-ID))
    
    (let
      (
        (baseline-data (calculate-business-baseline business-id baseline-start current-time))
        (revenue-baseline (get revenue baseline-data))
        (traffic-baseline (get traffic baseline-data))
      )
      (asserts! (> revenue-baseline u0) (err ERR-INVALID-BASELINE))
      
      ;; Update business baseline
      (match (map-get? businesses business-id)
        business-info (map-set businesses business-id
          (merge business-info
            {
              revenue-baseline: revenue-baseline,
              traffic-baseline: traffic-baseline,
              baseline-updated-at: current-time
            }
          )
        )
        false
      )
      (ok { revenue: revenue-baseline, traffic: traffic-baseline })
    )
  )
)

;; Helper function for baseline calculation
(define-private (calculate-business-baseline (business-id uint) (start-time uint) (end-time uint))
  ;; Simplified baseline calculation - in production, this would aggregate historical data
  { revenue: u10000, traffic: u100 } ;; Mock baseline values
)

;; Data Validation Functions
(define-public (validate-data
  (business-id uint)
  (timestamp uint)
  (validation-score uint)
)
  (let
    (
      (data-key { business-id: business-id, timestamp: timestamp })
    )
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (asserts! (<= validation-score u100) (err ERR-INVALID-DATA))
    
    (match (map-get? business-activity-data data-key)
      activity-data (map-set business-activity-data data-key
        (merge activity-data
          {
            validated: true,
            validation-score: validation-score
          }
        )
      )
      false
    )
    (ok true)
  )
)

;; Read-only Functions
(define-read-only (get-business-info (business-id uint))
  (map-get? businesses business-id)
)

(define-read-only (get-data-source-info (data-source-id uint))
  (map-get? data-sources data-source-id)
)

(define-read-only (get-activity-data (business-id uint) (timestamp uint))
  (map-get? business-activity-data { business-id: business-id, timestamp: timestamp })
)

(define-read-only (get-daily-aggregate (business-id uint) (date uint))
  (map-get? daily-aggregates { business-id: business-id, date: date })
)

(define-read-only (get-business-baseline (business-id uint))
  (match (map-get? businesses business-id)
    business-info (some {
      revenue-baseline: (get revenue-baseline business-info),
      traffic-baseline: (get traffic-baseline business-info),
      last-updated: (get baseline-updated-at business-info)
    })
    none
  )
)

(define-read-only (get-user-businesses (user principal))
  (default-to (list) (map-get? business-owners user))
)

;; Administrative Functions
(define-public (pause-oracle)
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set oracle-paused true)
    (ok true)
  )
)

(define-public (resume-oracle)
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set oracle-paused false)
    (ok true)
  )
)

(define-public (set-submission-fee (new-fee uint))
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set data-submission-fee new-fee)
    (ok true)
  )
)

(define-public (deactivate-business (business-id uint))
  (begin
    (asserts! (is-business-owner business-id) (err ERR-UNAUTHORIZED))
    (match (map-get? businesses business-id)
      business-info (map-set businesses business-id
        (merge business-info { active: false })
      )
      false
    )
    (ok true)
  )
)

;; Emergency withdrawal function
(define-public (emergency-withdraw (amount uint) (recipient principal))
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (stx-transfer? amount (as-contract tx-sender) recipient)
  )
)

;; title: business-activity-oracle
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

