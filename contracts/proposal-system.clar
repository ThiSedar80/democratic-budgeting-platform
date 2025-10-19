;; Democratic Budgeting Platform - Proposal System
;; Manages community budget proposals including submission, review, and refinement processes.
;; Tracks proposal details, estimated costs, community impact assessments, and implementation timelines.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-invalid-timeline (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-invalid-status (err u106))
(define-constant err-proposal-closed (err u107))
(define-constant err-invalid-category (err u108))

;; Proposal status constants
(define-constant status-draft u0)
(define-constant status-submitted u1)
(define-constant status-under-review u2)
(define-constant status-approved u3)
(define-constant status-rejected u4)
(define-constant status-implemented u5)

;; Category constants
(define-constant category-infrastructure u1)
(define-constant category-education u2)
(define-constant category-healthcare u3)
(define-constant category-environment u4)
(define-constant category-social-services u5)
(define-constant category-public-safety u6)
(define-constant category-community-development u7)
(define-constant category-technology u8)

;; data vars
(define-data-var proposal-id-nonce uint u0)
(define-data-var total-budget-allocated uint u0)
(define-data-var review-period-blocks uint u1440) ;; approximately 10 days
(define-data-var min-proposal-amount uint u1000) ;; minimum proposal amount
(define-data-var max-proposal-amount uint u1000000) ;; maximum proposal amount

;; data maps
(define-map proposals
  { proposal-id: uint }
  {
    submitter: principal,
    title: (string-ascii 200),
    description: (string-ascii 2000),
    requested-amount: uint,
    category: uint,
    implementation-timeline: uint,
    status: uint,
    submission-block: uint,
    review-deadline: uint,
    votes-for: uint,
    votes-against: uint,
    impact-score: uint,
    community-support: uint,
    is-active: bool
  }
)

(define-map proposal-reviews
  { proposal-id: uint, reviewer: principal }
  {
    review-score: uint,
    feedback: (string-ascii 1000),
    review-timestamp: uint,
    recommendation: uint ;; 1=approve, 2=reject, 3=needs-revision
  }
)

(define-map proposal-amendments
  { proposal-id: uint, amendment-id: uint }
  {
    amendment-type: uint,
    old-value: (string-ascii 500),
    new-value: (string-ascii 500),
    amendment-timestamp: uint,
    amended-by: principal
  }
)

(define-map user-proposal-count
  { user: principal }
  { count: uint }
)

(define-map category-budgets
  { category: uint }
  { allocated: uint, remaining: uint }
)

;; public functions

;; Submit a new proposal
(define-public (submit-proposal 
    (title (string-ascii 200))
    (description (string-ascii 2000))
    (requested-amount uint)
    (category uint)
    (implementation-timeline uint))
  (let
    (
      (proposal-id (+ (var-get proposal-id-nonce) u1))
      (current-block burn-block-height)
      (review-deadline (+ current-block (var-get review-period-blocks)))
    )
    ;; Validate inputs
    (asserts! (>= requested-amount (var-get min-proposal-amount)) err-invalid-amount)
    (asserts! (<= requested-amount (var-get max-proposal-amount)) err-invalid-amount)
    (asserts! (and (>= category category-infrastructure) (<= category category-technology)) err-invalid-category)
    (asserts! (> implementation-timeline u0) err-invalid-timeline)
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        submitter: tx-sender,
        title: title,
        description: description,
        requested-amount: requested-amount,
        category: category,
        implementation-timeline: implementation-timeline,
        status: status-submitted,
        submission-block: current-block,
        review-deadline: review-deadline,
        votes-for: u0,
        votes-against: u0,
        impact-score: u0,
        community-support: u0,
        is-active: true
      }
    )
    
    ;; Update proposal count for user
    (map-set user-proposal-count
      { user: tx-sender }
      { count: (+ (get-user-proposal-count tx-sender) u1) }
    )
    
    ;; Update proposal ID nonce
    (var-set proposal-id-nonce proposal-id)
    
    (ok proposal-id)
  )
)

;; Add a review to a proposal
(define-public (add-proposal-review 
    (proposal-id uint)
    (review-score uint)
    (feedback (string-ascii 1000))
    (recommendation uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
    )
    ;; Validate proposal exists and is under review
    (asserts! (is-eq (get status proposal) status-under-review) err-invalid-status)
    (asserts! (get is-active proposal) err-proposal-closed)
    (asserts! (and (>= recommendation u1) (<= recommendation u3)) err-invalid-status)
    (asserts! (<= review-score u100) err-invalid-amount)
    
    ;; Add review
    (map-set proposal-reviews
      { proposal-id: proposal-id, reviewer: tx-sender }
      {
        review-score: review-score,
        feedback: feedback,
        review-timestamp: burn-block-height,
        recommendation: recommendation
      }
    )
    
    (ok true)
  )
)

;; Update proposal status (admin only)
(define-public (update-proposal-status (proposal-id uint) (new-status uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-status status-implemented) err-invalid-status)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal { status: new-status })
    )
    
    ;; If approved, allocate budget
    (if (is-eq new-status status-approved)
      (begin
        (var-set total-budget-allocated 
          (+ (var-get total-budget-allocated) (get requested-amount proposal)))
        (update-category-budget (get category proposal) (get requested-amount proposal))
      )
      true
    )
    
    (ok true)
  )
)

;; Amend a proposal (by submitter only)
(define-public (amend-proposal 
    (proposal-id uint)
    (amendment-type uint)
    (old-value (string-ascii 500))
    (new-value (string-ascii 500)))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
      (amendment-id (+ (get-proposal-amendment-count proposal-id) u1))
    )
    ;; Only submitter can amend
    (asserts! (is-eq tx-sender (get submitter proposal)) err-unauthorized)
    ;; Only draft or submitted proposals can be amended
    (asserts! (or (is-eq (get status proposal) status-draft) 
                  (is-eq (get status proposal) status-submitted)) err-invalid-status)
    
    (map-set proposal-amendments
      { proposal-id: proposal-id, amendment-id: amendment-id }
      {
        amendment-type: amendment-type,
        old-value: old-value,
        new-value: new-value,
        amendment-timestamp: burn-block-height,
        amended-by: tx-sender
      }
    )
    
    (ok amendment-id)
  )
)

;; Set proposal to under review (admin only)
(define-public (set-proposal-under-review (proposal-id uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status proposal) status-submitted) err-invalid-status)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal { status: status-under-review })
    )
    
    (ok true)
  )
)

;; Close proposal (admin only)
(define-public (close-proposal (proposal-id uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal { is-active: false })
    )
    
    (ok true)
  )
)

;; read only functions

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get proposal review
(define-read-only (get-proposal-review (proposal-id uint) (reviewer principal))
  (map-get? proposal-reviews { proposal-id: proposal-id, reviewer: reviewer })
)

;; Get user proposal count
(define-read-only (get-user-proposal-count (user principal))
  (default-to u0 (get count (map-get? user-proposal-count { user: user })))
)

;; Get total proposals submitted
(define-read-only (get-total-proposals)
  (var-get proposal-id-nonce)
)

;; Get total budget allocated
(define-read-only (get-total-budget-allocated)
  (var-get total-budget-allocated)
)

;; Check if proposal is active
(define-read-only (is-proposal-active (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal (get is-active proposal)
    false
  )
)

;; Get proposals by status
(define-read-only (get-proposals-by-status (target-status uint))
  (var-get proposal-id-nonce) ;; In a real implementation, this would filter
)

;; Get proposals by category
(define-read-only (get-proposals-by-category (target-category uint))
  (var-get proposal-id-nonce) ;; In a real implementation, this would filter
)

;; Get category budget info
(define-read-only (get-category-budget (category uint))
  (map-get? category-budgets { category: category })
)

;; private functions

;; Update category budget allocation
(define-private (update-category-budget (category uint) (amount uint))
  (let
    (
      (current-budget (default-to { allocated: u0, remaining: u0 } 
                      (map-get? category-budgets { category: category })))
    )
    (map-set category-budgets
      { category: category }
      {
        allocated: (+ (get allocated current-budget) amount),
        remaining: (get remaining current-budget)
      }
    )
  )
)

;; Get proposal amendment count
(define-private (get-proposal-amendment-count (proposal-id uint))
  ;; In a real implementation, this would count amendments
  u0
)
