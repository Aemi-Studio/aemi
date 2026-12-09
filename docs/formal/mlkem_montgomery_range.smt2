; Theorem 1a (QF_NIA): ML-KEM Montgomery product range & SQDMULH saturation freedom.
; Source: Sources/CAemiMLKEM/adf_mlkem_scalar.c, adf_mlkem_neon.c, adf_mlkem_x86.c
; Proves: for ALL integers |a| <= 32767 and |b| <= 32767:
;   1. |a * b| < 2^30 (so 2 * a * b fits in signed 32-bit without ARM64 SQDMULH saturation)
;   2. Whenever |b| <= 3329 (zetas, F, R^2, reduced coeffs), |a * b| <= 32767 * 3329.
(set-logic QF_NIA)
(declare-const a Int)
(declare-const b Int)
(assert (and (<= -32767 a) (<= a 32767)))
(assert (and (<= -32767 b) (<= b 32767)))
(define-fun p () Int (* a b))
(define-fun no_sat () Bool (and (< (- 1073741824) p) (< p 1073741824)))
(define-fun red_bound () Bool
  (=> (and (<= -3329 b) (<= b 3329))
      (and (<= (* -32767 3329) p) (<= p (* 32767 3329)))))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and no_sat red_bound)))
(check-sat)
(pop 1)
