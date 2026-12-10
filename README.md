# fMIR — Universal Proof-Carrying Zero-GC MIR & Verified Native Backend

`fMIR` is the shared proof-carrying intermediate representation, static verification suite, and zero-toolchain native compiler backend for the [`fincore-lang`](https://github.com/fincore-lang) ecosystem (`fincore`, `zerogo`, and future zero-GC frontends).

## Highlights

- **Zero-GC Native IR:** First-class deterministic memory & ownership ops (`Alloca`, `RegionEnter`/`Alloc`/`Exit`, `AllocLinear`/`Dealloc`, `Retain`/`Release`/`IsUnique`, `Borrow`/`BorrowMut`/`EndBorrow`).
- **Proof-Carrying + Dialects:** Per-instruction `ProofFlags`, `Assume`/`Assert`/`TrustBoundary`, `ProofLineage` certificates, and MLIR-style `DialectOp` progressive lowering.
- **Unified Verification Engine:** Whole-program Andersen points-to & 5-tier memory planning, CHC / Flix-lattice Int + Float (`gamma-crown`-style) bound propagation, RustHorn prophecy borrow tracking, TLA+-style state-machine invariant checking, GPU eligibility gating, and JSON audit evidence bundles.
- **Zero-Toolchain Native Backends:** Direct machine code emission with zero LLVM/GCC/ld for Linux x86-64 (ELF64 + DWARF v4 + ISLE + Alive2 verifier), Windows x86-64 (PE32+ `.exe`), WebAssembly (Wasm32 + WASI), RP2040 (ARMv6-M Thumb-16 + UF2), and AVR (ATmega32U4 + Intel HEX), validated via a built-in `EvalVM` Triple-Oracle.

See [PLAN.md](PLAN.md) for the full formal specification and implementation roadmap.
