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

### 2. `github.com/fincore-lang/fsolve` — Pure-FinCore SAT / BV / CHC / CROWN Solver (`v0.2.1`)
- [x] `sat/sat.fc`, `sat/proof.fc` — Pure Layer-2 Total DPLL/CDCL SAT solver + independent Lean5-style RUP UNSAT proof checker (`VerifyRUP`)
- [x] `bv/bv.fc`, `bv/bmc.fc` — Bitvector refutation + Zani/Certus ripple-carry BMC (`Add`, single-adder `Sub`, `Xor`, `And`, `Not`, `Eq`, `ULt`, `UGe`) with concrete counterexample extraction & RUP verification
- [x] `chc/chc.fc` — Flix-style Lattice Datalog & Constrained Horn Clause (CHC) relational solver (`LT`/`LE`/`EQ` transitivity + signed/unsigned integer interval narrowing)
- [x] `crown/crown.fc`, `crown/alpha.fc` — `gamma-crown` / α,β-CROWN linear relaxation (preserving `x - x == [0, 0]`, triangle ReLU, bounded Branch-and-Bound)

### 3. `github.com/fincore-lang/fverify` — Unified Proof-Carrying Verifier (`v0.2.0`)
- [x] `andersen.fc` — Whole-program Andersen points-to + escape analysis + 5-tier Zero-GC memory planner (`Tier0Stack`..`Tier3Cycle`)
- [x] `vrange.fc` — `fsolve/chc` + `fsolve/crown` powered relational Int & Float verifier discharging `OpAssert` and stamping `ProofFlags` + `ProofLineage`
- [x] `linear.fc`, `prophecy.fc` — Linear resource lifecycle + Sunder/RustHorn `(cur, final)` prophecy mutable borrow postcondition VC + termination + kernel syscall ABI contracts
- [x] `temporal.fc`, `tla_bfs.fc` — TLA+-inspired structural temporal checker + TLA2-style finite state-space BFS model checker over `EvalVM` with 64-bit state fingerprinting & counterexample traces
- [x] `bmc_pass.fc`, `gate.fc` — RUP-verified bitvector BMC discharge pass over `fMIR` + tRust-style CI Domination Gate (`CheckDominationGate`)
- [x] `gpu_gate.fc` — tMIR-style GPU eligibility gate (`Uniform`/`Low` divergence + `NoPanic` + `Terminates`)
- [x] `audit.fc` — tRust-style machine-readable `fmir-evidence-v1` JSON Evidence Bundle + hash-chained `ProofLineageManifest`

### 4. `github.com/fincore-lang/fcodegen` — Verified Zero-Toolchain Multi-Target Backend (`v0.3.0`)
- [x] `opt/` — Constant folding, copy prop, proof-driven `PFDischarged` assert elision, DCE, bounded E-Graph algebraic rewriter
- [x] `backend/x64/` — `MInst`, `ISLE` declarative rewriter + **`fsolve/bv`-powered Alive2 64-bit SAT + per-instruction RUP Translation Validation (`tv.fc`)**, `.rodata` (`OpConstBytes`), `.bss` (`OpAddrGlobal`), `OpCallIndirect`, `OpFatMake`/`Data`/`Meta`, Linux ELF64 (with `.symtab`) linker, Windows PE32+ (`.exe`) linker
- [x] `backend/aarch64/` — ARM64 (ARMv8-A) encoder + static Linux AArch64 ELF64 (`EM_AARCH64`) linker + built-in 64-bit `AArch64VM`
- [x] `backend/riscv64/` — RISC-V 64 (RV64IM) encoder + static Linux RISC-V 64 ELF64 (`EM_RISCV`) linker + built-in 64-bit `RV64VM`
- [x] `backend/wasm/` — WebAssembly 1.0 binary backend (single-block fast path + `loop + br_table` CFG dispatch)
- [x] `backend/rp2040/` — ARMv6-M Thumb-16 encoder + RP2040 Boot2 MPEG-2 CRC32 + Microsoft UF2 + built-in Thumb-16 VM
- [x] `backend/avr/` — ATmega32U4 8-bit AVR encoder + Intel HEX + built-in bit-accurate AVR VM
- [x] `backend/wgsl/` — Proof-Gated WebGPU WGSL compute shader backend (strictly requires `fverify` `IsGPUSafe`)

### 5. Ecosystem Integration & Deepening Roadmap (Track 1 + Track 2)
- [x] `fincore-lang/zerogo` integrated with `fmir v0.2.0` + `fsolve v0.2.1` + `fverify v0.2.0` + `fcodegen v0.3.0` (`zerogo verify`, `zerogo audit --json`, `--target=windows-amd64`, `--target=linux-arm64`, `--target=linux-riscv64`, `--target=wgsl`, shared `fsolve/chc` constants in `gomir/vrange.fc`, 8-backend end-to-end test + TV + domination gate)

#### Track 1 — Deep Formal Verification Engines (`fsolve v0.2.1` + `fverify v0.2.0`) — COMPLETE
- [x] **`fsolve/sat/proof.fc` (Lean5-style RUP Proof Checker):** Independent pure Layer-2 Total UNSAT witness verifier checking SAT refutations without trusting the solver
- [x] **`fsolve/bv/bmc.fc` (Zani/Certus Bitvector BMC):** Full bit-blasted ripple-carry `Add`/`Sub`/`Xor`/`And`/`Not`/`Eq`/`ULt`/`UGe` with concrete counterexample extraction & RUP verification
- [x] **`fsolve/crown/alpha.fc` (α,β-CROWN Linear Relaxation & BaB):** Correlation-preserving affine lower/upper bounds (`x - x == [0, 0]`), triangle ReLU relaxation, and bounded Branch-and-Bound
- [x] **`fverify/verify/tla_bfs.fc` (TLA2 Finite State-Space BFS Model Checker):** Executes `fMIR` actions over `EvalVM`, deduplicates states by 64-bit fingerprint, verifies invariants across all reachable states, emits concrete counterexample traces
- [x] **`fverify/verify/prophecy.fc` (Sunder RustHorn `(cur, final)` Prophecy VC):** Verifies postconditions across `BorrowMut`/`Store`/`EndBorrow` without global heap models
- [x] **`fverify/verify/bmc_pass.fc` + `gate.fc` (Zani BMC Pass + tRust CI Domination Gate):** Discharges remaining asserts with kernel-checked UNSAT proofs or reports concrete counterexamples; enforces zero-regression evidence gates

#### Track 2 — Backend Parity & Real Code Deduplication (`fcodegen v0.3.0` + `zerogo`)
- [x] **`fcodegen/backend/x64` Core Parity & RUP Translation Validation:** `.rodata` (`OpConstBytes`), `.bss` (`OpAddrGlobal`), `OpCallIndirect`, `OpFatMake`/`Data`/`Meta`, RUP-verified per-instruction translation validation (`tv.fc`)
- [x] **`zerogo` Upgrade & Verification CLI:** Upgraded to `fsolve v0.2.1` / `fverify v0.2.0` / `fcodegen v0.3.0`, added `zerogo verify <file.go>` (kernel + `fverify` + BMC + x64 RUP TV), shared `fsolve/chc` lattice constants in `gomir/vrange.fc`, all 22 tests + demos green
- [ ] **Remaining Parity Before Deleting `zerogo/gocodegen/`:** DWARF v4 `.debug_line`, SSE2 float lowering, 1/2/4B sub-word loads/stores, and Go runtime hooks (`rt_bibop`, `rt_map`, `rt_eff`, epoll fibers) in `fcodegen` so `zerogo`'s legacy `gocodegen/` can be retired without regressing Go 1.27 examples (`echo_server`, `net_crypto_and_gzip`)
- [ ] **Phase 6 (Follow-up):** Migrate `fincore/compiler` incrementally onto `fmir` + `fsolve` + `fverify` + `fcodegen` while preserving offline 3-stage `finc2 == finc3` bootstrap
