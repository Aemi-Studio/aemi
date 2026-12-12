; id: isUppercase
; claim: formal contract and trap-freedom proof for ASCII.isUppercase(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isUppercase_ensures_1 (postcondition `implies(result, b >= 65 && b <= 90)` holds on all exit paths)
(push)
(assert (and true (not (=> (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8))) (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8)))))))
(check-sat)
(pop)

; obligation: isUppercase_ensures_2 (postcondition `implies(b < 65 || b > 90, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (bvult |b| (_ bv65 8)) (bvugt |b| (_ bv90 8))) (not (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8))))))))
(check-sat)
(pop)
