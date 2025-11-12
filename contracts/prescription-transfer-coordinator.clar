;; Prescription Transfer Coordinator Smart Contract
;; Facilitates secure prescription transfers between pharmacies with verification and tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-not-found (err u101))
(define-constant err-invalid-status (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-pharmacy (err u104))
(define-constant err-invalid-patient (err u105))
(define-constant err-invalid-medication (err u106))
(define-constant err-transfer-locked (err u107))

;; Transfer status codes
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-completed u3)
(define-constant status-cancelled u4)
(define-constant status-rejected u5)

;; Data Variables
(define-data-var transfer-counter uint u0)
(define-data-var pharmacy-counter uint u0)

;; Data Maps

;; Pharmacy registry - stores authorized pharmacies
(define-map pharmacies
  principal
  {
    pharmacy-id: uint,
    name: (string-ascii 100),
    license-number: (string-ascii 50),
    is-active: bool,
    registered-at: uint
  }
)

;; Transfer records - main data structure for prescription transfers
(define-map transfers
  uint
  {
    patient: principal,
    originating-pharmacy: principal,
    receiving-pharmacy: principal,
    medication-name: (string-ascii 100),
    dosage: (string-ascii 50),
    quantity: uint,
    refills-remaining: uint,
    prescriber-name: (string-ascii 100),
    ndc-code: (string-ascii 20),
    status: uint,
    initiated-at: uint,
    completed-at: (optional uint),
    notes: (string-ascii 500)
  }
)

;; Patient authorizations - tracks which pharmacies patients have authorized
(define-map patient-authorizations
  { patient: principal, pharmacy: principal }
  { authorized: bool, authorized-at: uint }
)

;; Transfer history - tracks all transfers for a patient
(define-map patient-transfer-history
  { patient: principal, transfer-id: uint }
  bool
)

;; Pharmacy transfer counts - analytics
(define-map pharmacy-transfer-stats
  principal
  { sent: uint, received: uint }
)

;; Public Functions

;; Register a new pharmacy in the system
(define-public (register-pharmacy (pharmacy principal) (name (string-ascii 100)) (license-number (string-ascii 50)))
  (let
    (
      (pharmacy-id (+ (var-get pharmacy-counter) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (asserts! (is-none (map-get? pharmacies pharmacy)) err-already-exists)
    
    (map-set pharmacies pharmacy
      {
        pharmacy-id: pharmacy-id,
        name: name,
        license-number: license-number,
        is-active: true,
        registered-at: block-height
      }
    )
    (var-set pharmacy-counter pharmacy-id)
    (ok pharmacy-id)
  )
)

;; Deactivate a pharmacy
(define-public (deactivate-pharmacy (pharmacy principal))
  (let
    (
      (pharmacy-data (unwrap! (map-get? pharmacies pharmacy) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    
    (map-set pharmacies pharmacy
      (merge pharmacy-data { is-active: false })
    )
    (ok true)
  )
)

;; Patient authorizes a pharmacy to transfer their prescriptions
(define-public (authorize-pharmacy (pharmacy principal))
  (begin
    (asserts! (is-some (map-get? pharmacies pharmacy)) err-invalid-pharmacy)
    
    (map-set patient-authorizations
      { patient: tx-sender, pharmacy: pharmacy }
      { authorized: true, authorized-at: block-height }
    )
    (ok true)
  )
)

;; Revoke pharmacy authorization
(define-public (revoke-pharmacy-authorization (pharmacy principal))
  (begin
    (map-set patient-authorizations
      { patient: tx-sender, pharmacy: pharmacy }
      { authorized: false, authorized-at: block-height }
    )
    (ok true)
  )
)

;; Initiate a prescription transfer
(define-public (initiate-transfer
  (patient principal)
  (receiving-pharmacy principal)
  (medication-name (string-ascii 100))
  (dosage (string-ascii 50))
  (quantity uint)
  (refills-remaining uint)
  (prescriber-name (string-ascii 100))
  (ndc-code (string-ascii 20))
  (notes (string-ascii 500)))
  (let
    (
      (transfer-id (+ (var-get transfer-counter) u1))
      (originating-pharmacy tx-sender)
      (originating-pharmacy-data (unwrap! (map-get? pharmacies originating-pharmacy) err-invalid-pharmacy))
      (receiving-pharmacy-data (unwrap! (map-get? pharmacies receiving-pharmacy) err-invalid-pharmacy))
    )
    ;; Validations
    (asserts! (get is-active originating-pharmacy-data) err-invalid-pharmacy)
    (asserts! (get is-active receiving-pharmacy-data) err-invalid-pharmacy)
    (asserts! (> quantity u0) err-invalid-medication)
    (asserts! (> (len medication-name) u0) err-invalid-medication)
    
    ;; Create transfer record
    (map-set transfers transfer-id
      {
        patient: patient,
        originating-pharmacy: originating-pharmacy,
        receiving-pharmacy: receiving-pharmacy,
        medication-name: medication-name,
        dosage: dosage,
        quantity: quantity,
        refills-remaining: refills-remaining,
        prescriber-name: prescriber-name,
        ndc-code: ndc-code,
        status: status-pending,
        initiated-at: block-height,
        completed-at: none,
        notes: notes
      }
    )
    
    ;; Update counters and history
    (map-set patient-transfer-history
      { patient: patient, transfer-id: transfer-id }
      true
    )
    
    (var-set transfer-counter transfer-id)
    (update-pharmacy-stats originating-pharmacy receiving-pharmacy)
    (ok transfer-id)
  )
)

;; Receiving pharmacy approves the transfer
(define-public (approve-transfer (transfer-id uint))
  (let
    (
      (transfer (unwrap! (map-get? transfers transfer-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get receiving-pharmacy transfer)) err-not-authorized)
    (asserts! (is-eq (get status transfer) status-pending) err-invalid-status)
    
    (map-set transfers transfer-id
      (merge transfer { status: status-approved })
    )
    (ok true)
  )
)

;; Complete the transfer
(define-public (complete-transfer (transfer-id uint))
  (let
    (
      (transfer (unwrap! (map-get? transfers transfer-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get receiving-pharmacy transfer)) err-not-authorized)
    (asserts! (is-eq (get status transfer) status-approved) err-invalid-status)
    
    (map-set transfers transfer-id
      (merge transfer 
        { 
          status: status-completed,
          completed-at: (some block-height)
        }
      )
    )
    (ok true)
  )
)

;; Cancel a transfer (by originating pharmacy or patient)
(define-public (cancel-transfer (transfer-id uint))
  (let
    (
      (transfer (unwrap! (map-get? transfers transfer-id) err-not-found))
    )
    (asserts! 
      (or 
        (is-eq tx-sender (get originating-pharmacy transfer))
        (is-eq tx-sender (get patient transfer))
      )
      err-not-authorized
    )
    (asserts! (is-eq (get status transfer) status-pending) err-invalid-status)
    
    (map-set transfers transfer-id
      (merge transfer { status: status-cancelled })
    )
    (ok true)
  )
)

;; Reject a transfer (by receiving pharmacy)
(define-public (reject-transfer (transfer-id uint) (rejection-notes (string-ascii 500)))
  (let
    (
      (transfer (unwrap! (map-get? transfers transfer-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get receiving-pharmacy transfer)) err-not-authorized)
    (asserts! (is-eq (get status transfer) status-pending) err-invalid-status)
    
    (map-set transfers transfer-id
      (merge transfer 
        { 
          status: status-rejected,
          notes: rejection-notes
        }
      )
    )
    (ok true)
  )
)

;; Read-only functions

;; Get transfer details
(define-read-only (get-transfer (transfer-id uint))
  (ok (map-get? transfers transfer-id))
)

;; Get pharmacy details
(define-read-only (get-pharmacy (pharmacy principal))
  (ok (map-get? pharmacies pharmacy))
)

;; Check if patient has authorized a pharmacy
(define-read-only (is-pharmacy-authorized (patient principal) (pharmacy principal))
  (match (map-get? patient-authorizations { patient: patient, pharmacy: pharmacy })
    auth (ok (get authorized auth))
    (ok false)
  )
)

;; Get pharmacy transfer statistics
(define-read-only (get-pharmacy-stats (pharmacy principal))
  (ok (map-get? pharmacy-transfer-stats pharmacy))
)

;; Get transfer status
(define-read-only (get-transfer-status (transfer-id uint))
  (match (map-get? transfers transfer-id)
    transfer (ok (get status transfer))
    err-not-found
  )
)

;; Verify if a transfer belongs to a patient
(define-read-only (verify-patient-transfer (patient principal) (transfer-id uint))
  (ok (default-to false (map-get? patient-transfer-history { patient: patient, transfer-id: transfer-id })))
)

;; Private functions

;; Update pharmacy statistics
(define-private (update-pharmacy-stats (originating principal) (receiving principal))
  (begin
    ;; Update originating pharmacy stats
    (match (map-get? pharmacy-transfer-stats originating)
      stats (map-set pharmacy-transfer-stats originating
        { sent: (+ (get sent stats) u1), received: (get received stats) })
      (map-set pharmacy-transfer-stats originating
        { sent: u1, received: u0 })
    )
    ;; Update receiving pharmacy stats
    (match (map-get? pharmacy-transfer-stats receiving)
      stats (map-set pharmacy-transfer-stats receiving
        { sent: (get sent stats), received: (+ (get received stats) u1) })
      (map-set pharmacy-transfer-stats receiving
        { sent: u0, received: u1 })
    )
    true
  )
)


;; title: prescription-transfer-coordinator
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

