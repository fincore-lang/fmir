# fMIR — Universal Proof-Carrying Zero-GC Mid-Level IR (Trusted Kernel)

`fMIR` is the minimal, zero-dependency, proof-carrying intermediate representation and reference `EvalVM` oracle shared across the [`fincore-lang`](https://github.com/fincore-lang) 4-repo compiler stack:

1. **`fincore-lang/fmir`** (this repo) — Core IR, layout types, MLIR/tMIR-style dialects, pure Layer-2 Total trusted validator, `.fmir` text & binary codecs, semantic diff, and `EvalVM` reference interpreter.
2. **`fincore-lang/fsolve`** — Pure-FinCore CDCL SAT, Bitvector/LIA, CHC/Flix-Lattice Datalog, and `gamma-crown` floating-point bound solver.
3. **`fincore-lang/fverify`** — Formal verification engine (Andersen 5-tier memory planner, CHC + CROWN value-range, RustHorn/Linear borrow & termination checker, TLA+ temporal checker, GPU gate, JSON evidence bundles).
4. **`fincore-lang/fcodegen`** — Proof-preserving optimizer (E-Graph + ISLE + Alive2) and zero-toolchain native backends (x86-64 ELF64/PE32+, Wasm32, RP2040 UF2, AVR HEX).

See [PLAN.md](PLAN.md) for the full ecosystem architecture and roadmap.
