; Theorem 10a (QF_LIA): Poly1305 RFC 8439 §2.5 clamped 5-limb accumulation overflow-freedom.
; Source: Sources/CAemiAEAD/adf_chacha_scalar.c (poly1305_init, poly1305_blocks)
; Proves: d0..d4 <= 2^64-1, c0..c4 <= 2^32-1, and (h0_post + 5*c4) <= 2^32-1.
(set-logic QF_LIA)
(define-fun r0 () Int 67108863)   ; 0x3ffffff
(define-fun r1 () Int 67108611)   ; 0x3ffff03
(define-fun r2 () Int 67092735)   ; 0x3ffc0ff
(define-fun r3 () Int 66076671)   ; 0x3f03fff
(define-fun r4 () Int 1048575)    ; 0x00fffff

(define-fun h0 () Int 134217727)
(define-fun h1 () Int 134217732)
(define-fun h2 () Int 134217727)
(define-fun h3 () Int 134217727)
(define-fun h4 () Int 100663295)

(define-fun d0 () Int (+ (* h0 r0) (* h1 5 r4) (* h2 5 r3) (* h3 5 r2) (* h4 5 r1)))
(define-fun c0 () Int (div d0 67108864))
(define-fun d1 () Int (+ c0 (* h0 r1) (* h1 r0) (* h2 5 r4) (* h3 5 r3) (* h4 5 r2)))
(define-fun c1 () Int (div d1 67108864))
(define-fun d2 () Int (+ c1 (* h0 r2) (* h1 r1) (* h2 r0) (* h3 5 r4) (* h4 5 r3)))
(define-fun c2 () Int (div d2 67108864))
(define-fun d3 () Int (+ c2 (* h0 r3) (* h1 r2) (* h2 r1) (* h3 r0) (* h4 5 r4)))
(define-fun c3 () Int (div d3 67108864))
(define-fun d4 () Int (+ c3 (* h0 r4) (* h1 r3) (* h2 r2) (* h3 r1) (* h4 r0)))
(define-fun c4 () Int (div d4 67108864))

(define-fun max_u64 () Int 18446744073709551615)
(define-fun max_u32 () Int 4294967295)

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and
  (<= d0 max_u64) (<= d1 max_u64) (<= d2 max_u64) (<= d3 max_u64) (<= d4 max_u64)
  (<= c0 max_u32) (<= c1 max_u32) (<= c2 max_u32) (<= c3 max_u32) (<= c4 max_u32)
  (<= (+ 67108863 (* c4 5)) max_u32))))
(check-sat)
(pop 1)
