; Theorems 2 & 3 (QF_BV): ML-KEM Barrett reduction & branchless csubq_canon across ALL 65,536 int16.
; Source: Sources/CAemiMLKEM/adf_mlkem_scalar.c, adf_mlkem_neon.c, adf_mlkem_x86.c
; Proves:
;   1. barrett_scalar(a) == a (mod 3329) and |barrett_scalar(a)| <= 1664
;   2. barrett_neon(a) == barrett_avx2(a) == barrett_scalar(a) BIT-FOR-BIT
;   3. csubq_canon(a) in [0, 3328] and csubq_canon(a) == a (mod 3329).
; expect: sat unsat
(set-logic QF_BV)
(declare-const a (_ BitVec 16))
(define-fun s32 ((x (_ BitVec 16))) (_ BitVec 32) ((_ sign_extend 16) x))

(define-fun q16 () (_ BitVec 16) (_ bv3329 16))
(define-fun q32 () (_ BitVec 32) (_ bv3329 32))
(define-fun v32 () (_ BitVec 32) (_ bv20159 32))

(define-fun t_sc () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvadd (bvmul v32 (s32 a)) (bvshl (_ bv1 32) (_ bv25 32))) (_ bv26 32))))
(define-fun bar_sc () (_ BitVec 16) (bvsub a (bvmul t_sc q16)))

(define-fun h_ne () (_ BitVec 16) ((_ extract 31 16) (bvshl (bvmul (s32 a) v32) (_ bv1 32))))
(define-fun t_ne () (_ BitVec 16) ((_ extract 15 0) (bvashr (bvadd (s32 h_ne) (_ bv1024 32)) (_ bv11 32))))
(define-fun bar_ne () (_ BitVec 16) (bvsub a (bvmul t_ne q16)))

(define-fun h_av () (_ BitVec 16) ((_ extract 31 16) (bvmul (s32 a) v32)))
(define-fun t_av () (_ BitVec 16) (bvashr (bvadd h_av (_ bv512 16)) (_ bv10 16)))
(define-fun bar_av () (_ BitVec 16) (bvsub a (bvmul t_av q16)))

(define-fun canon () (_ BitVec 16)
  (bvadd bar_sc (bvand (bvashr bar_sc (_ bv15 16)) q16)))

(define-fun ok_bar () Bool
  (and (= (bvsub (s32 bar_sc) (s32 a)) (bvneg (bvmul (s32 t_sc) q32)))
       (bvsle (bvneg (_ bv1664 16)) bar_sc)
       (bvsle bar_sc (_ bv1664 16))))
(define-fun ok_canon () Bool
  (and (or (= canon bar_sc) (= (bvsub (s32 canon) (s32 bar_sc)) q32))
       (bvsle (_ bv0 16) canon)
       (bvslt canon q16)))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and ok_bar ok_canon (= bar_ne bar_sc) (= bar_av bar_sc))))
(check-sat)
(pop 1)
