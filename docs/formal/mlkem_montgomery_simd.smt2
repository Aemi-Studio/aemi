; Theorem 1b (QF_BV): ML-KEM Montgomery fqmul congruence, output bound, and NEON == AVX2 == scalar.
; Source: Sources/CAemiMLKEM/adf_mlkem_scalar.c, adf_mlkem_neon.c, adf_mlkem_x86.c
; Proves: for ALL 32-bit signed products p with |p| < 2^30 (superset of all |a|,|b| <= 32767):
;   1. Exact Euclidean witness: scalar_res * 65536 - p == -t * 3329
;   2. ARM64 NEON 5-insn vhsubq_s16(sqdmulh(a,b), sqdmulh(t,q)) == scalar_res BIT-FOR-BIT
;   3. x86-64 AVX2 (mulhi(a,b) - mulhi(t,q)) == scalar_res BIT-FOR-BIT
;   4. Whenever |p| <= 32767 * 3329: -3329 < scalar_res < 3329.
; expect: sat unsat
(set-logic QF_BV)
(declare-const p (_ BitVec 32))
(assert (bvslt (bvneg (_ bv1073741824 32)) p))
(assert (bvslt p (_ bv1073741824 32)))

(define-fun s32 ((x (_ BitVec 16))) (_ BitVec 32) ((_ sign_extend 16) x))
(define-fun s64 ((x (_ BitVec 32))) (_ BitVec 64) ((_ sign_extend 32) x))
(define-fun q16 () (_ BitVec 16) (_ bv3329 16))
(define-fun q32 () (_ BitVec 32) (_ bv3329 32))
(define-fun qinv16 () (_ BitVec 16) (bvneg (_ bv3327 16)))

(define-fun lo16 () (_ BitVec 16) ((_ extract 15 0) p))
(define-fun t16 () (_ BitVec 16) (bvmul lo16 qinv16))
(define-fun scalar_res () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvsub p (bvmul (s32 t16) q32)) (_ bv16 32))))

(define-fun hi_ab_neon () (_ BitVec 16) ((_ extract 31 16) (bvshl p (_ bv1 32))))
(define-fun hi_tq_neon () (_ BitVec 16) ((_ extract 31 16) (bvshl (bvmul (s32 t16) q32) (_ bv1 32))))
(define-fun neon_res () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvsub (s32 hi_ab_neon) (s32 hi_tq_neon)) (_ bv1 32))))

(define-fun hi_ab_avx2 () (_ BitVec 16) ((_ extract 31 16) p))
(define-fun hi_tq_avx2 () (_ BitVec 16) ((_ extract 31 16) (bvmul (s32 t16) q32)))
(define-fun avx2_res () (_ BitVec 16) (bvsub hi_ab_avx2 hi_tq_avx2))

(define-fun lhs () (_ BitVec 64) (bvshl (s64 (s32 scalar_res)) (_ bv16 64)))
(define-fun congruent () Bool
  (= (bvsub lhs (s64 p)) (bvneg (bvmul (s64 (s32 t16)) (_ bv3329 64)))))
(define-fun p_red () Bool
  (and (bvsle (bvneg (_ bv109081343 32)) p) (bvsle p (_ bv109081343 32))))
(define-fun bounded () Bool
  (=> p_red (and (bvslt (bvneg q16) scalar_res) (bvslt scalar_res q16))))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and congruent bounded (= neon_res scalar_res) (= avx2_res scalar_res))))
(check-sat)
(pop 1)
