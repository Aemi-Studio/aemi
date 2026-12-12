; id: isValidMLKEMRank
; claim: formal contract and trap-freedom proof for MLKEM.isValidMLKEMRank(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |rank| (_ BitVec 64))

; obligation: isValidMLKEMRank_ensures_1 (postcondition `implies(result, rank >= 2 && rank <= 4)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (and (bvsge |rank| (_ bv2 64)) (bvsle |rank| (_ bv4 64)))))))
(check-sat)
(pop)

; obligation: isValidMLKEMRank_ensures_2 (postcondition `implies(rank < 2 || rank > 4, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (or (bvslt |rank| (_ bv2 64)) (bvsgt |rank| (_ bv4 64))) (not (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))))))))
(check-sat)
(pop)
