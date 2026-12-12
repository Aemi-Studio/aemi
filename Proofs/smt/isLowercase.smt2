; id: isLowercase
; claim: formal contract and trap-freedom proof for ASCII.isLowercase(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isLowercase_ensures_1 (postcondition `implies(result, b >= 97 && b <= 122)` holds on all exit paths)
(push)
(assert (and true (not (=> (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8)))))))
(check-sat)
(pop)

; obligation: isLowercase_ensures_2 (postcondition `implies(b < 97 || b > 122, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (bvult |b| (_ bv97 8)) (bvugt |b| (_ bv122 8))) (not (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8))))))))
(check-sat)
(pop)
