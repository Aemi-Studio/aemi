; id: ringSlot
; claim: formal contract and trap-freedom proof for RingQueue.ringSlot(head:offset:mask:)
; expect: sat unsat unsat unsat
(set-logic QF_BV)
(declare-const |head| (_ BitVec 64))
(declare-const |offset| (_ BitVec 64))
(declare-const |mask| (_ BitVec 64))

; obligation: ringSlot_non_vacuity (preconditions of `RingQueue.ringSlot(head:offset:mask:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |head| (_ bv0 64)) (bvsge |offset| (_ bv0 64)) (bvsge |mask| (_ bv0 64)) (bvsle |head| (_ bv1000000000 64)) (bvsle |offset| (_ bv1000000000 64)) (bvsle |mask| (_ bv1000000000 64))))
(check-sat)
(pop)

; obligation: ringSlot_trap-freedom_1 (checked `+` does not overflow)
(push)
(assert (and (and (bvsge |head| (_ bv0 64)) (bvsge |offset| (_ bv0 64)) (bvsge |mask| (_ bv0 64)) (bvsle |head| (_ bv1000000000 64)) (bvsle |offset| (_ bv1000000000 64)) (bvsle |mask| (_ bv1000000000 64))) (not (= (bvadd ((_ sign_extend 1) |head|) ((_ sign_extend 1) |offset|)) ((_ sign_extend 1) ((_ extract 63 0) (bvadd ((_ sign_extend 1) |head|) ((_ sign_extend 1) |offset|))))))))
(check-sat)
(pop)

; obligation: ringSlot_ensures_1 (postcondition `result >= 0` holds on all exit paths)
(push)
(assert (and (and (bvsge |head| (_ bv0 64)) (bvsge |offset| (_ bv0 64)) (bvsge |mask| (_ bv0 64)) (bvsle |head| (_ bv1000000000 64)) (bvsle |offset| (_ bv1000000000 64)) (bvsle |mask| (_ bv1000000000 64))) (not (bvsge (bvand (bvadd |head| |offset|) |mask|) (_ bv0 64)))))
(check-sat)
(pop)

; obligation: ringSlot_ensures_2 (postcondition `result <= mask` holds on all exit paths)
(push)
(assert (and (and (bvsge |head| (_ bv0 64)) (bvsge |offset| (_ bv0 64)) (bvsge |mask| (_ bv0 64)) (bvsle |head| (_ bv1000000000 64)) (bvsle |offset| (_ bv1000000000 64)) (bvsle |mask| (_ bv1000000000 64))) (not (bvsle (bvand (bvadd |head| |offset|) |mask|) |mask|))))
(check-sat)
(pop)
