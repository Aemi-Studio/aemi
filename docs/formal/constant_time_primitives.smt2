; Theorems 4 & 8 (QF_BV): Constant-time equality & conditional move exactness over full bit-widths.
; Sources:
;   - Sources/CAemiMLKEM/adf_mlkem_cpu.c (adf_mlkem_equal, adf_mlkem_cmov)
;   - Sources/CAemiAEAD/adf_aead_cpu.c   (adf_aead_equal)
;   - Sources/CAemiArgon2/adf_crypto_secure.c (adf_crypto_equal)
;   - Sources/CAemiKernels/adf_ct.c      (adf_ct_memeq)
(set-logic QF_BV)

; 1. Unconditional 32-bit equal finalizer: 1 - ((diff | -diff) >> 31)
(declare-const diff (_ BitVec 32))
(define-fun ct_eq32 () (_ BitVec 32) (bvsub (_ bv1 32) (bvlshr (bvor diff (bvneg diff)) (_ bv31 32))))
(define-fun spec_eq32 () (_ BitVec 32) (ite (= diff (_ bv0 32)) (_ bv1 32) (_ bv0 32)))

; 2. 8-bit diff finalizers (adf_crypto_equal & adf_ct_memeq)
(declare-const d8 (_ BitVec 8))
(define-fun d32 () (_ BitVec 32) ((_ zero_extend 24) d8))
(define-fun spec_eq8 () (_ BitVec 32) (ite (= d8 (_ bv0 8)) (_ bv1 32) (_ bv0 32)))
(define-fun argon2_eq () (_ BitVec 32) (bvand (_ bv1 32) (bvlshr (bvsub d32 (_ bv1 32)) (_ bv8 32))))
(define-fun kernels_eq () (_ BitVec 32) (bvlshr (bvsub d32 (_ bv1 32)) (_ bv31 32)))

; 3. Constant-time cmov: mask = -((c | -c) >> 31); out = dst ^ (mask & (dst ^ src))
(declare-const dst (_ BitVec 8))
(declare-const src (_ BitVec 8))
(declare-const cond (_ BitVec 8))
(define-fun c32 () (_ BitVec 32) ((_ zero_extend 24) cond))
(define-fun mask8 () (_ BitVec 8) ((_ extract 7 0) (bvneg (bvlshr (bvor c32 (bvneg c32)) (_ bv31 32)))))
(define-fun ct_cmov () (_ BitVec 8) (bvxor dst (bvand mask8 (bvxor dst src))))
(define-fun spec_cmov () (_ BitVec 8) (ite (= cond (_ bv0 8)) dst src))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and (= ct_eq32 spec_eq32) (= argon2_eq spec_eq8) (= kernels_eq spec_eq8) (= ct_cmov spec_cmov))))
(check-sat)
(pop 1)
