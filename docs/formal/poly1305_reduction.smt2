; Theorem 10b (QF_BV): Poly1305 branchless final reduction == H mod (2^130 - 5) for ALL H in [0, 2^130 - 1].
; Source: Sources/CAemiAEAD/adf_chacha_scalar.c (poly1305_finish)
(set-logic QF_BV)
(declare-const h0 (_ BitVec 32))
(declare-const h1 (_ BitVec 32))
(declare-const h2 (_ BitVec 32))
(declare-const h3 (_ BitVec 32))
(declare-const h4 (_ BitVec 32))

(define-fun m26 () (_ BitVec 32) (_ bv67108863 32))
(assert (bvule h0 m26)) (assert (bvule h1 m26)) (assert (bvule h2 m26))
(assert (bvule h3 m26)) (assert (bvule h4 m26))

(define-fun g0_raw () (_ BitVec 32) (bvadd h0 (_ bv5 32)))
(define-fun c0 () (_ BitVec 32) (bvlshr g0_raw (_ bv26 32)))
(define-fun g0 () (_ BitVec 32) (bvand g0_raw m26))

(define-fun g1_raw () (_ BitVec 32) (bvadd h1 c0))
(define-fun c1 () (_ BitVec 32) (bvlshr g1_raw (_ bv26 32)))
(define-fun g1 () (_ BitVec 32) (bvand g1_raw m26))

(define-fun g2_raw () (_ BitVec 32) (bvadd h2 c1))
(define-fun c2 () (_ BitVec 32) (bvlshr g2_raw (_ bv26 32)))
(define-fun g2 () (_ BitVec 32) (bvand g2_raw m26))

(define-fun g3_raw () (_ BitVec 32) (bvadd h3 c2))
(define-fun c3 () (_ BitVec 32) (bvlshr g3_raw (_ bv26 32)))
(define-fun g3 () (_ BitVec 32) (bvand g3_raw m26))

(define-fun g4 () (_ BitVec 32) (bvsub (bvadd h4 c3) (_ bv67108864 32)))
(define-fun mask () (_ BitVec 32) (bvsub (bvlshr g4 (_ bv31 32)) (_ bv1 32)))
(define-fun nmask () (_ BitVec 32) (bvnot mask))

(define-fun r0 () (_ BitVec 32) (bvor (bvand h0 nmask) (bvand g0 mask)))
(define-fun r1 () (_ BitVec 32) (bvor (bvand h1 nmask) (bvand g1 mask)))
(define-fun r2 () (_ BitVec 32) (bvor (bvand h2 nmask) (bvand g2 mask)))
(define-fun r3 () (_ BitVec 32) (bvor (bvand h3 nmask) (bvand g3 mask)))
(define-fun r4 () (_ BitVec 32) (bvor (bvand h4 nmask) (bvand g4 mask)))

(define-fun z132 ((x (_ BitVec 32))) (_ BitVec 132) ((_ zero_extend 100) x))
(define-fun combine ((a0 (_ BitVec 32)) (a1 (_ BitVec 32)) (a2 (_ BitVec 32)) (a3 (_ BitVec 32)) (a4 (_ BitVec 32))) (_ BitVec 132)
  (bvadd (z132 a0)
         (bvadd (bvshl (z132 a1) (_ bv26 132))
                (bvadd (bvshl (z132 a2) (_ bv52 132))
                       (bvadd (bvshl (z132 a3) (_ bv78 132))
                              (bvshl (z132 a4) (_ bv104 132)))))))

(define-fun H () (_ BitVec 132) (combine h0 h1 h2 h3 h4))
(define-fun R () (_ BitVec 132) (combine r0 r1 r2 r3 r4))
(define-fun P () (_ BitVec 132) (bvsub (bvshl (_ bv1 132) (_ bv130 132)) (_ bv5 132)))
(define-fun spec () (_ BitVec 132) (ite (bvuge H P) (bvsub H P) H))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (= R spec)))
(check-sat)
(pop 1)
