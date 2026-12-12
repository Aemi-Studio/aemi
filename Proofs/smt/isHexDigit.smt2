; id: isHexDigit
; claim: formal contract and trap-freedom proof for ASCII.isHexDigit(_:)
; expect: unsat
(set-logic QF_BV)
(declare-const |b| (_ BitVec 8))

; obligation: isHexDigit_ensures_1 (postcondition `implies(result, (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102))` holds on all exit paths)
(push)
(assert (and true (not (=> (or (or (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8))) (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv70 8)))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv102 8)))) (or (or (and (bvuge |b| (_ bv48 8)) (bvule |b| (_ bv57 8))) (and (bvuge |b| (_ bv65 8)) (bvule |b| (_ bv70 8)))) (and (bvuge |b| (_ bv97 8)) (bvule |b| (_ bv102 8))))))))
(check-sat)
(pop)
