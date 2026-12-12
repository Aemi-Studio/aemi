; id: clampedSequenceLimit
; claim: formal contract and trap-freedom proof for XORNonceSequencer.clampedSequenceLimit(_:)
; expect: unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |requested| (_ BitVec 64))

; obligation: clampedSequenceLimit_trap-freedom_1 (checked `-` does not overflow)
(push)
(assert (and true (not (= (bvsub ((_ zero_extend 1) #xffffffffffffffff) ((_ zero_extend 1) (_ bv1 64))) ((_ zero_extend 1) ((_ extract 63 0) (bvsub ((_ zero_extend 1) #xffffffffffffffff) ((_ zero_extend 1) (_ bv1 64)))))))))
(check-sat)
(pop)

; obligation: clampedSequenceLimit_trap-freedom_2 (checked `-` does not overflow)
(push)
(assert (and (not (bvult |requested| (bvsub #xffffffffffffffff (_ bv1 64)))) (not (= (bvsub ((_ zero_extend 1) #xffffffffffffffff) ((_ zero_extend 1) (_ bv1 64))) ((_ zero_extend 1) ((_ extract 63 0) (bvsub ((_ zero_extend 1) #xffffffffffffffff) ((_ zero_extend 1) (_ bv1 64)))))))))
(check-sat)
(pop)

; obligation: clampedSequenceLimit_ensures_1 (postcondition `result < 18446744073709551615` holds on all exit paths)
(push)
(assert (and true (not (bvult (ite (bvult |requested| (bvsub #xffffffffffffffff (_ bv1 64))) |requested| (bvsub #xffffffffffffffff (_ bv1 64))) (_ bv18446744073709551615 64)))))
(check-sat)
(pop)

; obligation: clampedSequenceLimit_ensures_2 (postcondition `result <= requested` holds on all exit paths)
(push)
(assert (and true (not (bvule (ite (bvult |requested| (bvsub #xffffffffffffffff (_ bv1 64))) |requested| (bvsub #xffffffffffffffff (_ bv1 64))) |requested|))))
(check-sat)
(pop)
