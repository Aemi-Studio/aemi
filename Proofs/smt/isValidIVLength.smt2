; id: isValidIVLength
; claim: formal contract and trap-freedom proof for XORNonceSequencer.isValidIVLength(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |count| (_ BitVec 64))

; obligation: isValidIVLength_ensures_1 (postcondition `implies(result, count == 12)` holds on all exit paths)
(push)
(assert (and true (not (=> (= |count| (_ bv12 64)) (= |count| (_ bv12 64))))))
(check-sat)
(pop)

; obligation: isValidIVLength_ensures_2 (postcondition `implies(count != 12, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (not (= |count| (_ bv12 64))) (not (= |count| (_ bv12 64)))))))
(check-sat)
(pop)
