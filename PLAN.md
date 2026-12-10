# fMIR Architecture & 4-Repo Ecosystem Plan (`fincore-lang`)

> **Architecture:** 4 orthogonal, zero-GC, pure-FinCore compiler infrastructure repositories with a strictly acyclic dependency DAG (zero LLVM, zero GCC, zero Z3, zero C++).

```text
  Language Frontends:   fincore   |   zerogo   |   (future: zeroc, dsl, ...)
                           \             |            /
                            v            v           v
   [1] fincore-lang/fmir     (Zero deps) — Core IR, Types, Dialects, Validator, Binary/Text, Diff, EvalVM
   [2] fincore-lang/fsolve   (Zero deps) — Pure-FinCore CDCL SAT, Bitvector/LIA, CHC Lattice, gamma-CROWN FP
                             /                      \
                            v                        v
   [3] fincore-lang/fverify  (fmir + fsolve)       [4] fincore-lang/fcodegen (fmir + fsolve)
       Andersen 5-Tier, VRange/CROWN,                  Opt + E-Graph, x64 (MInst+ISLE+Alive2+ELF64+PE32+),
       RustHorn/Linear, TLA+ Temporal,                 Wasm32, RP2040 (Thumb-16+UF2+VM), AVR (HEX+VM),
       GPU Gate, JSON Evidence Bundle                  [Next: SPIR-V/WGSL, AArch64, RISC-V]
```

---

## Repository Responsibilities & Status

### 1. `github.com/fincore-lang/fmir` — Trusted Kernel IR & Reference Oracle (`v0.2.0`)
- [x] `ir/pool.fc`, `ir/types.fc`, `ir/proof.fc`, `ir/inst.fc`, `ir/module.fc` — Universal Zero-GC CFG IR (55 core ops, `FatPtr`, `AddrSpace`, `ProofFlags`, `ProofLineage`)
- [x] `ir/dialect.fc` — MLIR/tMIR-style `DialectOp` + bounded fixpoint progressive lowering (`nn.*`, `temporal.*`, `go.*`, `finc.*`)
- [x] `ir/validate.fc` — Pure Layer-2 Total Trusted Checking Kernel (Lean5-style)
- [x] `ir/print.fc`, `ir/binary.fc`, `ir/diff.fc` — Canonical `.fmir` text printer, `.fmir.bin` round-trip codec with FNV-1a checksum, semantic diff (`--ignore-proofs`)
- [x] `eval/vm.fc` — Layer-2 Total `EvalVM` Reference Oracle (stack, regions, linear UAF/double-free traps, Perceus RC/`IsUnique`)
- [x] Standalone `fmir` CLI (`version`, `validate`, `dump`, `run`)

### 2. `github.com/fincore-lang/fsolve` — Pure-FinCore SAT / BV / CHC / CROWN Solver (`v0.1.0`)
- [x] `sat/` — Pure Layer-2 Total DPLL/CDCL SAT solver (unit propagation, pure literal / conflict backtracking, model extraction, UNSAT refutation)
- [x] `bv/` — Bitvector & LIA equivalence/refutation checker (powers Alive2 machine-code translation validation & Certus bitvector arithmetic checks)
- [x] `chc/` — Flix-style Lattice Datalog & Constrained Horn Clause (CHC) relational solver (`LT`/`LE`/`EQ` transitivity + signed/unsigned integer interval narrowing)
- [x] `crown/` — `gamma-crown`-inspired floating-point interval & monotonic/linear bound propagation (`Add`, `Sub`, `Mul`, `ReLU`, `Clamp`, `Affine`, `FiniteFloat`)

### 3. `github.com/fincore-lang/fverify` — Unified Proof-Carrying Verifier (`v0.1.0`)
- [x] `andersen.fc` — Whole-program Andersen points-to + escape analysis + 5-tier Zero-GC memory planner (`Tier0Stack`..`Tier3Cycle`)
- [x] `vrange.fc` — `fsolve/chc` + `fsolve/crown` powered relational Int & Float verifier discharging `OpAssert` and stamping `ProofFlags` + `ProofLineage`
- [x] `linear.fc` — Linear resource lifecycle + Sunder/RustHorn `(cur, final)` prophecy mutable borrow exclusivity + termination + kernel syscall ABI contracts
- [x] `temporal.fc` — TLA+-inspired state-machine safety (`Invariant`) & liveness (`Eventually`) checker
- [x] `gpu_gate.fc` — tMIR-style GPU eligibility gate (`Uniform`/`Low` divergence + `NoPanic` + `Terminates`)
- [x] `audit.fc` — tRust-style machine-readable `fmir-evidence-v1` JSON Evidence Bundle + hash-chained `ProofLineageManifest`

### 4. `github.com/fincore-lang/fcodegen` — Verified Zero-Toolchain Multi-Target Backend (`v0.2.0`)
- [x] `opt/` — Constant folding, copy prop, proof-driven `PFDischarged` assert elision, DCE, bounded E-Graph algebraic rewriter
- [x] `backend/x64/` — `MInst`, `ISLE` declarative rewriter + **`fsolve/bv`-powered Alive2 64-bit SAT bit-exact verifier**, Linux ELF64 (with `.symtab`) linker, Windows PE32+ (`.exe`) linker
- [x] `backend/aarch64/` — ARM64 (ARMv8-A) encoder + static Linux AArch64 ELF64 (`EM_AARCH64`) linker + built-in 64-bit `AArch64VM`
- [x] `backend/riscv64/` — RISC-V 64 (RV64IM) encoder + static Linux RISC-V 64 ELF64 (`EM_RISCV`) linker + built-in 64-bit `RV64VM`
- [x] `backend/wasm/` — WebAssembly 1.0 binary backend (single-block fast path + `loop + br_table` CFG dispatch)
- [x] `backend/rp2040/` — ARMv6-M Thumb-16 encoder + RP2040 Boot2 MPEG-2 CRC32 + Microsoft UF2 + built-in Thumb-16 VM
- [x] `backend/avr/` — ATmega32U4 8-bit AVR encoder + Intel HEX + built-in bit-accurate AVR VM
- [x] `backend/wgsl/` — Proof-Gated WebGPU WGSL compute shader backend (strictly requires `fverify` `IsGPUSafe`)

### 5. Ecosystem Integration & Deepening Roadmap (Track 1 + Track 2)
- [x] `fincore-lang/zerogo` integrated with `fmir v0.2.0` + `fsolve v0.1.0` + `fverify v0.1.0` + `fcodegen v0.2.0` (`zerogo audit --json`, `--target=windows-amd64`, `--target=linux-arm64`, `--target=linux-riscv64`, `--target=wgsl`, 8-backend end-to-end test)

#### Track 1 — Deep Formal Verification Engines (`fsolve v0.2.0` + `fverify v0.2.0`)
- [ ] **`fsolve/sat/proof.fc` (Lean5-style RUP/DRAT Proof Checker):** Independent pure Layer-2 Total UNSAT witness verifier checking SAT refutations without trusting the solver
- [ ] **`fsolve/bv/bmc.fc` (Zani/Certus Bitvector BMC):** Full bit-blasted ripple-carry `Add`/`Sub`/`Xor`/`And`/`Or`/`Eq`/`ULt` with concrete counterexample extraction
- [ ] **`fsolve/crown/alpha.fc` (α,β-CROWN Linear Relaxation & BaB):** Correlation-preserving affine lower/upper bounds (`x - x == [0, 0]`), triangle ReLU relaxation, and bounded Branch-and-Bound
- [ ] **`fverify/verify/tla_bfs.fc` (TLA2 Finite State-Space BFS Model Checker):** Executes `fMIR` actions over `EvalVM`, deduplicates states by 64-bit fingerprint, verifies invariants across all reachable states, emits concrete counterexample traces
- [ ] **`fverify/verify/prophecy.fc` (Sunder RustHorn `(cur, final)` Prophecy VC):** Verifies postconditions across `BorrowMut`/`Store`/`EndBorrow` without global heap models
- [ ] **`fverify/verify/bmc_pass.fc` + `gate.fc` (Zani BMC Pass + tRust CI Domination Gate):** Discharges remaining asserts with kernel-checked UNSAT proofs or reports concrete counterexamples; enforces zero-regression evidence gates

#### Track 2 — Backend Parity & Real Code Deduplication (`fcodegen v0.3.0` + `zerogo`)
- [ ] **`fcodegen/backend/x64` Parity & Translation Validation:** `.rodata` (`OpConstBytes`), `.bss` (`OpAddrGlobal`), 1/2/4/8B memory ops, `OpZeroInit`, `OpCallIndirect`, `OpFatMake`/`Data`/`Meta`, DWARF v4 `.debug_line`, DRAT-verified Alive2, and per-instruction translation validation (`tv.fc`)
- [ ] **`zerogo` Consolidation & Deduplication:** Upgrade to `fsolve v0.2.0` / `fverify v0.2.0` / `fcodegen v0.3.0`, migrate `zerogo`'s duplicated CHC/VRange & native codegen paths onto the shared stack, delete obsolete duplicate code, and verify all 22+ tests + Go examples green
- [ ] **Phase 6 (Follow-up):** Migrate `fincore/compiler` incrementally onto `fmir` + `fsolve` + `fverify` + `fcodegen` while preserving offline 3-stage `finc2 == finc3` bootstrap
