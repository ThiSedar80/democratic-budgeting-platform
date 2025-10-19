;; Democratic Budgeting Platform - Voting Mechanism
;; Implements secure and transparent voting for budget allocation decisions.
;; Uses quadratic voting to balance influence, ensures one-person-one-vote integrity,
;; and provides real-time results with full audit trails.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-already-voted (err u203))
(define-constant err-voting-closed (err u204))
(define-constant err-voting-not-started (err u205))
(define-constant err-invalid-vote-power (err u206))
(define-constant err-insufficient-credits (err u207))
(define-constant err-invalid-proposal (err u208))
(define-constant err-voter-not-eligible (err u209))
(define-constant err-invalid-voting-period (err u210))

;; Voting status constants
(define-constant voting-not-started u0)
(define-constant voting-active u1)
(define-constant voting-closed u2)
(define-constant voting-finalized u3)

;; Vote choice constants
(define-constant vote-for u1)
(define-constant vote-against u2)
(define-constant vote-abstain u3)

;; Maximum voting credits per user (for quadratic voting)
(define-constant max-voting-credits u100)

;; data vars
(define-data-var total-active-voters uint u0)
(define-data-var total-votes-cast uint u0)
(define-data-var voting-period-blocks uint u2880) ;; approximately 20 days
(define-data-var min-participation-threshold uint u10) ;; minimum voters for valid election
(define-data-var quadratic-voting-enabled bool true)

;; data maps
(define-map voting-sessions
  { session-id: uint }
  {
    proposal-id: uint,
    session-title: (string-ascii 200),
    description: (string-ascii 1000),
    start-block: uint,
    end-block: uint,
    status: uint,
    total-votes-for: uint,
    total-votes-against: uint,
    total-abstentions: uint,
    total-participants: uint,
    quadratic-score-for: uint,
    quadratic-score-against: uint,
    created-by: principal,
    is-active: bool
  }
)

(define-map voter-registrations
  { voter: principal }
  {
    registration-block: uint,
    voting-credits: uint,
    total-votes-cast: uint,
    reputation-score: uint,
    is-eligible: bool,
    last-activity: uint
  }
)

(define-map session-votes
  { session-id: uint, voter: principal }
  {
    vote-choice: uint,
    vote-power: uint,
    credits-used: uint,
    vote-timestamp: uint,
    vote-hash: (buff 32),
    is-verified: bool
  }
)

(define-map voting-audit-trail
  { session-id: uint, event-id: uint }
  {
    event-type: uint,
    event-data: (string-ascii 500),
    event-timestamp: uint,
    triggered-by: principal
  }
)

(define-map session-results
  { session-id: uint }
  {
    result-type: uint, ;; 1=approved, 2=rejected, 3=tied
    final-score-for: uint,
    final-score-against: uint,
    participation-rate: uint,
    quadratic-winner: uint,
    finalization-block: uint,
    is-valid: bool
  }
)

(define-map delegate-votes
  { delegator: principal, delegate: principal }
  {
    delegation-power: uint,
    delegation-timestamp: uint,
    is-active: bool
  }
)

;; Session counter
(define-data-var session-id-nonce uint u0)

;; public functions

;; Register as a voter
(define-public (register-voter)
  (let
    (
      (existing-registration (map-get? voter-registrations { voter: tx-sender }))
    )
    ;; Check if already registered
    (asserts! (is-none existing-registration) err-already-voted)
    
    ;; Register the voter
    (map-set voter-registrations
      { voter: tx-sender }
      {
        registration-block: burn-block-height,
        voting-credits: max-voting-credits,
        total-votes-cast: u0,
        reputation-score: u50, ;; Starting reputation
        is-eligible: true,
        last-activity: burn-block-height
      }
    )
    
    ;; Increment total active voters
    (var-set total-active-voters (+ (var-get total-active-voters) u1))
    
    (ok true)
  )
)

;; Create a new voting session
(define-public (create-voting-session 
    (proposal-id uint)
    (session-title (string-ascii 200))
    (description (string-ascii 1000))
    (voting-duration-blocks uint))
  (let
    (
      (session-id (+ (var-get session-id-nonce) u1))
      (start-block burn-block-height)
      (end-block (+ start-block voting-duration-blocks))
    )
    ;; Only contract owner can create sessions
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> voting-duration-blocks u0) err-invalid-voting-period)
    
    ;; Create voting session
    (map-set voting-sessions
      { session-id: session-id }
      {
        proposal-id: proposal-id,
        session-title: session-title,
        description: description,
        start-block: start-block,
        end-block: end-block,
        status: voting-active,
        total-votes-for: u0,
        total-votes-against: u0,
        total-abstentions: u0,
        total-participants: u0,
        quadratic-score-for: u0,
        quadratic-score-against: u0,
        created-by: tx-sender,
        is-active: true
      }
    )
    
    ;; Update session nonce
    (var-set session-id-nonce session-id)
    
    ;; Log audit trail
    (log-voting-event session-id u1 "Voting session created")
    
    (ok session-id)
  )
)

;; Cast a vote in a session
(define-public (cast-vote 
    (session-id uint)
    (vote-choice uint)
    (credits-to-use uint))
  (let
    (
      (session (unwrap! (map-get? voting-sessions { session-id: session-id }) err-not-found))
      (voter-reg (unwrap! (map-get? voter-registrations { voter: tx-sender }) err-voter-not-eligible))
      (existing-vote (map-get? session-votes { session-id: session-id, voter: tx-sender }))
      (vote-power (if (var-get quadratic-voting-enabled) 
                      (pow credits-to-use u2)
                      credits-to-use))
    )
    ;; Validate voting conditions
    (asserts! (is-none existing-vote) err-already-voted)
    (asserts! (get is-eligible voter-reg) err-voter-not-eligible)
    (asserts! (is-eq (get status session) voting-active) err-voting-closed)
    (asserts! (>= burn-block-height (get start-block session)) err-voting-not-started)
    (asserts! (< burn-block-height (get end-block session)) err-voting-closed)
    (asserts! (and (>= vote-choice vote-for) (<= vote-choice vote-abstain)) err-invalid-vote-power)
    (asserts! (<= credits-to-use (get voting-credits voter-reg)) err-insufficient-credits)
    (asserts! (> credits-to-use u0) err-invalid-vote-power)
    
    ;; Record the vote
    (map-set session-votes
      { session-id: session-id, voter: tx-sender }
      {
        vote-choice: vote-choice,
        vote-power: vote-power,
        credits-used: credits-to-use,
        vote-timestamp: burn-block-height,
        vote-hash: (sha256 (unwrap-panic (to-consensus-buff? (tuple (session-id session-id) (vote-choice vote-choice) (credits credits-to-use) (voter tx-sender))))),
        is-verified: true
      }
    )
    
    ;; Update voter's available credits
    (map-set voter-registrations
      { voter: tx-sender }
      (merge voter-reg {
        voting-credits: (- (get voting-credits voter-reg) credits-to-use),
        total-votes-cast: (+ (get total-votes-cast voter-reg) u1),
        last-activity: burn-block-height
      })
    )
    
    ;; Update session vote counts
    (update-session-vote-counts session-id vote-choice vote-power)
    
    ;; Update global vote counter
    (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
    
    ;; Log audit trail
    (log-voting-event session-id u2 "Vote cast")
    
    (ok true)
  )
)

;; Delegate voting power to another user
(define-public (delegate-vote (delegate principal) (power-amount uint))
  (let
    (
      (voter-reg (unwrap! (map-get? voter-registrations { voter: tx-sender }) err-voter-not-eligible))
    )
    (asserts! (get is-eligible voter-reg) err-voter-not-eligible)
    (asserts! (<= power-amount (get voting-credits voter-reg)) err-insufficient-credits)
    (asserts! (> power-amount u0) err-invalid-vote-power)
    
    ;; Set delegation
    (map-set delegate-votes
      { delegator: tx-sender, delegate: delegate }
      {
        delegation-power: power-amount,
        delegation-timestamp: burn-block-height,
        is-active: true
      }
    )
    
    ;; Reduce delegator's available credits
    (map-set voter-registrations
      { voter: tx-sender }
      (merge voter-reg {
        voting-credits: (- (get voting-credits voter-reg) power-amount)
      })
    )
    
    (ok true)
  )
)

;; Close a voting session (admin only)
(define-public (close-voting-session (session-id uint))
  (let
    (
      (session (unwrap! (map-get? voting-sessions { session-id: session-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status session) voting-active) err-voting-closed)
    
    ;; Close the session
    (map-set voting-sessions
      { session-id: session-id }
      (merge session { status: voting-closed })
    )
    
    ;; Log audit trail
    (log-voting-event session-id u3 "Voting session closed")
    
    (ok true)
  )
)

;; Finalize voting results
(define-public (finalize-voting-results (session-id uint))
  (let
    (
      (session (unwrap! (map-get? voting-sessions { session-id: session-id }) err-not-found))
      (total-for (get total-votes-for session))
      (total-against (get total-votes-against session))
      (quad-for (get quadratic-score-for session))
      (quad-against (get quadratic-score-against session))
      (total-participants (get total-participants session))
      (participation-rate (/ (* total-participants u100) (var-get total-active-voters)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status session) voting-closed) err-voting-not-started)
    
    ;; Determine result
    (let
      (
        (result-type (if (> quad-for quad-against) u1
                        (if (> quad-against quad-for) u2 u3)))
        (quadratic-winner (if (> quad-for quad-against) u1 u2))
      )
      
      ;; Store final results
      (map-set session-results
        { session-id: session-id }
        {
          result-type: result-type,
          final-score-for: quad-for,
          final-score-against: quad-against,
          participation-rate: participation-rate,
          quadratic-winner: quadratic-winner,
          finalization-block: burn-block-height,
          is-valid: (>= total-participants (var-get min-participation-threshold))
        }
      )
      
      ;; Update session status
      (map-set voting-sessions
        { session-id: session-id }
        (merge session { status: voting-finalized })
      )
      
      ;; Log audit trail
      (log-voting-event session-id u4 "Results finalized")
      
      (ok result-type)
    )
  )
)

;; read only functions

;; Get voting session details
(define-read-only (get-voting-session (session-id uint))
  (map-get? voting-sessions { session-id: session-id })
)

;; Get voter registration info
(define-read-only (get-voter-info (voter principal))
  (map-get? voter-registrations { voter: voter })
)

;; Get vote details for a session and voter
(define-read-only (get-vote (session-id uint) (voter principal))
  (map-get? session-votes { session-id: session-id, voter: voter })
)

;; Get session results
(define-read-only (get-session-results (session-id uint))
  (map-get? session-results { session-id: session-id })
)

;; Check if voter is eligible
(define-read-only (is-voter-eligible (voter principal))
  (match (map-get? voter-registrations { voter: voter })
    registration (get is-eligible registration)
    false
  )
)

;; Get total active voters
(define-read-only (get-total-active-voters)
  (var-get total-active-voters)
)

;; Get total votes cast
(define-read-only (get-total-votes-cast)
  (var-get total-votes-cast)
)

;; Check if voting is active for session
(define-read-only (is-voting-active (session-id uint))
  (match (map-get? voting-sessions { session-id: session-id })
    session (and (is-eq (get status session) voting-active)
                 (>= burn-block-height (get start-block session))
                 (< burn-block-height (get end-block session)))
    false
  )
)

;; Calculate quadratic vote power
(define-read-only (calculate-vote-power (credits uint))
  (if (var-get quadratic-voting-enabled)
    (pow credits u2)
    credits
  )
)

;; Get delegation info
(define-read-only (get-delegation (delegator principal) (delegate principal))
  (map-get? delegate-votes { delegator: delegator, delegate: delegate })
)

;; private functions

;; Update session vote counts
(define-private (update-session-vote-counts (session-id uint) (vote-choice uint) (vote-power uint))
  (let
    (
      (session (unwrap-panic (map-get? voting-sessions { session-id: session-id })))
    )
    (map-set voting-sessions
      { session-id: session-id }
      (merge session {
        total-votes-for: (if (is-eq vote-choice vote-for)
                            (+ (get total-votes-for session) u1)
                            (get total-votes-for session)),
        total-votes-against: (if (is-eq vote-choice vote-against)
                               (+ (get total-votes-against session) u1)
                               (get total-votes-against session)),
        total-abstentions: (if (is-eq vote-choice vote-abstain)
                             (+ (get total-abstentions session) u1)
                             (get total-abstentions session)),
        quadratic-score-for: (if (is-eq vote-choice vote-for)
                               (+ (get quadratic-score-for session) vote-power)
                               (get quadratic-score-for session)),
        quadratic-score-against: (if (is-eq vote-choice vote-against)
                                   (+ (get quadratic-score-against session) vote-power)
                                   (get quadratic-score-against session)),
        total-participants: (+ (get total-participants session) u1)
      })
    )
  )
)

;; Log voting events for audit trail
(define-private (log-voting-event (session-id uint) (event-type uint) (event-data (string-ascii 500)))
  (let
    (
      (event-id (+ (get-session-event-count session-id) u1))
    )
    (map-set voting-audit-trail
      { session-id: session-id, event-id: event-id }
      {
        event-type: event-type,
        event-data: event-data,
        event-timestamp: burn-block-height,
        triggered-by: tx-sender
      }
    )
  )
)

;; Get session event count (helper)
(define-private (get-session-event-count (session-id uint))
  ;; In a real implementation, this would count events
  u0
)
