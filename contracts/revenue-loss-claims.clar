;; Revenue Loss Claims Contract
;; This contract automates the insurance claims process for the
;; Small Business Revenue Insurance Platform

;; Constants
(define-constant ERR-UNAUTHORIZED u200)
(define-constant ERR-POLICY-NOT-FOUND u201)
(define-constant ERR-POLICY-INACTIVE u202)
(define-constant ERR-INSUFFICIENT-PREMIUM u203)
(define-constant ERR-CLAIM-ALREADY-PROCESSED u204)
(define-constant ERR-NO-CLAIM-TRIGGER u205)
(define-constant ERR-INVALID-COVERAGE-PERIOD u206)
(define-constant ERR-PREMIUM-OVERDUE u207)
(define-constant ERR-POLICY-EXPIRED u208)
(define-constant ERR-INVALID-THRESHOLD u209)
(define-constant ERR-INSUFFICIENT-RESERVES u210)

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ORACLE-CONTRACT .business-activity-oracle)
(define-constant MIN-COVERAGE-PERIOD u30) ;; 30 days minimum
(define-constant MAX-COVERAGE-PERIOD u365) ;; 1 year maximum
(define-constant CLAIM-PROCESSING-FEE u5000) ;; Fee in microSTX
(define-constant RESERVE-FUND-RATIO u200) ;; 20% of premiums go to reserves

;; Data Variables
(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-reserves uint u0)
(define-data-var contract-paused bool false)
(define-data-var min-premium-amount uint u100000) ;; Minimum premium in microSTX

;; Data Structures
(define-map insurance-policies
  uint ;; policy-id
  {
    business-id: uint,
    policyholder: principal,
    coverage-start: uint,
    coverage-end: uint,
    premium-amount: uint,
    premium-paid-until: uint,
    revenue-threshold: uint, ;; Percentage drop that triggers claim (e.g., 50 = 50%)
    max-payout: uint,
    active: bool,
    created-at: uint,
    policy-type: (string-ascii 20) ;; "BASIC", "PREMIUM", "ENTERPRISE"
  }
)

(define-map policy-terms
  uint ;; policy-id
  {
    deductible-amount: uint,
    waiting-period: uint, ;; Days before claims can be processed
    payout-percentage: uint, ;; Percentage of losses covered (1-100)
    minimum-loss-period: uint, ;; Minimum days of losses required
    maximum-claims-per-period: uint,
    grace-period: uint ;; Days grace period for premium payments
  }
)

(define-map claims
  uint ;; claim-id
  {
    policy-id: uint,
    business-id: uint,
    claim-date: uint,
    loss-start-date: uint,
    loss-end-date: uint,
    baseline-revenue: uint,
    actual-revenue: uint,
    loss-amount: uint,
    payout-amount: uint,
    status: (string-ascii 20), ;; "PENDING", "APPROVED", "DENIED", "PAID"
    processed-by: (optional principal),
    processed-at: (optional uint),
    auto-processed: bool
  }
)

(define-map premium-payments
  { policy-id: uint, payment-date: uint }
  {
    amount: uint,
    paid-by: principal,
    covers-period-start: uint,
    covers-period-end: uint,
    transaction-id: (optional (buff 32))
  }
)

(define-map policy-statistics
  uint ;; policy-id
  {
    total-premiums-paid: uint,
    total-claims-filed: uint,
    total-payouts: uint,
    last-claim-date: uint,
    claim-frequency-score: uint ;; Risk assessment score
  }
)

(define-map business-policies
  uint ;; business-id
  (list 5 uint) ;; List of policy IDs for this business
)

;; Authorization Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-policy-holder (policy-id uint))
  (match (map-get? insurance-policies policy-id)
    policy (is-eq tx-sender (get policyholder policy))
    false
  )
)

(define-private (is-contract-active)
  (not (var-get contract-paused))
)

;; Policy Creation Functions
(define-public (create-policy
  (business-id uint)
  (coverage-period uint) ;; Duration in days
  (revenue-threshold uint) ;; Percentage drop (1-100)
  (max-payout uint)
  (policy-type (string-ascii 20))
)
  (let
    (
      (policy-id (var-get next-policy-id))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (coverage-end (+ current-time (* coverage-period u86400)))
      (premium-amount (calculate-premium coverage-period revenue-threshold max-payout))
    )
    (asserts! (is-contract-active) (err ERR-UNAUTHORIZED))
    (asserts! (>= coverage-period MIN-COVERAGE-PERIOD) (err ERR-INVALID-COVERAGE-PERIOD))
    (asserts! (<= coverage-period MAX-COVERAGE-PERIOD) (err ERR-INVALID-COVERAGE-PERIOD))
    (asserts! (and (> revenue-threshold u0) (<= revenue-threshold u100)) (err ERR-INVALID-THRESHOLD))
    (asserts! (> max-payout u0) (err ERR-INVALID-THRESHOLD))
    (asserts! (>= premium-amount (var-get min-premium-amount)) (err ERR-INSUFFICIENT-PREMIUM))
    
    ;; Verify business exists in oracle
    (asserts! (is-some (contract-call? ORACLE-CONTRACT get-business-info business-id)) (err ERR-POLICY-NOT-FOUND))
    
    ;; Create policy
    (map-set insurance-policies policy-id
      {
        business-id: business-id,
        policyholder: tx-sender,
        coverage-start: current-time,
        coverage-end: coverage-end,
        premium-amount: premium-amount,
        premium-paid-until: current-time,
        revenue-threshold: revenue-threshold,
        max-payout: max-payout,
        active: false, ;; Activated after first premium payment
        created-at: current-time,
        policy-type: policy-type
      }
    )
    
    ;; Set policy terms
    (map-set policy-terms policy-id
      (get-default-terms policy-type)
    )
    
    ;; Initialize policy statistics
    (map-set policy-statistics policy-id
      {
        total-premiums-paid: u0,
        total-claims-filed: u0,
        total-payouts: u0,
        last-claim-date: u0,
        claim-frequency-score: u0
      }
    )
    
    ;; Update business policies mapping
    (match (map-get? business-policies business-id)
      existing-policies (map-set business-policies business-id
        (unwrap-panic (as-max-len? (append existing-policies policy-id) u5))
      )
      (map-set business-policies business-id (list policy-id))
    )
    
    (var-set next-policy-id (+ policy-id u1))
    (ok policy-id)
  )
)

;; Premium calculation helper
(define-private (calculate-premium (coverage-period uint) (threshold uint) (max-payout uint))
  ;; Simplified premium calculation - in production, this would use actuarial models
  (let
    (
      (base-rate u1000) ;; Base rate per day
      (risk-multiplier (/ u100 threshold)) ;; Higher risk for lower thresholds
      (payout-factor (/ max-payout u1000000)) ;; Factor based on max payout
    )
    (* (* base-rate coverage-period) (+ risk-multiplier payout-factor))
  )
)

;; Get default terms based on policy type
(define-private (get-default-terms (policy-type (string-ascii 20)))
  (if (is-eq policy-type "BASIC")
    {
      deductible-amount: u5000,
      waiting-period: u7,
      payout-percentage: u60,
      minimum-loss-period: u3,
      maximum-claims-per-period: u2,
      grace-period: u15
    }
    (if (is-eq policy-type "PREMIUM")
      {
        deductible-amount: u2000,
        waiting-period: u3,
        payout-percentage: u80,
        minimum-loss-period: u1,
        maximum-claims-per-period: u4,
        grace-period: u30
      }
      ;; ENTERPRISE
      {
        deductible-amount: u1000,
        waiting-period: u1,
        payout-percentage: u90,
        minimum-loss-period: u1,
        maximum-claims-per-period: u6,
        grace-period: u45
      }
    )
  )
)

;; Premium Payment Functions
(define-public (pay-premium (policy-id uint) (period-days uint))
  (let
    (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (policy (unwrap! (map-get? insurance-policies policy-id) (err ERR-POLICY-NOT-FOUND)))
      (premium-per-day (/ (get premium-amount policy) 
                         (/ (- (get coverage-end policy) (get coverage-start policy)) u86400)))
      (payment-amount (* premium-per-day period-days))
      (new-paid-until (+ (get premium-paid-until policy) (* period-days u86400)))
      (reserve-amount (/ (* payment-amount RESERVE-FUND-RATIO) u1000))
    )
    (asserts! (is-policy-holder policy-id) (err ERR-UNAUTHORIZED))
    (asserts! (> period-days u0) (err ERR-INVALID-COVERAGE-PERIOD))
    
    ;; Transfer premium payment
    (try! (stx-transfer? payment-amount tx-sender (as-contract tx-sender)))
    
    ;; Allocate to reserves
    (var-set total-reserves (+ (var-get total-reserves) reserve-amount))
    
    ;; Record payment
    (map-set premium-payments
      { policy-id: policy-id, payment-date: current-time }
      {
        amount: payment-amount,
        paid-by: tx-sender,
        covers-period-start: (get premium-paid-until policy),
        covers-period-end: new-paid-until,
        transaction-id: none
      }
    )
    
    ;; Update policy
    (map-set insurance-policies policy-id
      (merge policy
        {
          premium-paid-until: new-paid-until,
          active: true
        }
      )
    )
    
    ;; Update statistics
    (match (map-get? policy-statistics policy-id)
      stats (map-set policy-statistics policy-id
        (merge stats
          { total-premiums-paid: (+ (get total-premiums-paid stats) payment-amount) }
        )
      )
      false
    )
    
    (ok true)
  )
)

;; Claims Processing Functions
(define-public (file-claim
  (policy-id uint)
  (loss-start-date uint)
  (loss-end-date uint)
)
  (let
    (
      (claim-id (var-get next-claim-id))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (policy (unwrap! (map-get? insurance-policies policy-id) (err ERR-POLICY-NOT-FOUND)))
      (terms (unwrap! (map-get? policy-terms policy-id) (err ERR-POLICY-NOT-FOUND)))
    )
    (asserts! (is-policy-holder policy-id) (err ERR-UNAUTHORIZED))
    (asserts! (get active policy) (err ERR-POLICY-INACTIVE))
    (asserts! (<= current-time (get coverage-end policy)) (err ERR-POLICY-EXPIRED))
    (asserts! (<= (get premium-paid-until policy) current-time) (err ERR-PREMIUM-OVERDUE))
    (asserts! (< loss-start-date loss-end-date) (err ERR-INVALID-COVERAGE-PERIOD))
    
    ;; Check waiting period
    (asserts! (>= (- current-time (get coverage-start policy)) (* (get waiting-period terms) u86400)) (err ERR-INVALID-COVERAGE-PERIOD))
    
    ;; Get baseline and actual revenue from oracle
    (let
      (
        (baseline-data (unwrap! (contract-call? ORACLE-CONTRACT get-business-baseline (get business-id policy)) (err ERR-POLICY-NOT-FOUND)))
        (baseline-revenue (get revenue-baseline baseline-data))
        (actual-revenue (calculate-period-revenue (get business-id policy) loss-start-date loss-end-date))
        (loss-percentage (calculate-loss-percentage baseline-revenue actual-revenue))
      )
      
      ;; Create claim record
      (map-set claims claim-id
        {
          policy-id: policy-id,
          business-id: (get business-id policy),
          claim-date: current-time,
          loss-start-date: loss-start-date,
          loss-end-date: loss-end-date,
          baseline-revenue: baseline-revenue,
          actual-revenue: actual-revenue,
          loss-amount: (if (> baseline-revenue actual-revenue) (- baseline-revenue actual-revenue) u0),
          payout-amount: u0,
          status: "PENDING",
          processed-by: none,
          processed-at: none,
          auto-processed: false
        }
      )
      
      ;; Auto-process if loss meets threshold
      (if (>= loss-percentage (get revenue-threshold policy))
        (unwrap-panic (process-claim claim-id true))
        u0
      )
      
      ;; Update policy statistics
      (match (map-get? policy-statistics policy-id)
        stats (map-set policy-statistics policy-id
          (merge stats
            {
              total-claims-filed: (+ (get total-claims-filed stats) u1),
              last-claim-date: current-time
            }
          )
        )
        false
      )
      
      (var-set next-claim-id (+ claim-id u1))
      (ok claim-id)
    )
  )
)

;; Process claim (internal)
(define-private (process-claim (claim-id uint) (auto-process bool))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) (err ERR-POLICY-NOT-FOUND)))
      (policy-id (get policy-id claim))
      (policy (unwrap! (map-get? insurance-policies policy-id) (err ERR-POLICY-NOT-FOUND)))
      (terms (unwrap! (map-get? policy-terms policy-id) (err ERR-POLICY-NOT-FOUND)))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    
    ;; Check if already processed
    (asserts! (is-eq (get status claim) "PENDING") (err ERR-CLAIM-ALREADY-PROCESSED))
    
    ;; Calculate payout
    (let
      (
        (gross-loss (get loss-amount claim))
        (deductible (get deductible-amount terms))
        (net-loss (if (> gross-loss deductible) (- gross-loss deductible) u0))
        (payout-percentage (get payout-percentage terms))
        (calculated-payout (/ (* net-loss payout-percentage) u100))
        (final-payout (if (> calculated-payout (get max-payout policy)) (get max-payout policy) calculated-payout))
      )
      
      ;; Check if we have sufficient reserves
      (asserts! (>= (var-get total-reserves) final-payout) (err ERR-INSUFFICIENT-RESERVES))
      
      ;; Update claim status
      (map-set claims claim-id
        (merge claim
          {
            payout-amount: final-payout,
            status: "APPROVED",
            processed-by: (some (if auto-process (as-contract tx-sender) tx-sender)),
            processed-at: (some current-time),
            auto-processed: auto-process
          }
        )
      )
      
      ;; Process payout if approved and amount > 0
      (if (> final-payout u0)
        (begin
          (try! (as-contract (stx-transfer? final-payout tx-sender (get policyholder policy))))
          (var-set total-reserves (- (var-get total-reserves) final-payout))
          (map-set claims claim-id (merge (unwrap-panic (map-get? claims claim-id)) { status: "PAID" }))
        )
        true
      )
      
      ;; Update policy statistics
      (match (map-get? policy-statistics policy-id)
        stats (map-set policy-statistics policy-id
          (merge stats { total-payouts: (+ (get total-payouts stats) final-payout) })
        )
        false
      )
      
      (ok final-payout)
    )
  )
)

;; Helper functions
(define-private (calculate-period-revenue (business-id uint) (start-date uint) (end-date uint))
  ;; Simplified revenue calculation - in production, this would aggregate oracle data
  u8000 ;; Mock actual revenue
)

(define-private (calculate-loss-percentage (baseline uint) (actual uint))
  (if (> baseline actual)
    (/ (* (- baseline actual) u100) baseline)
    u0
  )
)

;; Read-only Functions
(define-read-only (get-policy (policy-id uint))
  (map-get? insurance-policies policy-id)
)

(define-read-only (get-policy-terms (policy-id uint))
  (map-get? policy-terms policy-id)
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims claim-id)
)

(define-read-only (get-policy-statistics (policy-id uint))
  (map-get? policy-statistics policy-id)
)

(define-read-only (get-business-policies (business-id uint))
  (default-to (list) (map-get? business-policies business-id))
)

(define-read-only (get-contract-reserves)
  (var-get total-reserves)
)

(define-read-only (check-claim-eligibility (policy-id uint) (current-revenue uint))
  (match (map-get? insurance-policies policy-id)
    policy (let
      (
        (baseline-revenue u10000) ;; Mock baseline for read-only function
        (loss-percentage (calculate-loss-percentage baseline-revenue current-revenue))
      )
      (some {
        eligible: (>= loss-percentage (get revenue-threshold policy)),
        loss-percentage: loss-percentage,
        threshold: (get revenue-threshold policy)
      })
    )
    none
  )
)

;; Administrative Functions
(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (resume-contract)
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (set-minimum-premium (amount uint))
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (var-set min-premium-amount amount)
    (ok true)
  )
)

(define-public (manual-claim-review (claim-id uint) (approved bool))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) (err ERR-POLICY-NOT-FOUND)))
    )
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (asserts! (is-eq (get status claim) "PENDING") (err ERR-CLAIM-ALREADY-PROCESSED))
    
    (if approved
      (process-claim claim-id false)
      (begin
        (map-set claims claim-id (merge claim { status: "DENIED", processed-at: (some (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1)))) }))
        (ok u0)
      )
    )
  )
)

;; Emergency functions
(define-public (emergency-withdraw-reserves (amount uint) (recipient principal))
  (begin
    (asserts! (is-contract-owner) (err ERR-UNAUTHORIZED))
    (asserts! (<= amount (var-get total-reserves)) (err ERR-INSUFFICIENT-RESERVES))
    (var-set total-reserves (- (var-get total-reserves) amount))
    (as-contract (stx-transfer? amount tx-sender recipient))
  )
)

;; title: revenue-loss-claims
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

