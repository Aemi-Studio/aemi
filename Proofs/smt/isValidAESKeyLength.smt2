; id: isValidAESKeyLength
; claim: formal contract and trap-freedom proof for AESGCM.isValidAESKeyLength(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |count| (_ BitVec 64))

; obligation: isValidAESKeyLength_ensures_1 (postcondition `implies(result, count == 16 || count == 32)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (= |count| (_ bv16 64)) (= |count| (_ bv32 64))) (or (= |count| (_ bv16 64)) (= |count| (_ bv32 64)))))))
(check-sat)
(pop)

; obligation: isValidAESKeyLength_ensures_2 (postcondition `implies(count != 16 && count != 32, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (and (not (= |count| (_ bv16 64))) (not (= |count| (_ bv32 64)))) (not (or (= |count| (_ bv16 64)) (= |count| (_ bv32 64))))))))
(check-sat)
(pop)
