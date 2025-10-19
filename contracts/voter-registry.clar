;; title: voter-registry
;; version: 1.0.0
;; summary: Manages eligible voter registration and authentication
;; description: Handles voter registration, eligibility verification, and authentication for secure voting

;; traits
;;

;; token definitions
;;

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u400))
(define-constant ERR_NOT_FOUND (err u401))
(define-constant ERR_INVALID_PARAMS (err u402))
(define-constant ERR_VOTER_EXISTS (err u403))
(define-constant ERR_ELECTION_NOT_FOUND (err u404))
(define-constant ERR_REGISTRATION_CLOSED (err u405))
(define-constant ERR_INVALID_STATUS (err u406))

;; Voter status constants
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_INACTIVE u2)
(define-constant STATUS_SUSPENDED u3)
(define-constant STATUS_PENDING u4)

;; data vars
(define-data-var next-voter-id uint u1)
(define-data-var next-election-id uint u1)
(define-data-var total-registered-voters uint u0)
(define-data-var total-elections uint u0)
(define-data-var registration-authority principal tx-sender)

;; data maps
(define-map voter-records
  principal ;; Voter address
  {
    voter-id: uint,
    district: (string-ascii 64),
    status: uint,
    registration-time: uint,
    registration-block: uint,
    identity-hash: (buff 32),
    last-vote-time: uint,
    total-votes-cast: uint
  }
)

(define-map election-registrations
  { election-id: uint, voter: principal } ;; Composite key
  {
    registered: bool,
    registration-time: uint,
    eligibility-verified: bool,
    district: (string-ascii 64)
  }
)

(define-map elections
  uint ;; Election ID
  {
    title: (string-ascii 256),
    description: (string-ascii 512),
    registration-start: uint,
    registration-end: uint,
    voting-start: uint,
    voting-end: uint,
    creator: principal,
    is-active: bool,
    total-registered: uint,
    districts: (list 20 (string-ascii 64))
  }
)

(define-map voter-elections
  principal ;; Voter address
  (list 50 uint) ;; List of election IDs they're registered for
)

(define-map election-voters
  uint ;; Election ID
  (list 1000 principal) ;; List of registered voters
)

(define-map district-voters
  { election-id: uint, district: (string-ascii 64) } ;; Composite key
  (list 500 principal) ;; Voters in this district for this election
)

(define-map voter-authentication
  principal ;; Voter address
  {
    auth-hash: (buff 32),
    last-auth: uint,
    failed-attempts: uint,
    locked-until: uint
  }
)

;; public functions

;; Register a new voter
(define-public (register-voter (voter principal) (district (string-ascii 64)) (identity-hash (buff 32)))
  (let (
    (voter-id (var-get next-voter-id))
    (current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height)))
  )
    ;; Only registration authority can register voters
    (asserts! (is-eq tx-sender (var-get registration-authority)) ERR_UNAUTHORIZED)
    
    ;; Check if voter already registered
    (asserts! (is-none (map-get? voter-records voter)) ERR_VOTER_EXISTS)
    
    ;; Validate inputs
    (asserts! (> (len district) u0) ERR_INVALID_PARAMS)
    
    ;; Create voter record
    (map-set voter-records voter {
      voter-id: voter-id,
      district: district,
      status: STATUS_ACTIVE,
      registration-time: current-time,
      registration-block: stacks-block-height,
      identity-hash: identity-hash,
      last-vote-time: u0,
      total-votes-cast: u0
    })
    
    ;; Initialize authentication record
    (map-set voter-authentication voter {
      auth-hash: identity-hash,
      last-auth: u0,
      failed-attempts: u0,
      locked-until: u0
    })
    
    ;; Update counters
    (var-set next-voter-id (+ voter-id u1))
    (var-set total-registered-voters (+ (var-get total-registered-voters) u1))
    
    (print {
      event: "voter-registered",
      voter: voter,
      voter-id: voter-id,
      district: district,
      registration-time: current-time
    })
    
    (ok voter-id)
  )
)

;; Create a new election
(define-public (create-election (title (string-ascii 256)) (description (string-ascii 512)) (registration-start uint) (registration-end uint) (voting-start uint) (voting-end uint) (districts (list 20 (string-ascii 64))))
  (let (
    (election-id (var-get next-election-id))
  )
    ;; Only contract owner can create elections
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    ;; Validate timeline
    (asserts! (< registration-start registration-end) ERR_INVALID_PARAMS)
    (asserts! (< registration-end voting-start) ERR_INVALID_PARAMS)
    (asserts! (< voting-start voting-end) ERR_INVALID_PARAMS)
    
    ;; Validate inputs
    (asserts! (> (len title) u0) ERR_INVALID_PARAMS)
    (asserts! (> (len districts) u0) ERR_INVALID_PARAMS)
    
    ;; Create election record
    (map-set elections election-id {
      title: title,
      description: description,
      registration-start: registration-start,
      registration-end: registration-end,
      voting-start: voting-start,
      voting-end: voting-end,
      creator: tx-sender,
      is-active: true,
      total-registered: u0,
      districts: districts
    })
    
    ;; Update counters
    (var-set next-election-id (+ election-id u1))
    (var-set total-elections (+ (var-get total-elections) u1))
    
    (print {
      event: "election-created",
      election-id: election-id,
      title: title,
      creator: tx-sender,
      districts: districts
    })
    
    (ok election-id)
  )
)

;; Register voter for specific election
(define-public (register-for-election (election-id uint) (voter principal))
  (let (
    (election-record (unwrap! (map-get? elections election-id) ERR_ELECTION_NOT_FOUND))
    (voter-record (unwrap! (map-get? voter-records voter) ERR_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height)))
  )
    ;; Check if registration is open
    (asserts! (and (>= current-time (get registration-start election-record))
                   (<= current-time (get registration-end election-record))) ERR_REGISTRATION_CLOSED)
    
    ;; Check if voter is active
    (asserts! (is-eq (get status voter-record) STATUS_ACTIVE) ERR_INVALID_STATUS)
    
    ;; Check if already registered for this election
    (asserts! (is-none (map-get? election-registrations { election-id: election-id, voter: voter })) ERR_VOTER_EXISTS)
    
    ;; Register voter for election
    (map-set election-registrations { election-id: election-id, voter: voter } {
      registered: true,
      registration-time: current-time,
      eligibility-verified: true,
      district: (get district voter-record)
    })
    
    ;; Update voter's election list
    (let ((current-elections (default-to (list) (map-get? voter-elections voter))))
      (map-set voter-elections voter (unwrap-panic (as-max-len? (append current-elections election-id) u50)))
    )
    
    ;; Update election's voter list
    (let ((current-voters (default-to (list) (map-get? election-voters election-id))))
      (map-set election-voters election-id (unwrap-panic (as-max-len? (append current-voters voter) u1000)))
    )
    
    ;; Update district voters
    (let ((district-key { election-id: election-id, district: (get district voter-record) })
          (district-voter-list (default-to (list) (map-get? district-voters district-key))))
      (map-set district-voters district-key (unwrap-panic (as-max-len? (append district-voter-list voter) u500)))
    )
    
    ;; Update election registered count
    (map-set elections election-id (merge election-record {
      total-registered: (+ (get total-registered election-record) u1)
    }))
    
    (print {
      event: "voter-registered-for-election",
      election-id: election-id,
      voter: voter,
      district: (get district voter-record),
      registration-time: current-time
    })
    
    (ok true)
  )
)

;; Update voter status
(define-public (update-voter-status (voter principal) (new-status uint))
  (let ((voter-record (unwrap! (map-get? voter-records voter) ERR_NOT_FOUND)))
    ;; Only registration authority can update status
    (asserts! (is-eq tx-sender (var-get registration-authority)) ERR_UNAUTHORIZED)
    
    ;; Validate status
    (asserts! (or (is-eq new-status STATUS_ACTIVE)
                  (or (is-eq new-status STATUS_INACTIVE)
                      (or (is-eq new-status STATUS_SUSPENDED)
                          (is-eq new-status STATUS_PENDING)))) ERR_INVALID_STATUS)
    
    ;; Update voter status
    (map-set voter-records voter (merge voter-record { status: new-status }))
    
    (print {
      event: "voter-status-updated",
      voter: voter,
      new-status: new-status,
      updater: tx-sender
    })
    
    (ok true)
  )
)

;; Authenticate voter
(define-public (authenticate-voter (voter principal) (auth-challenge (buff 32)))
  (let (
    (auth-record (unwrap! (map-get? voter-authentication voter) ERR_NOT_FOUND))
    (voter-record (unwrap! (map-get? voter-records voter) ERR_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height)))
  )
    ;; Check if account is locked
    (asserts! (< (get locked-until auth-record) current-time) ERR_UNAUTHORIZED)
    
    ;; Check if voter is active
    (asserts! (is-eq (get status voter-record) STATUS_ACTIVE) ERR_INVALID_STATUS)
    
    ;; Verify authentication (simplified - in real implementation would use proper cryptographic verification)
    (let ((auth-valid (is-eq (get identity-hash voter-record) auth-challenge)))
      (if auth-valid
        (begin
          ;; Reset failed attempts on successful auth
          (map-set voter-authentication voter (merge auth-record {
            last-auth: current-time,
            failed-attempts: u0
          }))
          
          (print {
            event: "voter-authenticated",
            voter: voter,
            auth-time: current-time
          })
          
          (ok true)
        )
        (begin
          ;; Increment failed attempts
          (let ((new-failed-attempts (+ (get failed-attempts auth-record) u1)))
            (map-set voter-authentication voter (merge auth-record {
              failed-attempts: new-failed-attempts,
              locked-until: (if (>= new-failed-attempts u3)
                              (+ current-time u3600) ;; Lock for 1 hour after 3 failed attempts
                              u0)
            }))
          )
          
          (print {
            event: "voter-auth-failed",
            voter: voter,
            failed-attempts: (+ (get failed-attempts auth-record) u1)
          })
          
          ERR_UNAUTHORIZED
        )
      )
    )
  )
)

;; read only functions

;; Get voter record
(define-read-only (get-voter-record (voter principal))
  (map-get? voter-records voter)
)

;; Get election details
(define-read-only (get-election-details (election-id uint))
  (map-get? elections election-id)
)

;; Check if voter is registered for election
(define-read-only (is-voter-registered (election-id uint) (voter principal))
  (is-some (map-get? election-registrations { election-id: election-id, voter: voter }))
)

;; Get voter's elections
(define-read-only (get-voter-elections (voter principal))
  (default-to (list) (map-get? voter-elections voter))
)

;; Get election voters
(define-read-only (get-election-voters (election-id uint))
  (default-to (list) (map-get? election-voters election-id))
)

;; Get district voters
(define-read-only (get-district-voters (election-id uint) (district (string-ascii 64)))
  (default-to (list) (map-get? district-voters { election-id: election-id, district: district }))
)

;; Check voter eligibility
(define-read-only (check-voter-eligibility (voter principal) (election-id uint))
  (match (map-get? voter-records voter)
    voter-record
      (match (map-get? elections election-id)
        election-record
          (let ((current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height))))
            (and
              (is-eq (get status voter-record) STATUS_ACTIVE)
              (get is-active election-record)
              (>= current-time (get registration-start election-record))
              (<= current-time (get registration-end election-record))
            )
          )
        false
      )
    false
  )
)

;; Get total registered voters
(define-read-only (get-total-registered-voters)
  (var-get total-registered-voters)
)

;; Get total elections
(define-read-only (get-total-elections)
  (var-get total-elections)
)

;; Get registration authority
(define-read-only (get-registration-authority)
  (var-get registration-authority)
)

;; Check if election registration is open
(define-read-only (is-registration-open (election-id uint))
  (match (map-get? elections election-id)
    election-record
      (let ((current-time (unwrap-panic (get-stacks-block-info? time stacks-block-height))))
        (and
          (get is-active election-record)
          (>= current-time (get registration-start election-record))
          (<= current-time (get registration-end election-record))
        )
      )
    false
  )
)

;; private functions

;; Validate voter status
(define-private (is-valid-status (status uint))
  (or (is-eq status STATUS_ACTIVE)
      (or (is-eq status STATUS_INACTIVE)
          (or (is-eq status STATUS_SUSPENDED)
              (is-eq status STATUS_PENDING))))
)

;; Check if election timeline is valid
(define-private (is-valid-timeline (reg-start uint) (reg-end uint) (vote-start uint) (vote-end uint))
  (and
    (< reg-start reg-end)
    (< reg-end vote-start)
    (< vote-start vote-end)
  )
)
