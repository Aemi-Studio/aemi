; id: isAlphanumeric
; claim: formal contract and trap-freedom proof for ASCII.isAlphanumeric(_:)
; expect: unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isAlphanumeric_ensures_1 (postcondition `implies(result, (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122))` holds on all exit paths)
(push)
(assert (and true (not (=> (or (or (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8)))) (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8)))) (or (or (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8))) (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8)))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8))))))))
(check-sat)
(pop)
