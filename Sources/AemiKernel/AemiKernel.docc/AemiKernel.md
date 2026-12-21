# ``AemiKernel``

The zero-dependency byte, number, ASCII, UTF-8, and hashing kernel shared by every g-cqd engine.

## Overview

`AemiKernel` is the foundation tier: pointer-level byte buffers and readers, variable-length and
little/big-endian integer codecs, overflow-checked arithmetic, ASCII classification, RFC 3629 UTF-8
validation, percent-coding, configurable Base64, and non-cryptographic hashing. It is **Foundation-free**,
**swift-syntax-free**, and carries **no transitive package dependency** beyond the Swift standard
library and `Synchronization` — so the portable `AemiJSONCore` engine and the apple-docs
zero-external-dependency dylib can link it without changing their resolution graphs.

The tier adopts SE-0458 strict memory safety: every unsafe construct is explicitly `unsafe`, so any
new unsafe use is flagged at compile time. The guiding principle is **no traps at trust boundaries**
— size and offset arithmetic on untrusted input returns `nil` (see ``Swift/FixedWidthInteger/checkedAdding(_:)``)
rather than aborting the process.

### Embedded Swift

`AemiKernel` and `AemiKernels` build as Embedded Swift, and must stay that way: WineKit links them, with `CAemiKernels`
and `CAemiCPU`'s feature set, into Wine's `ntdll`, which can carry neither the Swift runtime nor the standard library's
Unicode tables. In these two targets, anything that needs `Synchronization`, Foundation, `Character` or `String`
processing, existentials or key paths is guarded by `#if !hasFeature(Embedded)` (today `ByteBufferPool`,
`HTTPDateParser`, the `Character` helpers of `ASCII`, `LongDecimal` and the `DecimalFloat.double(_:in:)` that ends in
it, `RFC3339DateTime`'s text form, and `KeyedHash.process`'s reading of the environment). `Scripts/check-embedded.sh`, run by CI, builds both for arm64
and x86_64 and fails when the objects need any symbol beyond libc and compiler-rt's CPU model. A consumer outside
SwiftPM compiles `Sources/CAemiKernels/*.c` and `Sources/CAemiCPU/aemi_cpu_features.c` with both targets' `include`
directories, and imports `CAemiKernels` through its shipped module map.

## Topics

### Checked arithmetic

- ``Swift/FixedWidthInteger/checkedAdding(_:)``
- ``Swift/FixedWidthInteger/checkedSubtracting(_:)``
- ``Swift/FixedWidthInteger/checkedMultiplied(by:)``

### Synchronization

- ``Lock``
- ``Locked``

### Byte buffers & readers

- ``ByteReader``
- ``ByteCompare``
- ``ByteBufferPool``
- ``ByteQueue``
- ``RingQueue``
- ``RegionRing``

### Integer & byte codecs

- ``Varint``
- ``Swift/UnsafeRawBufferPointer/loadLE16(_:)``
- ``Swift/UnsafeRawBufferPointer/loadLE32(_:)``
- ``Swift/UnsafeRawBufferPointer/loadLE64(_:)``
- ``Swift/UnsafeRawBufferPointer/loadBE16(_:)``
- ``Swift/UnsafeRawBufferPointer/loadBE32(_:)``
- ``Swift/UnsafeRawBufferPointer/loadBE64(_:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeLE16(_:at:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeLE32(_:at:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeLE64(_:at:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeBE16(_:at:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeBE32(_:at:)``
- ``Swift/UnsafeMutableRawBufferPointer/storeBE64(_:at:)``

### ASCII, hex & UTF-8

- ``ASCII``
- ``Hex``
- ``UTF8Validation``

### Percent-coding

- ``PercentCoding``

### Base64

``Base64`` chooses its strictness per use case through ``Base64/Options``. Use ``Base64/Options/strict``
(or the URL-safe presets) for any text that is signed, hashed, or compared, such as OpenPGP armor: it
accepts exactly one text per byte string. ``Base64/Options/mime`` and ``Base64/Options/pem`` handle
wrapped lines, and ``Base64/Options/lenient`` keeps the historical behavior.

- ``Base64``
- ``Base64/Options``
- ``Base64/AlphabetTable``
- ``Base64/PaddingPolicy``
- ``Base64/TrailingBitsPolicy``
- ``Base64/WhitespacePolicy``
- ``Base64/LineEnding``
- ``Base64/ErrorReporting``
- ``Base64/DecodeError``
- ``Base64/EncodeError``
- ``Base64/AlphabetError``

### Hashing

- ``XXH64``
- ``WyHash``
