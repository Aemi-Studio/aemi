; id: rotationThreshold
; claim: formal contract and trap-freedom proof for XORNonceSequencer.rotationThreshold(limit:margin:)
; expect: unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |limit| (_ BitVec 64))
(declare-const |margin| (_ BitVec 64))

; obligation: rotationThreshold_trap-freedom_1 (checked `-` does not overflow)
(push)
(assert (and (bvuge |limit| |margin|) (not (= (bvsub ((_ zero_extend 1) |limit|) ((_ zero_extend 1) |margin|)) ((_ zero_extend 1) ((_ extract 63 0) (bvsub ((_ zero_extend 1) |limit|) ((_ zero_extend 1) |margin|))))))))
(check-sat)
(pop)

; obligation: rotationThreshold_ensures_1 (postcondition `result <= limit` holds on all exit paths)
(push)
(assert (and true (not (bvule (ite (bvuge |limit| |margin|) (bvsub |limit| |margin|) (_ bv0 64)) |limit|))))
(check-sat)
(pop)

; obligation: rotationThreshold_ensures_2 (postcondition `implies(margin <= limit, result + margin == limit)` holds on all exit paths)
(push)
(assert (and true (not (=> (bvule |margin| |limit|) (= (bvadd (ite (bvuge |limit| |margin|) (bvsub |limit| |margin|) (_ bv0 64)) |margin|) |limit|)))))
(check-sat)
(pop)

; obligation: rotationThreshold_ensures_3 (postcondition `implies(margin > limit, result == 0)` holds on all exit paths)
(push)
(assert (and true (not (=> (bvugt |margin| |limit|) (= (ite (bvuge |limit| |margin|) (bvsub |limit| |margin|) (_ bv0 64)) (_ bv0 64))))))
(check-sat)
(pop)
