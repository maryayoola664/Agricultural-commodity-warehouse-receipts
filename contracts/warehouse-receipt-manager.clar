;; warehouse-receipt-manager
;; Agricultural commodity warehouse receipts smart contract
;; Manages grain storage receipts, ownership tracking, collateral lending, quality verification, and delivery coordination

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-quantity (err u104))
(define-constant err-collateral-locked (err u105))
(define-constant err-invalid-status (err u106))
(define-constant err-not-warehouse (err u107))
(define-constant err-not-inspector (err u108))
(define-constant err-insufficient-quantity (err u109))

;; Quality grade constants
(define-constant grade-premium u1)
(define-constant grade-standard u2)
(define-constant grade-substandard u3)

;; Receipt status constants
(define-constant status-active u1)
(define-constant status-withdrawn u2)
(define-constant status-expired u3)
(define-constant status-partial u4)

;; Data Variables
(define-data-var receipt-nonce uint u0)
(define-data-var warehouse-operator principal contract-owner)

;; Data Maps

;; Main warehouse receipt storage
(define-map warehouse-receipts
    { receipt-id: uint }
    {
        commodity-type: (string-ascii 50),
        quantity: uint,
        remaining-quantity: uint,
        quality-grade: uint,
        warehouse-location: (string-ascii 100),
        storage-unit: (string-ascii 50),
        owner: principal,
        depositor: principal,
        deposit-timestamp: uint,
        collateral-status: bool,
        lien-holder: (optional principal),
        status: uint,
        moisture-content: uint,
        test-weight: uint
    }
)

;; Quality inspection history
(define-map quality-records
    { receipt-id: uint, inspection-id: uint }
    {
        inspector: principal,
        inspection-timestamp: uint,
        quality-grade: uint,
        moisture-content: uint,
        test-weight: uint,
        damage-percentage: uint,
        notes: (string-ascii 200)
    }
)

;; Transfer history tracking
(define-map transfer-history
    { receipt-id: uint, transfer-id: uint }
    {
        from-owner: principal,
        to-owner: principal,
        transfer-timestamp: uint,
        quantity-transferred: uint,
        transfer-type: (string-ascii 20)
    }
)

;; Delivery authorizations
(define-map delivery-authorizations
    { receipt-id: uint, delivery-id: uint }
    {
        authorized-by: principal,
        authorized-to: principal,
        authorization-timestamp: uint,
        delivery-quantity: uint,
        delivery-status: (string-ascii 20),
        completion-timestamp: (optional uint)
    }
)

;; Authorized warehouses
(define-map authorized-warehouses
    { warehouse: principal }
    { authorized: bool, warehouse-name: (string-ascii 100) }
)

;; Authorized inspectors
(define-map authorized-inspectors
    { inspector: principal }
    { authorized: bool, certification-id: (string-ascii 50) }
)

;; Receipt counters for nested maps
(define-map inspection-counters { receipt-id: uint } { count: uint })
(define-map transfer-counters { receipt-id: uint } { count: uint })
(define-map delivery-counters { receipt-id: uint } { count: uint })

;; Authorization functions

(define-public (authorize-warehouse (warehouse principal) (warehouse-name (string-ascii 100)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-warehouses 
            { warehouse: warehouse }
            { authorized: true, warehouse-name: warehouse-name }
        ))
    )
)

(define-public (authorize-inspector (inspector principal) (certification-id (string-ascii 50)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-inspectors
            { inspector: inspector }
            { authorized: true, certification-id: certification-id }
        ))
    )
)

;; Helper function to check warehouse authorization
(define-private (is-authorized-warehouse (warehouse principal))
    (default-to false 
        (get authorized (map-get? authorized-warehouses { warehouse: warehouse }))
    )
)

;; Helper function to check inspector authorization
(define-private (is-authorized-inspector (inspector principal))
    (default-to false
        (get authorized (map-get? authorized-inspectors { inspector: inspector }))
    )
)

;; Core warehouse receipt functions

(define-public (issue-receipt 
    (commodity-type (string-ascii 50))
    (quantity uint)
    (quality-grade uint)
    (warehouse-location (string-ascii 100))
    (storage-unit (string-ascii 50))
    (owner principal)
    (moisture-content uint)
    (test-weight uint)
)
    (let
        (
            (receipt-id (+ (var-get receipt-nonce) u1))
        )
        (asserts! (is-authorized-warehouse tx-sender) err-not-warehouse)
        (asserts! (> quantity u0) err-invalid-quantity)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            {
                commodity-type: commodity-type,
                quantity: quantity,
                remaining-quantity: quantity,
                quality-grade: quality-grade,
                warehouse-location: warehouse-location,
                storage-unit: storage-unit,
                owner: owner,
                depositor: owner,
                deposit-timestamp: burn-block-height,
                collateral-status: false,
                lien-holder: none,
                status: status-active,
                moisture-content: moisture-content,
                test-weight: test-weight
            }
        )
        
        (var-set receipt-nonce receipt-id)
        (map-set inspection-counters { receipt-id: receipt-id } { count: u0 })
        (map-set transfer-counters { receipt-id: receipt-id } { count: u0 })
        (map-set delivery-counters { receipt-id: receipt-id } { count: u0 })
        
        (ok receipt-id)
    )
)

(define-public (transfer-receipt (receipt-id uint) (new-owner principal))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (current-owner (get owner receipt))
            (transfer-count (default-to u0 (get count (map-get? transfer-counters { receipt-id: receipt-id }))))
            (new-transfer-id (+ transfer-count u1))
        )
        (asserts! (is-eq tx-sender current-owner) err-unauthorized)
        (asserts! (not (get collateral-status receipt)) err-collateral-locked)
        (asserts! (is-eq (get status receipt) status-active) err-invalid-status)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            (merge receipt { owner: new-owner })
        )
        
        (map-set transfer-history
            { receipt-id: receipt-id, transfer-id: new-transfer-id }
            {
                from-owner: current-owner,
                to-owner: new-owner,
                transfer-timestamp: burn-block-height,
                quantity-transferred: (get remaining-quantity receipt),
                transfer-type: "full-transfer"
            }
        )
        
        (map-set transfer-counters { receipt-id: receipt-id } { count: new-transfer-id })
        (ok true)
    )
)

(define-public (designate-collateral (receipt-id uint) (lender principal))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (current-owner (get owner receipt))
        )
        (asserts! (is-eq tx-sender current-owner) err-unauthorized)
        (asserts! (not (get collateral-status receipt)) err-already-exists)
        (asserts! (is-eq (get status receipt) status-active) err-invalid-status)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            (merge receipt { 
                collateral-status: true,
                lien-holder: (some lender)
            })
        )
        (ok true)
    )
)

(define-public (release-collateral (receipt-id uint))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (lender (unwrap! (get lien-holder receipt) err-not-found))
        )
        (asserts! (is-eq tx-sender lender) err-unauthorized)
        (asserts! (get collateral-status receipt) err-invalid-status)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            (merge receipt {
                collateral-status: false,
                lien-holder: none
            })
        )
        (ok true)
    )
)

(define-public (update-quality-grade 
    (receipt-id uint)
    (new-quality-grade uint)
    (moisture-content uint)
    (test-weight uint)
    (damage-percentage uint)
    (notes (string-ascii 200))
)
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (inspection-count (default-to u0 (get count (map-get? inspection-counters { receipt-id: receipt-id }))))
            (new-inspection-id (+ inspection-count u1))
        )
        (asserts! (is-authorized-inspector tx-sender) err-not-inspector)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            (merge receipt {
                quality-grade: new-quality-grade,
                moisture-content: moisture-content,
                test-weight: test-weight
            })
        )
        
        (map-set quality-records
            { receipt-id: receipt-id, inspection-id: new-inspection-id }
            {
                inspector: tx-sender,
                inspection-timestamp: burn-block-height,
                quality-grade: new-quality-grade,
                moisture-content: moisture-content,
                test-weight: test-weight,
                damage-percentage: damage-percentage,
                notes: notes
            }
        )
        
        (map-set inspection-counters { receipt-id: receipt-id } { count: new-inspection-id })
        (ok new-inspection-id)
    )
)

(define-public (authorize-delivery 
    (receipt-id uint)
    (authorized-to principal)
    (delivery-quantity uint)
)
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (current-owner (get owner receipt))
            (delivery-count (default-to u0 (get count (map-get? delivery-counters { receipt-id: receipt-id }))))
            (new-delivery-id (+ delivery-count u1))
        )
        (asserts! (is-eq tx-sender current-owner) err-unauthorized)
        (asserts! (<= delivery-quantity (get remaining-quantity receipt)) err-insufficient-quantity)
        (asserts! (or (is-eq (get status receipt) status-active) (is-eq (get status receipt) status-partial)) err-invalid-status)
        
        (map-set delivery-authorizations
            { receipt-id: receipt-id, delivery-id: new-delivery-id }
            {
                authorized-by: current-owner,
                authorized-to: authorized-to,
                authorization-timestamp: burn-block-height,
                delivery-quantity: delivery-quantity,
                delivery-status: "authorized",
                completion-timestamp: none
            }
        )
        
        (map-set delivery-counters { receipt-id: receipt-id } { count: new-delivery-id })
        (ok new-delivery-id)
    )
)

(define-public (complete-delivery (receipt-id uint) (delivery-id uint))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
            (delivery (unwrap! (map-get? delivery-authorizations { receipt-id: receipt-id, delivery-id: delivery-id }) err-not-found))
            (new-remaining (- (get remaining-quantity receipt) (get delivery-quantity delivery)))
            (new-status (if (is-eq new-remaining u0) status-withdrawn status-partial))
        )
        (asserts! (is-authorized-warehouse tx-sender) err-not-warehouse)
        
        (map-set warehouse-receipts
            { receipt-id: receipt-id }
            (merge receipt {
                remaining-quantity: new-remaining,
                status: new-status
            })
        )
        
        (map-set delivery-authorizations
            { receipt-id: receipt-id, delivery-id: delivery-id }
            (merge delivery {
                delivery-status: "completed",
                completion-timestamp: (some burn-block-height)
            })
        )
        
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-receipt-details (receipt-id uint))
    (ok (map-get? warehouse-receipts { receipt-id: receipt-id }))
)

(define-read-only (get-owner (receipt-id uint))
    (ok (get owner (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found)))
)

(define-read-only (get-collateral-status (receipt-id uint))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
        )
        (ok {
            is-collateral: (get collateral-status receipt),
            lien-holder: (get lien-holder receipt)
        })
    )
)

(define-read-only (get-quality-record (receipt-id uint) (inspection-id uint))
    (ok (map-get? quality-records { receipt-id: receipt-id, inspection-id: inspection-id }))
)

(define-read-only (get-transfer-record (receipt-id uint) (transfer-id uint))
    (ok (map-get? transfer-history { receipt-id: receipt-id, transfer-id: transfer-id }))
)

(define-read-only (get-delivery-authorization (receipt-id uint) (delivery-id uint))
    (ok (map-get? delivery-authorizations { receipt-id: receipt-id, delivery-id: delivery-id }))
)

(define-read-only (verify-receipt (receipt-id uint))
    (let
        (
            (receipt (unwrap! (map-get? warehouse-receipts { receipt-id: receipt-id }) err-not-found))
        )
        (ok {
            exists: true,
            is-active: (or (is-eq (get status receipt) status-active) (is-eq (get status receipt) status-partial)),
            current-owner: (get owner receipt),
            remaining-quantity: (get remaining-quantity receipt)
        })
    )
)

(define-read-only (get-receipt-nonce)
    (ok (var-get receipt-nonce))
)

