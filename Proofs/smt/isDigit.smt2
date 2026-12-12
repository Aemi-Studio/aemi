; id: isDigit
; claim: formal contract and trap-freedom proof for ASCII.isDigit(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isDigit_ensures_1 (postcondition `implies(result, b >= 48 && b <= 57)` holds on all exit paths)
(push)
(assert (and true (not (=> (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8))) (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8)))))))
(check-sat)
(pop)

; obligation: isDigit_ensures_2 (postcondition `implies(b < 48 || b > 57, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (bvult |b| (_ bv48 8)) (bvugt |b| (_ bv57 8))) (not (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8))))))))
(check-sat)
(pop)
