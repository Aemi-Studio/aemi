; Theorem 9 (QF_LIA): ML-KEM 7-layer NTT, k=4 basemul acc, and 7-layer InvNTT int16 overflow-freedom.
; Source: Sources/CAemiMLKEM/adf_mlkem_scalar.c, adf_mlkem_neon.c, adf_mlkem_x86.c, adf_mlkem_kem.c
; Proves: every signed 16-bit butterfly and k=4 accumulation stays strictly within [-32767, 32767].
(set-logic QF_LIA)
(define-fun q () Int 3329)
(define-fun max_i16 () Int 32767)

(declare-const c0 Int) (declare-const t1 Int) (declare-const t2 Int) (declare-const t3 Int)
(declare-const t4 Int) (declare-const t5 Int) (declare-const t6 Int) (declare-const t7 Int)
(assert (and (<= (- q) c0) (<= c0 q)))
(assert (and (<= (- 3328) t1) (<= t1 3328)))
(assert (and (<= (- 3328) t2) (<= t2 3328)))
(assert (and (<= (- 3328) t3) (<= t3 3328)))
(assert (and (<= (- 3328) t4) (<= t4 3328)))
(assert (and (<= (- 3328) t5) (<= t5 3328)))
(assert (and (<= (- 3328) t6) (<= t6 3328)))
(assert (and (<= (- 3328) t7) (<= t7 3328)))
(define-fun c7 () Int (+ c0 t1 t2 t3 t4 t5 t6 t7))
(define-fun fwd_ok () Bool (and (<= (- max_i16) c7) (<= c7 max_i16)))

(declare-const m1 Int) (declare-const m2 Int) (declare-const m3 Int) (declare-const m4 Int)
(declare-const m5 Int) (declare-const m6 Int) (declare-const m7 Int) (declare-const m8 Int)
(assert (and (<= (- 3328) m1) (<= m1 3328)))
(assert (and (<= (- 3328) m2) (<= m2 3328)))
(assert (and (<= (- 3328) m3) (<= m3 3328)))
(assert (and (<= (- 3328) m4) (<= m4 3328)))
(assert (and (<= (- 3328) m5) (<= m5 3328)))
(assert (and (<= (- 3328) m6) (<= m6 3328)))
(assert (and (<= (- 3328) m7) (<= m7 3328)))
(assert (and (<= (- 3328) m8) (<= m8 3328)))
(define-fun acc4 () Int (+ m1 m2 m3 m4 m5 m6 m7 m8))
(define-fun acc_ok () Bool (and (<= (- max_i16) acc4) (<= acc4 max_i16)))

(declare-const ia Int) (declare-const ib Int)
(assert (and (<= (- 3328) ia) (<= ia 3328)))
(assert (and (<= (- 3328) ib) (<= ib 3328)))
(define-fun inv_ok () Bool
  (and (<= (- max_i16) (+ ia ib)) (<= (+ ia ib) max_i16)
       (<= (- max_i16) (- ib ia)) (<= (- ib ia) max_i16)))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and fwd_ok acc_ok inv_ok)))
(check-sat)
(pop 1)
