;; newsletter-nesting-doll.clar
;; Groups promotional emails by how confidently you'll ignore them
;; This contract manages email categorization with nested confidence levels

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-confidence (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-category (err u105))

;; Confidence levels: 0-25 = Will read, 26-50 = Maybe someday, 51-75 = Probably not, 76-100 = Definitely ignoring
(define-constant min-confidence u0)
(define-constant max-confidence u100)

;; Data Variables
(define-data-var total-emails uint u0)
(define-data-var total-categories uint u0)
(define-data-var category-counter uint u0)

;; Data Maps
(define-map emails
  { email-id: uint }
  {
    sender: (string-ascii 256),
    subject: (string-utf8 256),
    category-id: uint,
    confidence-score: uint,
    owner: principal,
    created-at: uint,
    archived: bool
  }
)

(define-map categories
  { category-id: uint }
  {
    name: (string-utf8 128),
    description: (string-utf8 256),
    min-confidence: uint,
    max-confidence: uint,
    email-count: uint,
    owner: principal,
    created-at: uint
  }
)

(define-map user-email-list
  { user: principal, email-id: uint }
  { exists: bool }
)

(define-map user-category-list
  { user: principal, category-id: uint }
  { exists: bool }
)

(define-map category-email-map
  { category-id: uint, email-id: uint }
  { exists: bool }
)

(define-map user-stats
  { user: principal }
  {
    total-emails: uint,
    total-categories: uint,
    archived-count: uint,
    last-activity: uint
  }
)

;; Private Functions
(define-private (is-valid-confidence (score uint))
  (and (>= score min-confidence) (<= score max-confidence))
)

(define-private (get-confidence-level (score uint))
  (if (<= score u25)
    "Will read"
    (if (<= score u50)
      "Maybe someday"
      (if (<= score u75)
        "Probably not"
        "Definitely ignoring"
      )
    )
  )
)

(define-private (update-user-stats (user principal) (email-delta int) (category-delta int) (archived-delta int))
  (let
    (
      (current-stats (default-to
        { total-emails: u0, total-categories: u0, archived-count: u0, last-activity: u0 }
        (map-get? user-stats { user: user })
      ))
      (new-emails (if (> email-delta 0)
        (+ (get total-emails current-stats) (to-uint email-delta))
        (- (get total-emails current-stats) (to-uint (* email-delta -1)))
      ))
      (new-categories (if (> category-delta 0)
        (+ (get total-categories current-stats) (to-uint category-delta))
        (- (get total-categories current-stats) (to-uint (* category-delta -1)))
      ))
      (new-archived (if (> archived-delta 0)
        (+ (get archived-count current-stats) (to-uint archived-delta))
        (get archived-count current-stats)
      ))
    )
    (map-set user-stats
      { user: user }
      {
        total-emails: new-emails,
        total-categories: new-categories,
        archived-count: new-archived,
        last-activity: stacks-block-height
      }
    )
  )
)

;; Public Functions

;; Create a new category for organizing emails
(define-public (create-category (name (string-utf8 128)) (description (string-utf8 256)) (min-conf uint) (max-conf uint))
  (let
    (
      (category-id (+ (var-get category-counter) u1))
    )
    (asserts! (is-valid-confidence min-conf) err-invalid-confidence)
    (asserts! (is-valid-confidence max-conf) err-invalid-confidence)
    (asserts! (<= min-conf max-conf) err-invalid-confidence)
    
    (map-set categories
      { category-id: category-id }
      {
        name: name,
        description: description,
        min-confidence: min-conf,
        max-confidence: max-conf,
        email-count: u0,
        owner: tx-sender,
        created-at: stacks-block-height
      }
    )
    
    (map-set user-category-list
      { user: tx-sender, category-id: category-id }
      { exists: true }
    )
    
    (var-set category-counter category-id)
    (var-set total-categories (+ (var-get total-categories) u1))
    (update-user-stats tx-sender 0 1 0)
    
    (ok category-id)
  )
)

;; Add a new email to the system
(define-public (add-email (sender (string-ascii 256)) (subject (string-utf8 256)) (category-id uint) (confidence uint))
  (let
    (
      (email-id (+ (var-get total-emails) u1))
      (category (unwrap! (map-get? categories { category-id: category-id }) err-not-found))
    )
    (asserts! (is-valid-confidence confidence) err-invalid-confidence)
    (asserts! (is-eq (get owner category) tx-sender) err-unauthorized)
    (asserts! (and (>= confidence (get min-confidence category)) (<= confidence (get max-confidence category))) err-invalid-confidence)
    
    (map-set emails
      { email-id: email-id }
      {
        sender: sender,
        subject: subject,
        category-id: category-id,
        confidence-score: confidence,
        owner: tx-sender,
        created-at: stacks-block-height,
        archived: false
      }
    )
    
    (map-set user-email-list
      { user: tx-sender, email-id: email-id }
      { exists: true }
    )
    
    (map-set category-email-map
      { category-id: category-id, email-id: email-id }
      { exists: true }
    )
    
    (map-set categories
      { category-id: category-id }
      (merge category { email-count: (+ (get email-count category) u1) })
    )
    
    (var-set total-emails email-id)
    (update-user-stats tx-sender 1 0 0)
    
    (ok email-id)
  )
)

;; Archive an email
(define-public (archive-email (email-id uint))
  (let
    (
      (email (unwrap! (map-get? emails { email-id: email-id }) err-not-found))
    )
    (asserts! (is-eq (get owner email) tx-sender) err-unauthorized)
    (asserts! (not (get archived email)) err-already-exists)
    
    (map-set emails
      { email-id: email-id }
      (merge email { archived: true })
    )
    
    (update-user-stats tx-sender 0 0 1)
    
    (ok true)
  )
)

;; Update email confidence score
(define-public (update-confidence (email-id uint) (new-confidence uint))
  (let
    (
      (email (unwrap! (map-get? emails { email-id: email-id }) err-not-found))
      (category (unwrap! (map-get? categories { category-id: (get category-id email) }) err-not-found))
    )
    (asserts! (is-eq (get owner email) tx-sender) err-unauthorized)
    (asserts! (is-valid-confidence new-confidence) err-invalid-confidence)
    (asserts! (and (>= new-confidence (get min-confidence category)) (<= new-confidence (get max-confidence category))) err-invalid-confidence)
    
    (map-set emails
      { email-id: email-id }
      (merge email { confidence-score: new-confidence })
    )
    
    (ok true)
  )
)

;; Move email to different category
(define-public (move-email-to-category (email-id uint) (new-category-id uint))
  (let
    (
      (email (unwrap! (map-get? emails { email-id: email-id }) err-not-found))
      (old-category-id (get category-id email))
      (old-category (unwrap! (map-get? categories { category-id: old-category-id }) err-not-found))
      (new-category (unwrap! (map-get? categories { category-id: new-category-id }) err-not-found))
    )
    (asserts! (is-eq (get owner email) tx-sender) err-unauthorized)
    (asserts! (is-eq (get owner new-category) tx-sender) err-unauthorized)
    (asserts! (and (>= (get confidence-score email) (get min-confidence new-category)) 
                   (<= (get confidence-score email) (get max-confidence new-category))) err-invalid-confidence)
    
    ;; Update email
    (map-set emails
      { email-id: email-id }
      (merge email { category-id: new-category-id })
    )
    
    ;; Update old category count
    (map-set categories
      { category-id: old-category-id }
      (merge old-category { email-count: (- (get email-count old-category) u1) })
    )
    
    ;; Update new category count
    (map-set categories
      { category-id: new-category-id }
      (merge new-category { email-count: (+ (get email-count new-category) u1) })
    )
    
    ;; Update mappings
    (map-delete category-email-map { category-id: old-category-id, email-id: email-id })
    (map-set category-email-map { category-id: new-category-id, email-id: email-id } { exists: true })
    
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-email (email-id uint))
  (ok (map-get? emails { email-id: email-id }))
)

(define-read-only (get-category (category-id uint))
  (ok (map-get? categories { category-id: category-id }))
)

(define-read-only (get-user-stats (user principal))
  (ok (map-get? user-stats { user: user }))
)

(define-read-only (get-total-emails)
  (ok (var-get total-emails))
)

(define-read-only (get-total-categories)
  (ok (var-get total-categories))
)

(define-read-only (check-user-email (user principal) (email-id uint))
  (ok (default-to false (get exists (map-get? user-email-list { user: user, email-id: email-id }))))
)

(define-read-only (check-category-email (category-id uint) (email-id uint))
  (ok (default-to false (get exists (map-get? category-email-map { category-id: category-id, email-id: email-id }))))
)

;; title: newsletter-nesting-doll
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

