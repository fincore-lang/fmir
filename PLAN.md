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

### 1. `github.com/fincore-lang/fmir` — Trusted Kernel IR & Reference Oracle (`v0.2.2`)
- [x] `ir/pool.fc`, `ir/types.fc`, `ir/proof.fc`, `ir/inst.fc`, `ir/module.fc` — Universal Zero-GC CFG IR (55 core ops, `FatPtr`, `AddrSpace`, `ProofFlags`, `ProofLineage`)
- [x] `ir/dialect.fc` — MLIR/tMIR-style `DialectOp` + bounded fixpoint progressive lowering (`nn.*`, `temporal.*`, `go.*` incl. Map + Print, `finc.*`)
- [x] `ir/validate.fc` — Pure Layer-2 Total Trusted Checking Kernel (Lean5-style)
- [x] `ir/print.fc`, `ir/binary.fc`, `ir/diff.fc` — Canonical `.fmir` text printer, `.fmir.bin` round-trip codec with FNV-1a checksum, semantic diff (`--ignore-proofs`)
- [x] `eval/vm.fc` — Layer-2 Total `EvalVM` Reference Oracle (stack, regions, linear UAF/double-free traps, Perceus RC/`IsUnique`)
- [x] Standalone `fmir` CLI (`version`, `validate`, `dump`, `run`) + bootstrap-seed (`v0.51.0`) compatibility

### 2. `github.com/fincore-lang/fsolve` — Pure-FinCore SAT / BV / CHC / CROWN Solver (`v0.2.2`)
- [x] `sat/sat.fc`, `sat/proof.fc` — Pure Layer-2 Total DPLL/CDCL SAT solver + independent Lean5-style RUP UNSAT proof checker (`VerifyRUP`)
- [x] `bv/bv.fc`, `bv/bmc.fc` — Bitvector refutation + Zani/Certus ripple-carry BMC (`Add`, single-adder `Sub`, `Xor`, `And`, `Not`, `Eq`, `ULt`, `UGe`) with concrete counterexample extraction & RUP verification
- [x] `chc/chc.fc` — Flix-style Lattice Datalog & Constrained Horn Clause (CHC) relational solver (`LT`/`LE`/`EQ` transitivity + signed/unsigned integer interval narrowing)
- [x] `crown/crown.fc`, `crown/alpha.fc` — `gamma-crown` / α,β-CROWN linear relaxation (preserving `x - x == [0, 0]`, triangle ReLU, bounded Branch-and-Bound)

### 3. `github.com/fincore-lang/fverify` — Unified Proof-Carrying Verifier (`v0.2.1`)
- [x] `andersen.fc` — Whole-program Andersen points-to + escape analysis + 5-tier Zero-GC memory planner (`Tier0Stack`..`Tier3Cycle`)
- [x] `vrange.fc` — `fsolve/chc` + `fsolve/crown` powered relational Int & Float verifier discharging `OpAssert` and stamping `ProofFlags` + `ProofLineage`
- [x] `linear.fc`, `prophecy.fc` — Linear resource lifecycle + Sunder/RustHorn `(cur, final)` prophecy mutable borrow postcondition VC + termination + kernel syscall ABI contracts
- [x] `temporal.fc`, `tla_bfs.fc` — TLA+-inspired structural temporal checker + TLA2-style finite state-space BFS model checker over `EvalVM` with 64-bit state fingerprinting & counterexample traces
- [x] `bmc_pass.fc`, `gate.fc` — RUP-verified bitvector BMC discharge pass over `fMIR` + tRust-style CI Domination Gate (`CheckDominationGate`)
- [x] `gpu_gate.fc` — tMIR-style GPU eligibility gate (`Uniform`/`Low` divergence + `NoPanic` + `Terminates`)
- [x] `audit.fc` — tRust-style machine-readable `fmir-evidence-v1` JSON Evidence Bundle + hash-chained `ProofLineageManifest`

### 4. `github.com/fincore-lang/fcodegen` — Verified Zero-Toolchain Multi-Target Backend (`v0.6.0`)
- [x] `opt/` — Constant folding, copy prop, proof-driven `PFDischarged` assert elision, DCE, bounded E-Graph algebraic rewriter
- [x] `backend/x64/` — `MInst`, `ISLE` declarative rewriter + **`fsolve/bv`-powered Alive2 64-bit SAT + per-instruction RUP Translation Validation (`tv.fc`)**, **on-demand Zero-GC Perceus RC + `mmap` Slab Allocator (`runtime.fc`), One-Shot Delimited Continuation / Fiber Runtime, Open-Addressing Hash Map Runtime (`rt_map.fc`), Zero-Libc Stdout Formatting Runtime (`rt_fmt.fc`)**, **SSE2 `f64` floats**, **1/2/4/8B sub-word loads/stores**, **16B `FatPtr`**, **O(1) scoped stack regions**, `.rodata`, `.bss`, `OpCallIndirect`, `OpSyscall`, **Linux ELF64 + `.symtab` + DWARF v4 `.debug_line`**, Windows PE32+ (`.exe`) linker
- [x] `backend/aarch64/` — ARM64 (ARMv8-A) encoder + static Linux AArch64 ELF64 (`EM_AARCH64`) linker + built-in 64-bit `AArch64VM`
- [x] `backend/riscv64/` — RISC-V 64 (RV64IM) encoder + static Linux RISC-V 64 ELF64 (`EM_RISCV`) linker + built-in 64-bit `RV64VM`
- [x] `backend/wasm/` — WebAssembly 1.0 binary backend (single-block fast path + `loop + br_table` CFG dispatch)
- [x] `backend/rp2040/` — ARMv6-M Thumb-16 encoder (including `OpUnary`) + RP2040 Boot2 MPEG-2 CRC32 + Microsoft UF2 + built-in Thumb-16 VM
- [x] `backend/avr/` — ATmega32U4 8-bit AVR encoder (including `OpUnary` + full signed compares) + Intel HEX + built-in bit-accurate AVR VM
- [x] `backend/wgsl/` — Proof-Gated WebGPU WGSL compute shader backend (strictly requires `fverify` `IsGPUSafe`)

### 5. Ecosystem Integration & Deepening Roadmap (Track 1 + Track 2 + Phase 6)
- [x] **`fincore-lang/zerogo`** integrated with `fmir v0.2.2` + `fsolve v0.2.2` + `fverify v0.2.1` + `fcodegen v0.6.0`: `zerogo verify`, `zerogo audit --json`, `--target=linux-amd64-fmir` (live Go `fmt.Println` + `map[int]int` + `delete()` + `new(int)` + DWARF v4 + Continuations + RUP TV), `--target=windows-amd64`, `--target=linux-arm64`, `--target=linux-riscv64`, `--target=wgsl`, 22/22 tests PASS
- [x] **`fincore-lang/fincore` (Phase 6 Integration)** integrated with `fmir v0.2.2` + `fsolve v0.2.2` + `fverify v0.2.1` + `fcodegen v0.6.0`:
  - `compiler/mir/fmir_bridge.fc` (pure Layer-2 Total structured `finc/mir` + `Perform`/`Resume` → universal `fmir/ir.Module` lowering)
  - `compiler/mir/fmir_bridge_test.fc` (`TestFinCoreSourceEndToEndThroughUniversalFMIRAndAll8Backends`: real FinCore source verified & compiled across all 8 backends + `EvalVM`/`ThumbVM`/`AVRVM` = `55` + RUP TV + DWARF v4)
  - `compiler/cmd/verify/verify_cmd.fc` (`finc verify [--json] [--emit-x64/arm64/riscv64/pe64/wgsl=...] <file.fc|dir>`)
  - **First-class `finc build --target=linux_arm64` & `--target=linux_riscv64`** (`compiler/cmd/build/build.fc`, `compiler/types/types.fc`, `compiler/cli/flags.fc`, `compiler/version/version.fc`) powered 100% by `fmir` + `fverify` + `fcodegen`!
  - Full 3-stage self-hosting fixed-point bootstrap verified (`finc_seed -> finc1 -> finc2 == finc3` bit-identical + `testdata/integration` + all compiler test packages PASS)

#### Remaining Follow-ups (Before Retiring Legacy Codegen Paths)
- [ ] **Retire `zerogo/gocodegen/`:** Add Go-specific runtime helpers (`rt_map`, `fmt.Printf` formatter, epoll fiber scheduler) to `fcodegen` (or a thin Go runtime layer on top of `fcodegen`'s Perceus RC + Continuation runtime) so legacy `zerogo/gocodegen/` can be deleted without regressing Go 1.27 server/crypto examples
- [ ] **Retire duplicated `fincore/compiler/codegen/`:** Incrementally switch `finc build` targets from legacy `compiler/codegen/` onto `fcodegen` once full FinCore FFI / `runtime/*.s` ABI parity is reached, preserving `finc2 == finc3` bootstrap at every step
