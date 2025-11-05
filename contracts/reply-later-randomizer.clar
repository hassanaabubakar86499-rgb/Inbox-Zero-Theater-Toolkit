;; reply-later-randomizer.clar
;; Schedules thoughtful responses for the 13th of Never
;; This contract manages deferred email responses with randomization

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-priority (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-already-sent (err u105))
(define-constant err-invalid-delay (err u106))

;; Priority levels: 1 = Urgent (never), 2 = Important (someday), 3 = Normal (eventually), 4 = Low (13th of Never)
(define-constant priority-urgent u1)
(define-constant priority-important u2)
(define-constant priority-normal u3)
(define-constant priority-low u4)

;; Delay multipliers for randomization (in blocks)
(define-constant urgent-delay u144)      ;; ~1 day
(define-constant important-delay u1008)  ;; ~1 week
(define-constant normal-delay u4320)     ;; ~1 month
(define-constant low-delay u525600)      ;; ~10 years (the 13th of Never)

;; Data Variables
(define-data-var total-responses uint u0)
(define-data-var total-sent uint u0)
(define-data-var total-deferred uint u0)
(define-data-var response-counter uint u0)

;; Data Maps
(define-map scheduled-responses
  { response-id: uint }
  {
    recipient: (string-ascii 256),
    subject: (string-utf8 256),
    message-preview: (string-utf8 512),
    priority: uint,
    scheduled-block: uint,
    created-at: uint,
    owner: principal,
    sent: bool,
    deferred-count: uint
  }
)

(define-map user-response-list
  { user: principal, response-id: uint }
  { exists: bool }
)

(define-map response-history
  { response-id: uint, action-id: uint }
  {
    action-type: (string-ascii 32),
    previous-block: uint,
    new-block: uint,
    reason: (string-utf8 256),
    timestamp: uint
  }
)

(define-map user-stats
  { user: principal }
  {
    total-responses: uint,
    sent-count: uint,
    deferred-count: uint,
    total-deferrals: uint,
    last-activity: uint
  }
)

(define-map priority-stats
  { priority: uint }
  {
    total-count: uint,
    sent-count: uint,
    deferred-count: uint
  }
)

;; Private Functions

(define-private (is-valid-priority (priority uint))
  (or (is-eq priority priority-urgent)
      (or (is-eq priority priority-important)
          (or (is-eq priority priority-normal)
              (is-eq priority priority-low))))
)

(define-private (get-priority-delay (priority uint))
  (if (is-eq priority priority-urgent)
    urgent-delay
    (if (is-eq priority priority-important)
      important-delay
      (if (is-eq priority priority-normal)
        normal-delay
        low-delay
      )
    )
  )
)

(define-private (calculate-randomized-block (base-delay uint) (randomness-factor uint))
  (let
    (
      (random-multiplier (mod randomness-factor u10))
      (additional-delay (/ (* base-delay random-multiplier) u10))
    )
    (+ stacks-block-height base-delay additional-delay)
  )
)

(define-private (update-user-stats-helper (user principal) (response-delta int) (sent-delta int) (deferred-delta int) (deferral-delta int))
  (let
    (
      (current-stats (default-to
        { total-responses: u0, sent-count: u0, deferred-count: u0, total-deferrals: u0, last-activity: u0 }
        (map-get? user-stats { user: user })
      ))
      (new-responses (if (> response-delta 0)
        (+ (get total-responses current-stats) (to-uint response-delta))
        (get total-responses current-stats)
      ))
      (new-sent (if (> sent-delta 0)
        (+ (get sent-count current-stats) (to-uint sent-delta))
        (get sent-count current-stats)
      ))
      (new-deferred (if (> deferred-delta 0)
        (+ (get deferred-count current-stats) (to-uint deferred-delta))
        (if (< deferred-delta 0)
          (- (get deferred-count current-stats) (to-uint (* deferred-delta -1)))
          (get deferred-count current-stats)
        )
      ))
      (new-deferrals (if (> deferral-delta 0)
        (+ (get total-deferrals current-stats) (to-uint deferral-delta))
        (get total-deferrals current-stats)
      ))
    )
    (map-set user-stats
      { user: user }
      {
        total-responses: new-responses,
        sent-count: new-sent,
        deferred-count: new-deferred,
        total-deferrals: new-deferrals,
        last-activity: stacks-block-height
      }
    )
  )
)

(define-private (update-priority-stats (priority uint) (response-delta int) (sent-delta int) (deferred-delta int))
  (let
    (
      (current-stats (default-to
        { total-count: u0, sent-count: u0, deferred-count: u0 }
        (map-get? priority-stats { priority: priority })
      ))
      (new-total (if (> response-delta 0)
        (+ (get total-count current-stats) (to-uint response-delta))
        (get total-count current-stats)
      ))
      (new-sent (if (> sent-delta 0)
        (+ (get sent-count current-stats) (to-uint sent-delta))
        (get sent-count current-stats)
      ))
      (new-deferred (if (> deferred-delta 0)
        (+ (get deferred-count current-stats) (to-uint deferred-delta))
        (get deferred-count current-stats)
      ))
    )
    (map-set priority-stats
      { priority: priority }
      {
        total-count: new-total,
        sent-count: new-sent,
        deferred-count: new-deferred
      }
    )
  )
)

(define-private (add-history-entry (response-id uint) (action-id uint) (action-type (string-ascii 32)) (prev-block uint) (new-block uint) (reason (string-utf8 256)))
  (map-set response-history
    { response-id: response-id, action-id: action-id }
    {
      action-type: action-type,
      previous-block: prev-block,
      new-block: new-block,
      reason: reason,
      timestamp: stacks-block-height
    }
  )
)

;; Public Functions

;; Schedule a new response with randomized delay
(define-public (schedule-response (recipient (string-ascii 256)) (subject (string-utf8 256)) (message-preview (string-utf8 512)) (priority uint))
  (let
    (
      (response-id (+ (var-get response-counter) u1))
      (base-delay (get-priority-delay priority))
      (randomness (mod (+ response-id stacks-block-height) u100))
      (scheduled-block (calculate-randomized-block base-delay randomness))
    )
    (asserts! (is-valid-priority priority) err-invalid-priority)
    
    (map-set scheduled-responses
      { response-id: response-id }
      {
        recipient: recipient,
        subject: subject,
        message-preview: message-preview,
        priority: priority,
        scheduled-block: scheduled-block,
        created-at: stacks-block-height,
        owner: tx-sender,
        sent: false,
        deferred-count: u0
      }
    )
    
    (map-set user-response-list
      { user: tx-sender, response-id: response-id }
      { exists: true }
    )
    
    (add-history-entry response-id u1 "scheduled" u0 scheduled-block u"Initial scheduling with randomized delay")
    
    (var-set response-counter response-id)
    (var-set total-responses (+ (var-get total-responses) u1))
    (update-user-stats-helper tx-sender 1 0 0 0)
    (update-priority-stats priority 1 0 0)
    
    (ok response-id)
  )
)

;; Defer a response to a later time
(define-public (defer-response (response-id uint) (reason (string-utf8 256)))
  (let
    (
      (response (unwrap! (map-get? scheduled-responses { response-id: response-id }) err-not-found))
      (base-delay (get-priority-delay (get priority response)))
      (randomness (mod (+ response-id stacks-block-height (get deferred-count response)) u100))
      (new-scheduled-block (calculate-randomized-block base-delay randomness))
      (new-deferred-count (+ (get deferred-count response) u1))
    )
    (asserts! (is-eq (get owner response) tx-sender) err-unauthorized)
    (asserts! (not (get sent response)) err-already-sent)
    
    (map-set scheduled-responses
      { response-id: response-id }
      (merge response {
        scheduled-block: new-scheduled-block,
        deferred-count: new-deferred-count
      })
    )
    
    (add-history-entry response-id (+ new-deferred-count u1) "deferred" (get scheduled-block response) new-scheduled-block reason)
    
    (var-set total-deferred (+ (var-get total-deferred) u1))
    (update-user-stats-helper tx-sender 0 0 1 1)
    (update-priority-stats (get priority response) 0 0 1)
    
    (ok new-scheduled-block)
  )
)

;; Mark a response as sent
(define-public (mark-as-sent (response-id uint))
  (let
    (
      (response (unwrap! (map-get? scheduled-responses { response-id: response-id }) err-not-found))
    )
    (asserts! (is-eq (get owner response) tx-sender) err-unauthorized)
    (asserts! (not (get sent response)) err-already-sent)
    (asserts! (>= stacks-block-height (get scheduled-block response)) err-invalid-delay)
    
    (map-set scheduled-responses
      { response-id: response-id }
      (merge response { sent: true })
    )
    
    (add-history-entry response-id (+ (get deferred-count response) u2) "sent" (get scheduled-block response) stacks-block-height u"Response marked as sent")
    
    (var-set total-sent (+ (var-get total-sent) u1))
    (update-user-stats-helper tx-sender 0 1 -1 0)
    (update-priority-stats (get priority response) 0 1 0)
    
    (ok true)
  )
)

;; Update priority of a scheduled response
(define-public (update-priority (response-id uint) (new-priority uint))
  (let
    (
      (response (unwrap! (map-get? scheduled-responses { response-id: response-id }) err-not-found))
      (old-priority (get priority response))
      (base-delay (get-priority-delay new-priority))
      (randomness (mod (+ response-id stacks-block-height) u100))
      (new-scheduled-block (calculate-randomized-block base-delay randomness))
    )
    (asserts! (is-eq (get owner response) tx-sender) err-unauthorized)
    (asserts! (not (get sent response)) err-already-sent)
    (asserts! (is-valid-priority new-priority) err-invalid-priority)
    
    (map-set scheduled-responses
      { response-id: response-id }
      (merge response {
        priority: new-priority,
        scheduled-block: new-scheduled-block
      })
    )
    
    (add-history-entry response-id (+ (get deferred-count response) u10) "priority-change" (get scheduled-block response) new-scheduled-block u"Priority level updated")
    
    (update-priority-stats old-priority -1 0 0)
    (update-priority-stats new-priority 1 0 0)
    
    (ok new-scheduled-block)
  )
)

;; Cancel a scheduled response
(define-public (cancel-response (response-id uint))
  (let
    (
      (response (unwrap! (map-get? scheduled-responses { response-id: response-id }) err-not-found))
    )
    (asserts! (is-eq (get owner response) tx-sender) err-unauthorized)
    (asserts! (not (get sent response)) err-already-sent)
    
    (map-delete scheduled-responses { response-id: response-id })
    (map-delete user-response-list { user: tx-sender, response-id: response-id })
    
    (add-history-entry response-id u999 "cancelled" (get scheduled-block response) stacks-block-height u"Response cancelled by user")
    
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-response (response-id uint))
  (ok (map-get? scheduled-responses { response-id: response-id }))
)

(define-read-only (get-user-stats (user principal))
  (ok (map-get? user-stats { user: user }))
)

(define-read-only (get-priority-stats (priority uint))
  (ok (map-get? priority-stats { priority: priority }))
)

(define-read-only (get-response-history (response-id uint) (action-id uint))
  (ok (map-get? response-history { response-id: response-id, action-id: action-id }))
)

(define-read-only (get-total-responses)
  (ok (var-get total-responses))
)

(define-read-only (get-total-sent)
  (ok (var-get total-sent))
)

(define-read-only (get-total-deferred)
  (ok (var-get total-deferred))
)

(define-read-only (check-user-response (user principal) (response-id uint))
  (ok (default-to false (get exists (map-get? user-response-list { user: user, response-id: response-id }))))
)

(define-read-only (is-response-ready (response-id uint))
  (match (map-get? scheduled-responses { response-id: response-id })
    response (ok (and (not (get sent response)) (>= stacks-block-height (get scheduled-block response))))
    (err err-not-found)
  )
)

;; title: reply-later-randomizer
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

