; id: encapsulationKeyLength
; claim: formal contract and trap-freedom proof for MLKEM.encapsulationKeyLength(rank:)
; expect: sat unsat unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |rank| (_ BitVec 64))

; obligation: encapsulationKeyLength_non_vacuity (preconditions of `MLKEM.encapsulationKeyLength(rank:)` are satisfiable (non-vacuous))
(push)
(assert (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))))
(check-sat)
(pop)

; obligation: encapsulationKeyLength_trap-freedom_1 (checked `*` does not overflow)
(push)
(assert (and (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (not (= (bvmul ((_ sign_extend 64) |rank|) ((_ sign_extend 64) (_ bv384 64))) ((_ sign_extend 64) ((_ extract 63 0) (bvmul ((_ sign_extend 64) |rank|) ((_ sign_extend 64) (_ bv384 64)))))))))
(check-sat)
(pop)

; obligation: encapsulationKeyLength_trap-freedom_2 (checked `+` does not overflow)
(push)
(assert (and (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (not (= (bvadd ((_ sign_extend 1) (bvmul |rank| (_ bv384 64))) ((_ sign_extend 1) (_ bv32 64))) ((_ sign_extend 1) ((_ extract 63 0) (bvadd ((_ sign_extend 1) (bvmul |rank| (_ bv384 64))) ((_ sign_extend 1) (_ bv32 64)))))))))
(check-sat)
(pop)

; obligation: encapsulationKeyLength_ensures_1 (postcondition `result >= 800` holds on all exit paths)
(push)
(assert (and (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (not (bvsge (bvadd (bvmul |rank| (_ bv384 64)) (_ bv32 64)) (_ bv800 64)))))
(check-sat)
(pop)

; obligation: encapsulationKeyLength_ensures_2 (postcondition `result <= 1568` holds on all exit paths)
(push)
(assert (and (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (not (bvsle (bvadd (bvmul |rank| (_ bv384 64)) (_ bv32 64)) (_ bv1568 64)))))
(check-sat)
(pop)

; obligation: encapsulationKeyLength_ensures_3 (postcondition `result == rank * 384 + 32` holds on all exit paths)
(push)
(assert (and (or (or (= |rank| (_ bv2 64)) (= |rank| (_ bv3 64))) (= |rank| (_ bv4 64))) (not (= (bvadd (bvmul |rank| (_ bv384 64)) (_ bv32 64)) (bvadd (bvmul |rank| (_ bv384 64)) (_ bv32 64))))))
(check-sat)
(pop)
