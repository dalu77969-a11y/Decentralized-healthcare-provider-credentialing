;; title: credential-verifier
;; version: 1.0.0
;; summary: Manages verifiable credentials for medical professionals
;; description: Issues verifiable credentials from trusted authorities, validates credential status, manages revocations, and provides instant verification API

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-data (err u103))
(define-constant err-already-revoked (err u104))
(define-constant err-expired (err u105))
(define-constant err-not-authorized-authority (err u106))
(define-constant err-already-exists (err u107))

;; Credential type constants
(define-constant cred-type-medical-license u1)
(define-constant cred-type-board-certification u2)
(define-constant cred-type-dea-registration u3)
(define-constant cred-type-hospital-privilege u4)
(define-constant cred-type-malpractice-insurance u5)

;; Credential status constants
(define-constant status-active u1)
(define-constant status-expired u2)
(define-constant status-revoked u3)
(define-constant status-suspended u4)

;; data vars
(define-data-var credential-nonce uint u0)
(define-data-var authority-nonce uint u0)
(define-data-var verification-nonce uint u0)
(define-data-var total-providers uint u0)
(define-data-var total-active-credentials uint u0)

;; data maps

;; Provider credential information
(define-map credentials
  { credential-id: uint }
  {
    provider: principal,
    credential-type: uint,
    issuing-authority: principal,
    credential-number: (string-ascii 100),
    issue-date: uint,
    expiry-date: uint,
    status: uint,
    jurisdiction: (string-ascii 50),
    specialty: (optional (string-ascii 100))
  }
)

;; Authorized credential issuers
(define-map authorized-authorities
  { authority: principal }
  {
    authority-id: uint,
    name: (string-ascii 200),
    jurisdiction: (string-ascii 50),
    is-active: bool,
    credentials-issued: uint
  }
)

;; Provider profile
(define-map provider-profiles
  { provider: principal }
  {
    name: (string-ascii 200),
    total-credentials: uint,
    active-credentials: uint,
    last-verification: uint,
    registration-date: uint
  }
)

;; Credential verification history
(define-map verification-log
  { verification-id: uint }
  {
    credential-id: uint,
    verifier: principal,
    verification-date: uint,
    result: bool
  }
)

;; Revocation records
(define-map revocations
  { credential-id: uint }
  {
    revoked-by: principal,
    revocation-date: uint,
    reason: (string-ascii 300)
  }
)

;; Provider to credentials mapping
(define-map provider-credentials
  { provider: principal, cred-index: uint }
  { credential-id: uint }
)

;; public functions

;; Register a new authorized authority (owner only)
(define-public (register-authority (authority principal) (name (string-ascii 200)) (jurisdiction (string-ascii 50)))
  (let
    (
      (authority-id (+ (var-get authority-nonce) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? authorized-authorities { authority: authority })) err-already-exists)
    
    (map-set authorized-authorities
      { authority: authority }
      {
        authority-id: authority-id,
        name: name,
        jurisdiction: jurisdiction,
        is-active: true,
        credentials-issued: u0
      }
    )
    
    (var-set authority-nonce authority-id)
    (ok authority-id)
  )
)

;; Issue a new credential
(define-public (issue-credential
    (provider principal)
    (credential-type uint)
    (credential-number (string-ascii 100))
    (expiry-date uint)
    (jurisdiction (string-ascii 50))
    (specialty (optional (string-ascii 100))))
  (let
    (
      (credential-id (+ (var-get credential-nonce) u1))
      (issuing-authority tx-sender)
      (authority-record (unwrap! (map-get? authorized-authorities { authority: issuing-authority }) err-not-authorized-authority))
      (provider-profile (default-to 
        { name: "", total-credentials: u0, active-credentials: u0, last-verification: u0, registration-date: burn-block-height }
        (map-get? provider-profiles { provider: provider })))
    )
    (asserts! (get is-active authority-record) err-unauthorized)
    (asserts! (> credential-type u0) err-invalid-data)
    (asserts! (<= credential-type u5) err-invalid-data)
    (asserts! (> expiry-date burn-block-height) err-invalid-data)
    
    ;; Create credential
    (map-set credentials
      { credential-id: credential-id }
      {
        provider: provider,
        credential-type: credential-type,
        issuing-authority: issuing-authority,
        credential-number: credential-number,
        issue-date: burn-block-height,
        expiry-date: expiry-date,
        status: status-active,
        jurisdiction: jurisdiction,
        specialty: specialty
      }
    )
    
    ;; Link credential to provider
    (map-set provider-credentials
      { provider: provider, cred-index: (get total-credentials provider-profile) }
      { credential-id: credential-id }
    )
    
    ;; Update provider profile
    (map-set provider-profiles
      { provider: provider }
      (merge provider-profile {
        total-credentials: (+ (get total-credentials provider-profile) u1),
        active-credentials: (+ (get active-credentials provider-profile) u1)
      })
    )
    
    ;; Update authority stats
    (map-set authorized-authorities
      { authority: issuing-authority }
      (merge authority-record {
        credentials-issued: (+ (get credentials-issued authority-record) u1)
      })
    )
    
    (var-set credential-nonce credential-id)
    (var-set total-active-credentials (+ (var-get total-active-credentials) u1))
    (if (is-eq (get total-credentials provider-profile) u0)
        (var-set total-providers (+ (var-get total-providers) u1))
        true)
    (ok credential-id)
  )
)

;; Verify a credential
(define-public (verify-credential (credential-id uint))
  (let
    (
      (verification-id (+ (var-get verification-nonce) u1))
      (credential (unwrap! (map-get? credentials { credential-id: credential-id }) err-not-found))
      (verifier tx-sender)
      (is-valid (and 
                  (is-eq (get status credential) status-active)
                  (> (get expiry-date credential) burn-block-height)))
    )
    ;; Log verification attempt
    (map-set verification-log
      { verification-id: verification-id }
      {
        credential-id: credential-id,
        verifier: verifier,
        verification-date: burn-block-height,
        result: is-valid
      }
    )
    
    ;; Update provider's last verification
    (match (map-get? provider-profiles { provider: (get provider credential) })
      profile (map-set provider-profiles
                { provider: (get provider credential) }
                (merge profile { last-verification: burn-block-height }))
      false)
    
    (var-set verification-nonce verification-id)
    (ok is-valid)
  )
)

;; Revoke a credential
(define-public (revoke-credential (credential-id uint) (reason (string-ascii 300)))
  (let
    (
      (credential (unwrap! (map-get? credentials { credential-id: credential-id }) err-not-found))
      (revoker tx-sender)
      (provider-profile (unwrap! (map-get? provider-profiles { provider: (get provider credential) }) err-not-found))
    )
    ;; Only issuing authority can revoke
    (asserts! (is-eq revoker (get issuing-authority credential)) err-unauthorized)
    (asserts! (is-eq (get status credential) status-active) err-already-revoked)
    
    ;; Update credential status
    (map-set credentials
      { credential-id: credential-id }
      (merge credential { status: status-revoked })
    )
    
    ;; Record revocation
    (map-set revocations
      { credential-id: credential-id }
      {
        revoked-by: revoker,
        revocation-date: burn-block-height,
        reason: reason
      }
    )
    
    ;; Update provider active credentials
    (map-set provider-profiles
      { provider: (get provider credential) }
      (merge provider-profile {
        active-credentials: (- (get active-credentials provider-profile) u1)
      })
    )
    
    (var-set total-active-credentials (- (var-get total-active-credentials) u1))
    (ok true)
  )
)

;; Update provider profile name
(define-public (update-provider-name (name (string-ascii 200)))
  (let
    (
      (provider tx-sender)
      (profile (unwrap! (map-get? provider-profiles { provider: provider }) err-not-found))
    )
    (map-set provider-profiles
      { provider: provider }
      (merge profile { name: name })
    )
    (ok true)
  )
)

;; Deactivate an authority (owner only)
(define-public (deactivate-authority (authority principal))
  (let
    (
      (authority-record (unwrap! (map-get? authorized-authorities { authority: authority }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-authorities
      { authority: authority }
      (merge authority-record { is-active: false })
    )
    (ok true)
  )
)

;; read only functions

;; Get credential details
(define-read-only (get-credential (credential-id uint))
  (map-get? credentials { credential-id: credential-id })
)

;; Get provider profile
(define-read-only (get-provider-profile (provider principal))
  (map-get? provider-profiles { provider: provider })
)

;; Get authority details
(define-read-only (get-authority (authority principal))
  (map-get? authorized-authorities { authority: authority })
)

;; Get revocation details
(define-read-only (get-revocation (credential-id uint))
  (map-get? revocations { credential-id: credential-id })
)

;; Get verification log entry
(define-read-only (get-verification-log (verification-id uint))
  (map-get? verification-log { verification-id: verification-id })
)

;; Check if credential is valid
(define-read-only (is-credential-valid (credential-id uint))
  (match (map-get? credentials { credential-id: credential-id })
    credential (ok (and 
                    (is-eq (get status credential) status-active)
                    (> (get expiry-date credential) burn-block-height)))
    err-not-found)
)

;; Get provider credential by index
(define-read-only (get-provider-credential (provider principal) (cred-index uint))
  (map-get? provider-credentials { provider: provider, cred-index: cred-index })
)

;; Check if authority is authorized
(define-read-only (is-authorized-authority (authority principal))
  (match (map-get? authorized-authorities { authority: authority })
    record (get is-active record)
    false)
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-credentials: (var-get credential-nonce),
    total-providers: (var-get total-providers),
    total-active-credentials: (var-get total-active-credentials),
    total-authorities: (var-get authority-nonce),
    total-verifications: (var-get verification-nonce)
  }
)

