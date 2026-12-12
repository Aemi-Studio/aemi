; Theorem 11 (QF_BV): AES-GCM & ChaCha20 32-bit counter non-wrap & 64-bit length non-overflow.
; Source: Sources/CAemiAEAD/include/CAemiAEAD.h, Sources/CAemiAEAD/adf_aead_cpu.c
; Proves:
;   1. Exact hex literals in CAemiAEAD.h match spec formulas (2^36 - 32, 2^61 - 1, (2^32 - 1)*64)
;   2. AES-GCM: counter starts at 2 and NEVER wraps to 0 or collides with J0 = 1
;   3. AES-GCM: len * 8 and aad_len * 8 NEVER overflow uint64_t
;   4. ChaCha20-Poly1305: counter starts at 1 and NEVER wraps to 0 (the Poly1305 OTK block).
; expect: sat unsat
(set-logic QF_BV)
(declare-const gcm_len (_ BitVec 64))
(declare-const gcm_aad (_ BitVec 64))
(declare-const cc_len  (_ BitVec 64))

(define-fun hex_gcm_pt  () (_ BitVec 64) #x0000000fffffffe0)
(define-fun hex_gcm_aad () (_ BitVec 64) #x1fffffffffffffff)
(define-fun hex_cc_pt   () (_ BitVec 64) #x0000003fffffffc0)

(define-fun spec_gcm_pt  () (_ BitVec 64) (bvsub (bvshl (_ bv1 64) (_ bv36 64)) (_ bv32 64)))
(define-fun spec_gcm_aad () (_ BitVec 64) (bvsub (bvshl (_ bv1 64) (_ bv61 64)) (_ bv1 64)))
(define-fun spec_cc_pt   () (_ BitVec 64) (bvmul (_ bv4294967295 64) (_ bv64 64)))

(define-fun hex_ok () Bool
  (and (= hex_gcm_pt spec_gcm_pt) (= hex_gcm_aad spec_gcm_aad) (= hex_cc_pt spec_cc_pt)))

(assert (bvule gcm_len hex_gcm_pt))
(assert (bvule gcm_aad hex_gcm_aad))
(assert (bvule cc_len  hex_cc_pt))

(define-fun gcm_blocks () (_ BitVec 64) (bvlshr (bvadd gcm_len (_ bv15 64)) (_ bv4 64)))
(define-fun gcm_ctr_ok () Bool
  (=> (bvugt gcm_blocks (_ bv0 64))
      (bvule (bvadd gcm_blocks (_ bv1 64)) (_ bv4294967295 64))))
(define-fun gcm_bits_ok () Bool
  (and (= (bvlshr (bvshl gcm_len (_ bv3 64)) (_ bv3 64)) gcm_len)
       (= (bvlshr (bvshl gcm_aad (_ bv3 64)) (_ bv3 64)) gcm_aad)))
(define-fun cc_blocks () (_ BitVec 64) (bvlshr (bvadd cc_len (_ bv63 64)) (_ bv6 64)))
(define-fun cc_ctr_ok () Bool (bvule cc_blocks (_ bv4294967295 64)))

; 1. Non-vacuity witness: model + preconditions must be satisfiable (expected: sat)
(check-sat)

; 2. Safety theorem: negated invariant must admit zero counterexamples (expected: unsat)
(push 1)
(assert (not (and hex_ok gcm_ctr_ok gcm_bits_ok cc_ctr_ok)))
(check-sat)
(pop 1)
