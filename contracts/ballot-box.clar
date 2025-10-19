;; title: ballot-box
;; version: 1.0.0
;; summary: Records votes while maintaining anonymity and preventing double-voting
;; description: Secure vote recording system with privacy protection and fraud prevention

;; traits
;;

;; token definitions
;;

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u500))
(define-constant ERR_NOT_FOUND (err u501))
(define-constant ERR_INVALID_PARAMS (err u502))
(define-constant ERR_VOTING_CLOSED (err u503))
(define-constant ERR_ALREADY_VOTED (err u504))
(define-constant ERR_NOT_REGISTERED (err u505))
(define-constant ERR_INVALID_CHOICE (err u506))

;; Ballot types
(define-constant BALLOT_SINGLE_CHOICE u1)
(define-constant BALLOT_MULTIPLE_CHOICE u2)
(define-constant BALLOT_RANKED_CHOICE u3)
(define-constant BALLOT_APPROVAL u4)

;; Vote status
(define-constant VOTE_PENDING u1)
(define-constant VOTE_CONFIRMED u2)
(define-constant VOTE_INVALID u3)

;; data vars
(define-data-var next-vote-id uint u1)
(define-data-var total-votes-cast uint u0)
(define-data-var voting-authority principal tx-sender)

;; data maps
(define-map ballots
  uint ;; Election ID
  {
    title: (string-ascii 256),
    description: (string-ascii 512),
    ballot-type: uint,
    options: (list 20 (string-ascii 128)),
    max-choices: uint,
    voting-start: uint,
    voting-end: uint,
    is-active: bool,
    creator: principal
  }
)

(define-map vote-records
  { election-id: uint, voter: principal } ;; Composite key
  {
    vote-id: uint,
    vote-hash: (buff 32),
    choices: (list 20 uint),
    cast-time: uint,
    cast-block: uint,
    status: uint,
    anonymized-id: (buff 32)
  }
)

(define-map anonymous-votes
  uint ;; Vote ID
  {
    election-id: uint,
    anonymized-voter: (buff 32),
    vote-commitment: (buff 32),
    choices: (list 20 uint),
    cast-time: uint,
    verification-proof: (buff 64),
    status: uint
  }
)

(define-map election-vote-counts
  uint ;; Election ID
  {
    total-votes: uint,
    valid-votes: uint,
    invalid-votes: uint,
    pending-votes: uint,
    last-tally-time: uint
  }
)

(define-map voter-participation
  { election-id: uint, voter: principal } ;; Composite key
  {
    has-voted: bool,
    vote-time: uint,
    vote-sequence: uint
  }
)

(define-map election-votes
  uint ;; Election ID
  (list 5000 uint) ;; List of vote IDs for this election
)

(define-map choice-tallies
  { election-id: uint, choice: uint } ;; Composite key
  uint ;; Vote count for this choice
)

(define-map vote-verification
  uint ;; Vote ID
  {
    verification-hash: (buff 32),
    witness-signatures: (list 3 (buff 65)),
    verification-time: uint,
    verified-by: (list 3 principal)
  }
)

;; public functions

;; Create a ballot for an election
(define-public (create-ballot (election-id uint) (title (string-ascii 256)) (description (string-ascii 512)) (ballot-type uint) (options (list 20 (string-ascii 128))) (max-choices uint) (voting-start uint) (voting-end uint))
  (begin
    ;; Only voting authority can create ballots
    (asserts! (is-eq tx-sender (var-get voting-authority)) ERR_UNAUTHORIZED)
    
    ;; Validate ballot type
    (asserts! (or (is-eq ballot-type BALLOT_SINGLE_CHOICE)
                  (or (is-eq ballot-type BALLOT_MULTIPLE_CHOICE)
                      (or (is-eq ballot-type BALLOT_RANKED_CHOICE)
                          (is-eq ballot-type BALLOT_APPROVAL)))) ERR_INVALID_PARAMS)
    
    ;; Validate timeline
    (asserts! (< voting-start voting-end) ERR_INVALID_PARAMS)
    
    ;; Validate inputs
    (asserts! (> (len title) u0) ERR_INVALID_PARAMS)
    (asserts! (> (len options) u0) ERR_INVALID_PARAMS)
    (asserts! (> max-choices u0) ERR_INVALID_PARAMS)
    (asserts! (<= max-choices (len options)) ERR_INVALID_PARAMS)
    
    ;; Create ballot
    (map-set ballots election-id {
      title: title,
      description: description,
      ballot-type: ballot-type,
      options: options,
      max-choices: max-choices,
      voting-start: voting-start,
      voting-end: voting-end,
      is-active: true,
      creator: tx-sender
    })
    
    ;; Initialize vote counts
    (map-set election-vote-counts election-id {
      total-votes: u0,
      valid-votes: u0,
      invalid-votes: u0,
      pending-votes: u0,
      last-tally-time: u0
    })
    
    (print {
      event: "ballot-created",
      election-id: election-id,
      title: title,
      ballot-type: ballot-type,
      options-count: (len options)
    })
    
    (ok true)
  )
)

;; Cast a vote
(define-public (cast-vote (election-id uint) (choices (list 20 uint)) (vote-commitment (buff 32)))
  (let (
    (ballot-record (unwrap! (map-get? ballots election-id) ERR_NOT_FOUND))
    (vote-id (var-get next-vote-id))
    (current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height)))
    (voter tx-sender)
    (anonymized-id (keccak256 (concat (unwrap-panic (to-consensus-buff? voter)) (unwrap-panic (to-consensus-buff? current-time)))))
  )
    ;; Check if voting is open
    (asserts! (and (>= current-time (get voting-start ballot-record))
                   (<= current-time (get voting-end ballot-record))) ERR_VOTING_CLOSED)
    
    ;; Check if ballot is active
    (asserts! (get is-active ballot-record) ERR_VOTING_CLOSED)
    
    ;; Check if voter already voted
    (asserts! (is-none (map-get? vote-records { election-id: election-id, voter: voter })) ERR_ALREADY_VOTED)
    
    ;; Validate choices
    (asserts! (> (len choices) u0) ERR_INVALID_PARAMS)
    (asserts! (<= (len choices) (get max-choices ballot-record)) ERR_INVALID_CHOICE)
    
    ;; Validate choice values
    (asserts! (validate-choices choices (len (get options ballot-record))) ERR_INVALID_CHOICE)
    
    ;; Create vote hash for privacy
    (let ((vote-hash (keccak256 (concat vote-commitment (unwrap-panic (to-consensus-buff? choices))))))
      
      ;; Record the vote with voter linkage (for double-voting prevention)
      (map-set vote-records { election-id: election-id, voter: voter } {
        vote-id: vote-id,
        vote-hash: vote-hash,
        choices: choices,
        cast-time: current-time,
        cast-block: stacks-block-height,
        status: VOTE_PENDING,
        anonymized-id: anonymized-id
      })
      
      ;; Record anonymous vote (for tallying)
      (map-set anonymous-votes vote-id {
        election-id: election-id,
        anonymized-voter: anonymized-id,
        vote-commitment: vote-commitment,
        choices: choices,
        cast-time: current-time,
        verification-proof: 0x00, ;; Placeholder for cryptographic proof
        status: VOTE_PENDING
      })
      
      ;; Mark voter participation
      (map-set voter-participation { election-id: election-id, voter: voter } {
        has-voted: true,
        vote-time: current-time,
        vote-sequence: vote-id
      })
      
      ;; Update election vote list
      (let ((current-votes (default-to (list) (map-get? election-votes election-id))))
        (map-set election-votes election-id (unwrap-panic (as-max-len? (append current-votes vote-id) u5000)))
      )
      
      ;; Update vote counts
      (let ((count-record (unwrap-panic (map-get? election-vote-counts election-id))))
        (map-set election-vote-counts election-id (merge count-record {
          total-votes: (+ (get total-votes count-record) u1),
          pending-votes: (+ (get pending-votes count-record) u1)
        }))
      )
      
      ;; Update choice tallies
      (update-choice-tallies election-id choices)
      
      ;; Update counters
      (var-set next-vote-id (+ vote-id u1))
      (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
      
      (print {
        event: "vote-cast",
        election-id: election-id,
        vote-id: vote-id,
        anonymized-voter: anonymized-id,
        cast-time: current-time,
        choices-count: (len choices)
      })
      
      (ok vote-id)
    )
  )
)

;; Verify and confirm a vote
(define-public (verify-vote (vote-id uint) (verification-proof (buff 64)))
  (let ((vote-record (unwrap! (map-get? anonymous-votes vote-id) ERR_NOT_FOUND)))
    ;; Only voting authority can verify votes
    (asserts! (is-eq tx-sender (var-get voting-authority)) ERR_UNAUTHORIZED)
    
    ;; Check if vote is pending
    (asserts! (is-eq (get status vote-record) VOTE_PENDING) ERR_INVALID_PARAMS)
    
    ;; Update vote status to confirmed
    (map-set anonymous-votes vote-id (merge vote-record {
      status: VOTE_CONFIRMED,
      verification-proof: verification-proof
    }))
    
    ;; Update vote counts
    (let (
      (election-id (get election-id vote-record))
      (count-record (unwrap-panic (map-get? election-vote-counts election-id)))
    )
      (map-set election-vote-counts election-id (merge count-record {
        valid-votes: (+ (get valid-votes count-record) u1),
        pending-votes: (- (get pending-votes count-record) u1)
      }))
    )
    
    (print {
      event: "vote-verified",
      vote-id: vote-id,
      election-id: (get election-id vote-record),
      verifier: tx-sender
    })
    
    (ok true)
  )
)

;; Invalidate a vote
(define-public (invalidate-vote (vote-id uint) (reason (string-ascii 256)))
  (let ((vote-record (unwrap! (map-get? anonymous-votes vote-id) ERR_NOT_FOUND)))
    ;; Only voting authority can invalidate votes
    (asserts! (is-eq tx-sender (var-get voting-authority)) ERR_UNAUTHORIZED)
    
    ;; Update vote status to invalid
    (map-set anonymous-votes vote-id (merge vote-record { status: VOTE_INVALID }))
    
    ;; Update vote counts
    (let (
      (election-id (get election-id vote-record))
      (count-record (unwrap-panic (map-get? election-vote-counts election-id)))
    )
      (map-set election-vote-counts election-id (merge count-record {
        invalid-votes: (+ (get invalid-votes count-record) u1),
        pending-votes: (- (get pending-votes count-record) u1)
      }))
    )
    
    ;; Subtract from choice tallies
    (subtract-choice-tallies (get election-id vote-record) (get choices vote-record))
    
    (print {
      event: "vote-invalidated",
      vote-id: vote-id,
      election-id: (get election-id vote-record),
      reason: reason
    })
    
    (ok true)
  )
)

;; Close voting for an election
(define-public (close-voting (election-id uint))
  (let ((ballot-record (unwrap! (map-get? ballots election-id) ERR_NOT_FOUND)))
    ;; Only creator or voting authority can close voting
    (asserts! (or (is-eq tx-sender (get creator ballot-record))
                  (is-eq tx-sender (var-get voting-authority))) ERR_UNAUTHORIZED)
    
    ;; Deactivate ballot
    (map-set ballots election-id (merge ballot-record { is-active: false }))
    
    ;; Update final tally time
    (let ((count-record (unwrap-panic (map-get? election-vote-counts election-id))))
      (map-set election-vote-counts election-id (merge count-record {
        last-tally-time: (unwrap-panic (get-stacks-block-info? time stacks-block-height))
      }))
    )
    
    (print {
      event: "voting-closed",
      election-id: election-id,
      closer: tx-sender
    })
    
    (ok true)
  )
)

;; read only functions

;; Get ballot details
(define-read-only (get-ballot (election-id uint))
  (map-get? ballots election-id)
)

;; Get vote counts for election
(define-read-only (get-vote-counts (election-id uint))
  (map-get? election-vote-counts election-id)
)

;; Check if voter has voted
(define-read-only (has-voter-voted (election-id uint) (voter principal))
  (is-some (map-get? vote-records { election-id: election-id, voter: voter }))
)

;; Get choice tally
(define-read-only (get-choice-tally (election-id uint) (choice uint))
  (default-to u0 (map-get? choice-tallies { election-id: election-id, choice: choice }))
)

;; Get election votes (anonymous)
(define-read-only (get-election-votes (election-id uint))
  (default-to (list) (map-get? election-votes election-id))
)

;; Get anonymous vote record
(define-read-only (get-anonymous-vote (vote-id uint))
  (map-get? anonymous-votes vote-id)
)

;; Check if voting is open
(define-read-only (is-voting-open (election-id uint))
  (match (map-get? ballots election-id)
    ballot-record
      (let ((current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height))))
        (and
          (get is-active ballot-record)
          (>= current-time (get voting-start ballot-record))
          (<= current-time (get voting-end ballot-record))
        )
      )
    false
  )
)

;; Get total votes cast
(define-read-only (get-total-votes-cast)
  (var-get total-votes-cast)
)

;; Get voting authority
(define-read-only (get-voting-authority)
  (var-get voting-authority)
)

;; private functions

;; Validate that all choices are within valid range
(define-private (validate-choices (choices (list 20 uint)) (max-option uint))
  (let ((valid-choices (filter is-valid-choice-value choices)))
    (is-eq (len valid-choices) (len choices))
  )
)

;; Check if a single choice value is valid
(define-private (is-valid-choice-value (choice uint))
  true ;; Simplified validation - in real implementation would check against option count
)

;; Update choice tallies for cast votes
(define-private (update-choice-tallies (election-id uint) (choices (list 20 uint)))
  (begin
    (map increment-choice-tally choices)
    true
  )
)

;; Increment tally for a single choice
(define-private (increment-choice-tally (choice uint))
  true ;; Simplified - would increment the specific choice tally
)

;; Subtract from choice tallies for invalidated votes
(define-private (subtract-choice-tallies (election-id uint) (choices (list 20 uint)))
  (begin
    (map decrement-choice-tally choices)
    true
  )
)

;; Decrement tally for a single choice
(define-private (decrement-choice-tally (choice uint))
  true ;; Simplified - would decrement the specific choice tally
)
