;; Membership Manager Smart Contract
;; Manages tokenized gym memberships, facility network, check-ins, and usage tracking

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-MEMBERSHIP-NOT-FOUND (err u101))
(define-constant ERR-FACILITY-NOT-FOUND (err u102))
(define-constant ERR-ALREADY-CHECKED-IN (err u103))
(define-constant ERR-NOT-CHECKED-IN (err u104))
(define-constant ERR-MEMBERSHIP-EXPIRED (err u105))
(define-constant ERR-MEMBERSHIP-INACTIVE (err u106))
(define-constant ERR-INVALID-AMOUNT (err u107))
(define-constant ERR-ALREADY-EXISTS (err u108))
(define-constant ERR-INSUFFICIENT-CREDITS (err u109))

;; Membership status codes
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-EXPIRED u2)
(define-constant STATUS-CANCELLED u3)
(define-constant STATUS-FROZEN u4)

;; Membership tier codes
(define-constant TIER-BASIC u1)
(define-constant TIER-PREMIUM u2)
(define-constant TIER-UNLIMITED u3)

;; Data Variables
(define-data-var membership-nonce uint u0)
(define-data-var facility-nonce uint u0)
(define-data-var checkin-nonce uint u0)

;; Data Maps
(define-map memberships
  { membership-id: uint }
  {
    owner: principal,
    tier: uint,
    status: uint,
    start-block: uint,
    end-block: uint,
    total-checkins: uint,
    usage-credits: uint,
    created-at: uint
  }
)

(define-map facilities
  { facility-id: uint }
  {
    operator: principal,
    name: (string-ascii 50),
    location: (string-ascii 100),
    capacity: uint,
    current-occupancy: uint,
    cost-per-visit: uint,
    active: bool,
    total-visits: uint,
    joined-at: uint
  }
)

(define-map checkins
  { checkin-id: uint }
  {
    membership-id: uint,
    facility-id: uint,
    checkin-block: uint,
    checkout-block: uint,
    duration: uint,
    credits-used: uint,
    completed: bool
  }
)

(define-map active-sessions
  { membership-id: uint, facility-id: uint }
  { checkin-id: uint, checkin-block: uint }
)

(define-map member-by-address
  { address: principal }
  { membership-id: uint }
)

(define-map facility-by-operator
  { operator: principal }
  { facility-id: uint }
)

(define-map membership-stats
  { membership-id: uint }
  {
    total-duration: uint,
    favorite-facility: uint,
    last-checkin: uint,
    total-credits-spent: uint
  }
)

;; Private Functions
(define-private (is-membership-owner (membership-id uint) (caller principal))
  (match (map-get? memberships { membership-id: membership-id })
    membership (is-eq (get owner membership) caller)
    false
  )
)

(define-private (is-facility-operator (facility-id uint) (caller principal))
  (match (map-get? facilities { facility-id: facility-id })
    facility (is-eq (get operator facility) caller)
    false
  )
)

(define-private (is-membership-valid (membership-id uint))
  (match (map-get? memberships { membership-id: membership-id })
    membership (and
      (is-eq (get status membership) STATUS-ACTIVE)
      (or
        (is-eq (get end-block membership) u0)
        (< stacks-block-height (get end-block membership))
      )
    )
    false
  )
)

(define-private (has-active-session (membership-id uint) (facility-id uint))
  (is-some (map-get? active-sessions { membership-id: membership-id, facility-id: facility-id }))
)

;; Public Functions

;; Issue a new membership
(define-public (issue-membership
    (tier uint)
    (duration-blocks uint)
    (initial-credits uint)
  )
  (let
    (
      (new-membership-id (+ (var-get membership-nonce) u1))
      (end-block (if (> duration-blocks u0)
                    (+ stacks-block-height duration-blocks)
                    u0))
    )
    (asserts! (<= tier TIER-UNLIMITED) ERR-INVALID-AMOUNT)
    (asserts! (is-none (map-get? member-by-address { address: tx-sender })) ERR-ALREADY-EXISTS)
    
    (map-set memberships
      { membership-id: new-membership-id }
      {
        owner: tx-sender,
        tier: tier,
        status: STATUS-ACTIVE,
        start-block: stacks-block-height,
        end-block: end-block,
        total-checkins: u0,
        usage-credits: initial-credits,
        created-at: stacks-block-height
      }
    )
    
    (map-set member-by-address
      { address: tx-sender }
      { membership-id: new-membership-id }
    )
    
    (map-set membership-stats
      { membership-id: new-membership-id }
      {
        total-duration: u0,
        favorite-facility: u0,
        last-checkin: u0,
        total-credits-spent: u0
      }
    )
    
    (var-set membership-nonce new-membership-id)
    (ok new-membership-id)
  )
)

;; Register a new facility
(define-public (register-facility
    (name (string-ascii 50))
    (location (string-ascii 100))
    (capacity uint)
    (cost-per-visit uint)
  )
  (let
    (
      (new-facility-id (+ (var-get facility-nonce) u1))
    )
    (asserts! (> capacity u0) ERR-INVALID-AMOUNT)
    (asserts! (is-none (map-get? facility-by-operator { operator: tx-sender })) ERR-ALREADY-EXISTS)
    
    (map-set facilities
      { facility-id: new-facility-id }
      {
        operator: tx-sender,
        name: name,
        location: location,
        capacity: capacity,
        current-occupancy: u0,
        cost-per-visit: cost-per-visit,
        active: true,
        total-visits: u0,
        joined-at: stacks-block-height
      }
    )
    
    (map-set facility-by-operator
      { operator: tx-sender }
      { facility-id: new-facility-id }
    )
    
    (var-set facility-nonce new-facility-id)
    (ok new-facility-id)
  )
)

;; Check in to a facility
(define-public (check-in (membership-id uint) (facility-id uint))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
      (facility (unwrap! (map-get? facilities { facility-id: facility-id })
                        ERR-FACILITY-NOT-FOUND))
      (new-checkin-id (+ (var-get checkin-nonce) u1))
      (cost (get cost-per-visit facility))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-membership-valid membership-id) ERR-MEMBERSHIP-INACTIVE)
    (asserts! (get active facility) ERR-FACILITY-NOT-FOUND)
    (asserts! (not (has-active-session membership-id facility-id)) ERR-ALREADY-CHECKED-IN)
    (asserts! (< (get current-occupancy facility) (get capacity facility)) ERR-INVALID-AMOUNT)
    
    ;; Check if member has credits (unless unlimited tier)
    (if (not (is-eq (get tier membership) TIER-UNLIMITED))
      (asserts! (>= (get usage-credits membership) cost) ERR-INSUFFICIENT-CREDITS)
      true
    )
    
    ;; Create check-in record
    (map-set checkins
      { checkin-id: new-checkin-id }
      {
        membership-id: membership-id,
        facility-id: facility-id,
        checkin-block: stacks-block-height,
        checkout-block: u0,
        duration: u0,
        credits-used: cost,
        completed: false
      }
    )
    
    ;; Mark active session
    (map-set active-sessions
      { membership-id: membership-id, facility-id: facility-id }
      { checkin-id: new-checkin-id, checkin-block: stacks-block-height }
    )
    
    ;; Update facility occupancy
    (map-set facilities
      { facility-id: facility-id }
      (merge facility {
        current-occupancy: (+ (get current-occupancy facility) u1),
        total-visits: (+ (get total-visits facility) u1)
      })
    )
    
    ;; Update membership
    (map-set memberships
      { membership-id: membership-id }
      (merge membership {
        total-checkins: (+ (get total-checkins membership) u1),
        usage-credits: (if (is-eq (get tier membership) TIER-UNLIMITED)
                          (get usage-credits membership)
                          (- (get usage-credits membership) cost))
      })
    )
    
    (var-set checkin-nonce new-checkin-id)
    (ok new-checkin-id)
  )
)

;; Check out from a facility
(define-public (check-out (membership-id uint) (facility-id uint))
  (let
    (
      (session (unwrap! (map-get? active-sessions { membership-id: membership-id, facility-id: facility-id })
                       ERR-NOT-CHECKED-IN))
      (checkin-id (get checkin-id session))
      (checkin (unwrap! (map-get? checkins { checkin-id: checkin-id }) ERR-NOT-CHECKED-IN))
      (facility (unwrap! (map-get? facilities { facility-id: facility-id }) ERR-FACILITY-NOT-FOUND))
      (duration (- stacks-block-height (get checkin-block checkin)))
      (stats (unwrap! (map-get? membership-stats { membership-id: membership-id })
                     ERR-MEMBERSHIP-NOT-FOUND))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    
    ;; Update check-in record
    (map-set checkins
      { checkin-id: checkin-id }
      (merge checkin {
        checkout-block: stacks-block-height,
        duration: duration,
        completed: true
      })
    )
    
    ;; Remove active session
    (map-delete active-sessions { membership-id: membership-id, facility-id: facility-id })
    
    ;; Update facility occupancy
    (map-set facilities
      { facility-id: facility-id }
      (merge facility {
        current-occupancy: (- (get current-occupancy facility) u1)
      })
    )
    
    ;; Update stats
    (map-set membership-stats
      { membership-id: membership-id }
      (merge stats {
        total-duration: (+ (get total-duration stats) duration),
        favorite-facility: facility-id,
        last-checkin: stacks-block-height,
        total-credits-spent: (+ (get total-credits-spent stats) (get credits-used checkin))
      })
    )
    
    (ok true)
  )
)

;; Transfer membership to new owner
(define-public (transfer-membership (membership-id uint) (new-owner principal))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-membership-valid membership-id) ERR-MEMBERSHIP-INACTIVE)
    
    ;; Update membership owner
    (map-set memberships
      { membership-id: membership-id }
      (merge membership { owner: new-owner })
    )
    
    ;; Remove old owner mapping
    (map-delete member-by-address { address: tx-sender })
    
    ;; Add new owner mapping
    (map-set member-by-address
      { address: new-owner }
      { membership-id: membership-id }
    )
    
    (ok true)
  )
)

;; Cancel membership
(define-public (cancel-membership (membership-id uint))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set memberships
      { membership-id: membership-id }
      (merge membership { status: STATUS-CANCELLED })
    )
    (ok true)
  )
)

;; Renew membership
(define-public (renew-membership (membership-id uint) (additional-blocks uint))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
      (current-end (get end-block membership))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> additional-blocks u0) ERR-INVALID-AMOUNT)
    
    (map-set memberships
      { membership-id: membership-id }
      (merge membership {
        end-block: (if (is-eq current-end u0)
                     (+ stacks-block-height additional-blocks)
                     (+ current-end additional-blocks)),
        status: STATUS-ACTIVE
      })
    )
    (ok true)
  )
)

;; Add usage credits
(define-public (add-usage-credits (membership-id uint) (amount uint))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    (map-set memberships
      { membership-id: membership-id }
      (merge membership {
        usage-credits: (+ (get usage-credits membership) amount)
      })
    )
    (ok true)
  )
)

;; Freeze membership
(define-public (freeze-membership (membership-id uint))
  (let
    (
      (membership (unwrap! (map-get? memberships { membership-id: membership-id })
                          ERR-MEMBERSHIP-NOT-FOUND))
    )
    (asserts! (is-membership-owner membership-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set memberships
      { membership-id: membership-id }
      (merge membership { status: STATUS-FROZEN })
    )
    (ok true)
  )
)

;; Update facility status
(define-public (update-facility-status (facility-id uint) (active bool))
  (let
    (
      (facility (unwrap! (map-get? facilities { facility-id: facility-id })
                        ERR-FACILITY-NOT-FOUND))
    )
    (asserts! (is-facility-operator facility-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set facilities
      { facility-id: facility-id }
      (merge facility { active: active })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get membership details
(define-read-only (get-membership-details (membership-id uint))
  (ok (map-get? memberships { membership-id: membership-id }))
)

;; Get facility information
(define-read-only (get-facility-info (facility-id uint))
  (ok (map-get? facilities { facility-id: facility-id }))
)

;; Get check-in record
(define-read-only (get-checkin-record (checkin-id uint))
  (ok (map-get? checkins { checkin-id: checkin-id }))
)

;; Get active session
(define-read-only (get-active-session (membership-id uint) (facility-id uint))
  (ok (map-get? active-sessions { membership-id: membership-id, facility-id: facility-id }))
)

;; Get membership by address
(define-read-only (get-membership-by-address (address principal))
  (ok (map-get? member-by-address { address: address }))
)

;; Get facility by operator
(define-read-only (get-facility-by-operator (operator principal))
  (ok (map-get? facility-by-operator { operator: operator }))
)

;; Get membership stats
(define-read-only (get-membership-stats (membership-id uint))
  (ok (map-get? membership-stats { membership-id: membership-id }))
)

;; Check if membership is active
(define-read-only (is-membership-active (membership-id uint))
  (ok (is-membership-valid membership-id))
)

;; Get facility occupancy
(define-read-only (get-facility-occupancy (facility-id uint))
  (match (map-get? facilities { facility-id: facility-id })
    facility (ok (get current-occupancy facility))
    ERR-FACILITY-NOT-FOUND
  )
)

;; Get counters
(define-read-only (get-membership-count)
  (ok (var-get membership-nonce))
)

(define-read-only (get-facility-count)
  (ok (var-get facility-nonce))
)

(define-read-only (get-checkin-count)
  (ok (var-get checkin-nonce))
)

;; title: membership-manager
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

