; id: isAlpha
; claim: formal contract and trap-freedom proof for ASCII.isAlpha(_:)
; expect: unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isAlpha_ensures_1 (postcondition `implies(result, (b >= 65 && b <= 90) || (b >= 97 && b <= 122))` holds on all exit paths)
(push)
(assert (and true (not (=> (or (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8)))) (or (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv90 8))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv122 8))))))))
(check-sat)
(pop)
