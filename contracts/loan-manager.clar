;; Loan Manager Smart Contract
;; Manages loan applications, creditworthiness assessment, repayments, collateral, and interest rates

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-loan-active (err u105))
(define-constant err-loan-not-active (err u106))
(define-constant err-insufficient-payment (err u107))
(define-constant err-loan-defaulted (err u108))

;; Data Variables
(define-data-var loan-id-nonce uint u0)
(define-data-var collateral-id-nonce uint u0)
(define-data-var min-credit-score uint u300)
(define-data-var base-interest-rate uint u500) ;; 5.00% in basis points

;; Data Maps
(define-map loans
  { loan-id: uint }
  {
    borrower: principal,
    lender: (optional principal),
    amount: uint,
    interest-rate: uint,
    term-blocks: uint,
    amount-repaid: uint,
    start-block: uint,
    status: (string-ascii 20),
    collateral-id: (optional uint),
    credit-score: uint
  }
)

(define-map credit-profiles
  { user: principal }
  {
    total-loans: uint,
    active-loans: uint,
    completed-loans: uint,
    defaulted-loans: uint,
    credit-score: uint,
    total-borrowed: uint,
    total-repaid: uint
  }
)

(define-map collateral-records
  { collateral-id: uint }
  {
    loan-id: uint,
    owner: principal,
    description: (string-ascii 256),
    value: uint,
    verified: bool
  }
)

(define-map repayment-schedules
  { loan-id: uint, installment: uint }
  {
    amount: uint,
    due-block: uint,
    paid: bool
  }
)

;; Private Functions
(define-private (calculate-interest-rate (credit-score uint))
  (let
    (
      (base-rate (var-get base-interest-rate))
      (risk-adjustment (if (>= credit-score u700)
                          u0
                          (if (>= credit-score u600)
                            u100
                            (if (>= credit-score u500)
                              u200
                              u400))))
    )
    (+ base-rate risk-adjustment)
  )
)

(define-private (calculate-credit-score (user principal))
  (let
    (
      (profile (default-to
        { total-loans: u0, active-loans: u0, completed-loans: u0, defaulted-loans: u0,
          credit-score: u500, total-borrowed: u0, total-repaid: u0 }
        (map-get? credit-profiles { user: user })))
      (completed (get completed-loans profile))
      (defaulted (get defaulted-loans profile))
      (total (get total-loans profile))
    )
    (if (is-eq total u0)
      u500
      (let
        (
          (completion-rate (/ (* completed u1000) total))
          (default-penalty (* defaulted u100))
        )
        (if (> default-penalty u500)
          u300
          (- (+ u500 (/ completion-rate u2)) default-penalty)
        )
      )
    )
  )
)

;; Public Functions

;; Apply for a loan
(define-public (apply-for-loan (amount uint) (term-blocks uint) (collateral-desc (string-ascii 256)) (collateral-value uint))
  (let
    (
      (new-loan-id (+ (var-get loan-id-nonce) u1))
      (new-collateral-id (+ (var-get collateral-id-nonce) u1))
      (applicant-credit-score (calculate-credit-score tx-sender))
      (interest-rate (calculate-interest-rate applicant-credit-score))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> term-blocks u0) err-invalid-amount)
    (asserts! (>= applicant-credit-score (var-get min-credit-score)) err-unauthorized)
    
    ;; Register collateral
    (map-set collateral-records
      { collateral-id: new-collateral-id }
      {
        loan-id: new-loan-id,
        owner: tx-sender,
        description: collateral-desc,
        value: collateral-value,
        verified: false
      }
    )
    
    ;; Create loan
    (map-set loans
      { loan-id: new-loan-id }
      {
        borrower: tx-sender,
        lender: none,
        amount: amount,
        interest-rate: interest-rate,
        term-blocks: term-blocks,
        amount-repaid: u0,
        start-block: block-height,
        status: "pending",
        collateral-id: (some new-collateral-id),
        credit-score: applicant-credit-score
      }
    )
    
    (var-set loan-id-nonce new-loan-id)
    (var-set collateral-id-nonce new-collateral-id)
    (ok new-loan-id)
  )
)

;; Approve and fund a loan
(define-public (approve-loan (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans { loan-id: loan-id }) err-not-found))
      (borrower (get borrower loan))
    )
    (asserts! (is-eq (get status loan) "pending") err-loan-active)
    (asserts! (not (is-eq tx-sender borrower)) err-unauthorized)
    
    (map-set loans
      { loan-id: loan-id }
      (merge loan {
        lender: (some tx-sender),
        status: "active",
        start-block: block-height
      })
    )
    
    ;; Update credit profile
    (let
      (
        (profile (default-to
          { total-loans: u0, active-loans: u0, completed-loans: u0, defaulted-loans: u0,
            credit-score: u500, total-borrowed: u0, total-repaid: u0 }
          (map-get? credit-profiles { user: borrower })))
      )
      (map-set credit-profiles
        { user: borrower }
        (merge profile {
          total-loans: (+ (get total-loans profile) u1),
          active-loans: (+ (get active-loans profile) u1),
          total-borrowed: (+ (get total-borrowed profile) (get amount loan))
        })
      )
    )
    (ok true)
  )
)

;; Make a repayment
(define-public (make-repayment (loan-id uint) (payment-amount uint))
  (let
    (
      (loan (unwrap! (map-get? loans { loan-id: loan-id }) err-not-found))
      (borrower (get borrower loan))
      (total-amount (get amount loan))
      (interest-amount (/ (* total-amount (get interest-rate loan)) u10000))
      (total-due (+ total-amount interest-amount))
      (amount-repaid (get amount-repaid loan))
      (remaining (- total-due amount-repaid))
    )
    (asserts! (is-eq tx-sender borrower) err-unauthorized)
    (asserts! (is-eq (get status loan) "active") err-loan-not-active)
    (asserts! (> payment-amount u0) err-invalid-amount)
    (asserts! (<= payment-amount remaining) err-invalid-amount)
    
    (let
      (
        (new-amount-repaid (+ amount-repaid payment-amount))
        (is-paid-off (>= new-amount-repaid total-due))
      )
      (map-set loans
        { loan-id: loan-id }
        (merge loan {
          amount-repaid: new-amount-repaid,
          status: (if is-paid-off "completed" "active")
        })
      )
      
      ;; Update credit profile if paid off
      (if is-paid-off
        (let
          (
            (profile (unwrap! (map-get? credit-profiles { user: borrower }) err-not-found))
          )
          (map-set credit-profiles
            { user: borrower }
            (merge profile {
              active-loans: (- (get active-loans profile) u1),
              completed-loans: (+ (get completed-loans profile) u1),
              total-repaid: (+ (get total-repaid profile) total-due),
              credit-score: (calculate-credit-score borrower)
            })
          )
        )
        true
      )
      (ok is-paid-off)
    )
  )
)

;; Mark loan as defaulted
(define-public (mark-default (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans { loan-id: loan-id }) err-not-found))
      (lender (unwrap! (get lender loan) err-unauthorized))
      (borrower (get borrower loan))
    )
    (asserts! (is-eq tx-sender lender) err-unauthorized)
    (asserts! (is-eq (get status loan) "active") err-loan-not-active)
    
    (map-set loans
      { loan-id: loan-id }
      (merge loan { status: "defaulted" })
    )
    
    ;; Update borrower credit profile
    (let
      (
        (profile (unwrap! (map-get? credit-profiles { user: borrower }) err-not-found))
      )
      (map-set credit-profiles
        { user: borrower }
        (merge profile {
          active-loans: (- (get active-loans profile) u1),
          defaulted-loans: (+ (get defaulted-loans profile) u1),
          credit-score: (calculate-credit-score borrower)
        })
      )
    )
    (ok true)
  )
)

;; Verify collateral
(define-public (verify-collateral (collateral-id uint))
  (let
    (
      (collateral (unwrap! (map-get? collateral-records { collateral-id: collateral-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set collateral-records
      { collateral-id: collateral-id }
      (merge collateral { verified: true })
    )
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-loan (loan-id uint))
  (ok (map-get? loans { loan-id: loan-id }))
)

(define-read-only (get-credit-profile (user principal))
  (ok (map-get? credit-profiles { user: user }))
)

(define-read-only (get-collateral (collateral-id uint))
  (ok (map-get? collateral-records { collateral-id: collateral-id }))
)

(define-read-only (get-loan-count)
  (ok (var-get loan-id-nonce))
)

(define-read-only (calculate-total-due (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans { loan-id: loan-id }) err-not-found))
      (principal-amount (get amount loan))
      (interest-amount (/ (* principal-amount (get interest-rate loan)) u10000))
    )
    (ok (+ principal-amount interest-amount))
  )
)

(define-read-only (get-remaining-balance (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans { loan-id: loan-id }) err-not-found))
      (total-due (unwrap-panic (calculate-total-due loan-id)))
      (amount-repaid (get amount-repaid loan))
    )
    (ok (- total-due amount-repaid))
  )
)


;; title: loan-manager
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

