# fMIR — Universal Proof-Carrying Zero-GC Mid-Level IR & Verified Native Backend

> **Status:** Active Implementation (Phase 1–5 tracked below)
> **Module:** `github.com/fincore-lang/fmir`
> **Implementation Language:** 100% Pure FinCore (zero LLVM, zero GCC, zero libc, zero GC, Layer-2 Total trusted kernel)

---

## 1. Mission & Foundational Axioms

`fMIR` is **not** a lowest-common-denominator IR (like C or untyped LLVM IR). It is a **formal, proof-carrying, multi-language intermediate representation and zero-toolchain native compiler backend** designed specifically for the family of systems languages that share five foundational axioms:

1. **Deterministic Memory (Zero Tracing GC):**
   Every allocation belongs to one of five statically classified, deterministic tiers:
   - **Tier 0 (`Stack`):** Local stack frame / caller-frame promotion (`Alloca`).
   - **Tier 1 (`Lexical Region`):** Scoped bump arena with O(1) bulk rewind (`RegionEnter`/`RegionAlloc`/`RegionExit`).
   - **Tier 2 (`Unique Linear, 0-RC`):** Single-owner heap allocation freed deterministically with zero reference counting (`AllocLinear`/`Dealloc`).
   - **Tier 2 (`Deterministic RC + FBIP`):** Shared acyclic allocation with Perceus/Lobster ownership RC and in-place reuse (`Retain`/`Release`/`IsUnique`).
   - **Tier 3 (`Local Cycle Reclaim`):** Escaping cyclic SCCs reclaimed locally (Bacon–Rajan / ORC), with zero global STW pauses.
2. **Explicit Value & Runtime Semantics:**
   Fat pointers (`Slice`, `Str`, `Dyn`), closures (`Closure`), borrows (`Borrow`/`BorrowMut`/`EndBorrow`), and kernel boundaries (`Syscall`) are first-class IR constructs — nothing is hidden from whole-program static analyzers.
3. **Proof-Carrying IR:**
   Every instruction carries typed `ProofFlags` (`InBounds`, `NotNull`, `DivNonZero`, `ShiftInRange`, `NoOverflow`, `NoAlias`, `NoPanic`, `Pure`, `Terminates`, `DataRaceFree`, `UniqueOwner`, `FiniteFloat`, `UniformLane`). Verification obligations (`Assume`, `Assert`, `Requires`, `Ensures`, `Decreases`) and their discharging witnesses (`ProofLineage`) travel through every pass from frontend to machine code.
4. **Unified Control, Effects & Concurrency:**
   One-shot delimited continuations (`ContStart`/`ContYield`/`ContResume`) unify algebraic effects (FinCore `handle`/`perform`), cooperative/M:N fibers (ZeroGo `go`/`chan`/`select`), and zero-cost unwinding (`defer`/`panic`/`recover`).
5. **Small Trusted Kernel + Zero-Toolchain Codegen:**
   Optimizers and analyzers can evolve rapidly while a small, pure, Layer-2 Total **Validator + Proof Checker + EvalVM** enforces structural and semantic soundness, and built-in native backends emit ELF64+DWARF4, PE32+, Wasm32, RP2040 UF2, AVR Intel HEX, and GPU shaders with zero external tools.

---

## 2. Architectural Synthesis (Ideas Integrated from Reference Ecosystems)

`fMIR` unifies the battle-tested native compilers in `fincore-lang` (`fincore`, `zerogo`) with the core formal verification and IR breakthroughs from the `t*` verification ecosystem:

| Inspiration | Core Breakthrough | Concrete Realization in `fMIR` |
|---|---|---|
| **`tMIR`** | Proof-carrying IR, MLIR-style `DialectOp` with progressive fixpoint lowering, `Borrow`/`Retain`/`Release`/`IsUnique`, `Divergence`, `ProofLineage`, text/binary/diff tools | `ir/inst.fc`, `ir/dialect.fc`, `ir/proof.fc`, `ir/print.fc`, `ir/binary.fc`, `ir/diff.fc`, `ir/validate.fc` |
| **`llvm2`** | Purpose-built verified backend, Alive2-style bit-exact translation validation, Triple-Oracle testing (`EvalVM == O0 == O2`), proof certificates | `eval/vm.fc`, `backend/x64/isle.fc`, `backend/x64/isle_verify_test.fc`, `verify/audit.fc` |
| **`certus`** | First-class function contracts (`Requires`, `Ensures`, `Decreases`) and `Assume`/`Assert` obligations | `ir/module.fc` (`FuncContract`), `ir/inst.fc` (`OpAssume`/`OpAssert`), `verify/vrange.fc` |
| **`sunder`** | RustHorn prophecy encoding (`(current, final)` value pairs for `&mut` / unique borrows) | `verify/linear.fc` (`ProphecyState` for `BorrowMut`/`EndBorrow` verification without global heap arrays) |
| **`zani`** | CHC (Constrained Horn Clauses) for automatic loop invariants | `verify/vrange.fc` (Flix-style Lattice Datalog + relational CHC fixed point over CFG blocks) |
| **`tla2`** | State-machine & temporal semantics (`State`, `Action`, `Guard`, `Invariant`, `Liveness`) | `verify/temporal.fc` (`temporal.*` dialect & state-machine safety/progress checker) |
| **`gamma-crown`** | Interval & linear bound propagation for floating-point (`BoundedOutput { lo, hi }`, `Monotonic`, `NoNaN`) | `verify/vrange.fc` (`FloatRange` + `FiniteFloat` / affine bound propagation alongside integer intervals) |
| **`lean5`** | Minimal pure trusted checking kernel & explicit trust reporting | `ir/validate.fc` (`pure`, Layer-2 Total, zero unsafe) + `OpTrustBoundary` tracking |
| **`trust`** | Verification-by-default UX & machine-readable JSON evidence bundles | `verify/audit.fc` (`AuditBundle` JSON + `ProofLineageManifest`) + `cli` (`fmir audit --format json`) |

---

## 3. Formal Specification of `fMIR`

### 3.1. Type & Layout System (`ir/types.fc`)
Pointer-free flat arena (`TypeTable`), zero dependency on any frontend typechecker:
- **Primitives:** `Void`, `Never`, `Bool`, `I8`, `I16`, `I32`, `I64`, `U8`, `U16`, `U32`, `U64`, `F32`, `F64`
- **Address Spaces:** `AddrGeneric`, `AddrStack`, `AddrRegion`, `AddrLinear`, `AddrRC`, `AddrConst`, `AddrShared`
- **Pointers:**
  - `Ptr(ElemTy, Mutability, AddrSpace)`
  - `FatPtr(FatSlice(ElemTy) | FatStr | FatDyn(TraitID))`
- **Composites:**
  - `Struct(Size, Align, FieldStart, FieldCount)`
  - `Array(ElemTy, Len)`
  - `Enum(TagTy, VariantStart, VariantCount)`
  - `FuncSig(ParamStart, ParamCount, RetStart, RetCount, CallConv)`
  - `Closure(SigTy, EnvTy)`
- **Target Layout Parameterization:** `TargetLayout{PtrSize, StackAlign, LittleEndian}` computes exact `SizeOf` and `AlignOf` deterministically for 64-bit (`x64`/`pe64`), 32-bit (`wasm32`/`rp2040`/`gpu`), and 16-bit (`avr`).

### 3.2. Module & CFG Structure (`ir/module.fc`)
- **Whole-Program `Module`:** holds `Types`, `Strings` (flat interned pool), `Globals`, `AllocSites`, `Funcs`, `Blocks`, `Insts`, `Args`, `Consts`, `Proofs`, `Lineage`, `DialectOps`.
- **CFG with Optional Structured Hints:**
  - Every `Block` has `Succ0`, `Succ1`, `Pred0`, `Pred1`, `LoopDepth`, and `StructHint` (`None`, `IfHeader`, `IfMerge`, `LoopHeader`, `LoopLatch`, `LoopExit`).
  - Reducible CFGs emit native structured Wasm/SPIR-V/WGSL; arbitrary Go/C `goto` falls back cleanly to `br_table` dispatch.
- **Function Contracts & Metadata:**
  - `Func` carries `TrustLevel` (`Verified`, `Checked`, `TrustedBoundary`), `Divergence` (`Uniform`, `Low`, `High`), `IsPure`, `IsNoPanic`, `IsTerminating`, `CapMask` (OS capabilities: `FS`, `Net`, `Clock`, `Env`, `Proc`, `Mem`, `Unsafe`), and `Requires`/`Ensures`/`Decreases` spans.

### 3.3. Core Orthogonal Instruction Set (`ir/inst.fc`)
1. **Constants & Aggregates:** `Nop`, `ConstInt`, `ConstFloat`, `ConstBytes`, `Copy`, `ZeroInit`, `ExtractField`, `InsertField`, `FatMake`, `FatData`, `FatMeta`
2. **Arithmetic, Logic & Casts:** `Unary`, `Binary`, `Overflow`, `Cmp`, `Cast`, `Select`
3. **Memory Addressing:** `Load`, `Store`, `FieldAddr`, `IndexAddr`, `AddrGlobal`
4. **Zero-GC Ownership & Deterministic Memory:** `Alloca`, `RegionEnter`, `RegionAlloc`, `RegionExit`, `AllocLinear`, `Dealloc`, `Retain`, `Release`, `IsUnique`, `Borrow`, `BorrowMut`, `EndBorrow`
5. **Control Flow & Calls:** `Br`, `CondBr`, `Switch`, `Call`, `CallIndirect`, `Return`, `Unreachable`
6. **Atomics, Delimited Continuations & Kernel ABI:** `AtomicLoad`, `AtomicStore`, `AtomicRMW`, `CmpXchg`, `Fence`, `ContStart`, `ContYield`, `ContResume`, `Syscall`
7. **Proofs, Contracts & Extensibility:** `Assume`, `Assert`, `TrustBoundary`, `Loc` (DWARF debug location), `DialectOp`

### 3.4. Dialect Progressive Lowering (`ir/dialect.fc`)
Frontend-specific high-level operations ride inside `OpDialectOp(DialectID, SubOp, Args[], Attrs[])`:
- `finc.*` (`datalog`, `grad`, `handle`, `perform`, `resume`)
- `go.*` (`iface_box`, `iface_call`, `type_assert`, `map_new/get/set/del`, `defer`, `panic`, `recover`, `chan_make/send/recv`, `fmt_call`)
- `temporal.*` (`state`, `action`, `guard`, `invariant`, `eventually`)
- `nn.*` (`linear`, `relu`, `clamp`, `matmul` for `gamma-crown` bound propagation)

Dialects round-trip losslessly through text (`.fmir`) and binary (`.fmir.bin`) formats and lower to core `fMIR` via a bounded fixpoint driver (`LowerDialects`).

---

## 4. Phased Implementation Plan & Live Progress

### Phase 0 — Organization & Repo Bootstrap
- [x] Migrate `zerogo` under `fincore-lang/zerogo` (`/home/rossen/dev/fincore-lang/zerogo`) and verify 21/21 tests passing
- [x] Initialize `fincore-lang/fmir` (`/home/rossen/dev/fincore-lang/fmir`) and commit `PLAN.md`

### Phase 1 — Core `fMIR` Representation, Dialects, Proof Lineage & Formats (`ir/`)
- [ ] `ir/pool.fc` — flat-arena string interner, source file table, IEEE-754 decimal + hex float parser
- [ ] `ir/types.fc` — universal layout type system (`Ty`, `FatPtr`, `AddrSpace`, `TargetLayout`)
- [ ] `ir/proof.fc` — `ProofFlags`, `ProofFact`, `ProofLineage`, `Divergence`, `TrustLevel`, `CapMask`
- [ ] `ir/inst.fc` & `ir/module.fc` — CFG `Module`, `Func`, `Block`, `Inst`, `AllocSite`, `Builder` API
- [ ] `ir/dialect.fc` — MLIR-style `DialectRegistry` + bounded fixpoint lowering driver (with built-in `temporal.*` & `nn.*` lowering examples)
- [ ] `ir/validate.fc` — pure Layer-2 Total trusted validator (CFG integrity, type soundness, borrow/region nesting, `NoPanic`/`GPU` invariants)
- [ ] `ir/print.fc`, `ir/binary.fc`, `ir/diff.fc` — canonical text pretty-printer, compact binary `.fmir` round-trip codec, semantic module diff
- [ ] `ir/ir_test.fc` — unit & property tests for builder, validator, dialects, binary round-trip, and semantic diff

### Phase 2 — Reference Oracle VM (`eval/`), Formal Verifiers (`verify/`) & Optimizer (`opt/`)
- [ ] `eval/vm.fc` + `eval/vm_test.fc` — Layer-2 Total `fMIR` reference interpreter (Triple-Oracle ground truth: executes scalars, structs, arrays, pointers, regions, linear/RC/IsUnique, calls, branches, asserts)
- [ ] `verify/andersen.fc` — Whole-program Andersen Datalog points-to solver + escape analysis + devirtualization + 5-tier memory planner
- [ ] `verify/vrange.fc` — CHC / Flix-Lattice relational value-range verifier (signed/unsigned integer intervals + relational `LT`/`LE`/`EQ` + affine offsets + **`gamma-crown`-style `f32`/`f64` interval/monotonic bound propagation & `FiniteFloat` proofs**)
- [ ] `verify/linear.fc` — Principle-based linear resource lifecycle + **Sunder/RustHorn `(cur, final)` prophecy borrow checking** + CHK dominance loop progress + call-graph termination + kernel syscall ABI dependent contracts
- [ ] `verify/temporal.fc` — TLA+-inspired finite state-machine safety (`Invariant`) & liveness/progress checker over `temporal.*` dialect / CFG actions
- [ ] `verify/gpu_gate.fc` — `tMIR`-style GPU eligibility checker (`Uniform`/`Low` divergence + `NoPanic` + `Terminates` + address-space verification)
- [ ] `verify/audit.fc` — `trust`-style machine-readable JSON Evidence Bundle + `ProofLineageManifest` emitter
- [ ] `verify/verify_test.fc` — end-to-end verification tests covering all analyzers
- [ ] `opt/opt.fc` + `opt/egraph.fc` + `opt/opt_test.fc` — constant folding, copy prop, DCE, CSE, bounded e-graph algebraic rewrites, proof-preserving optimization, Triple-Oracle verification against `EvalVM`

### Phase 3 — Zero-Toolchain Native Backends (`backend/`) & CLI
- [ ] `backend/x64/` — `MInst`, `ISLE` declarative rewriter + **Alive2 bit-exact peephole verifier**, linear-scan register allocator, direct x86-64 binary encoder, **ELF64 + DWARF v4 linker**, **Windows PE32+ `.exe` linker**, and Triple-Oracle native execution test!
- [ ] `backend/wasm/` — WebAssembly 1.0 + WASI Preview 1 backend with reducible CFG structurizer + `br_table` fallback + Node.js WASI execution test
- [ ] `backend/rp2040/` — ARMv6-M Cortex-M0+ Thumb-16 encoder + RP2040 Boot2 MPEG-2 CRC32 + UF2 packager + built-in ARMv6-M VM verification test
- [ ] `backend/avr/` — ATmega32U4 8-bit AVR encoder + branch relaxation + Intel HEX packager + built-in bit-accurate AVR VM verification test
- [ ] `main.fc` — standalone `fmir` CLI (`validate`, `dump`, `run`, `audit --format json`, `diff`, `build --target=x64|pe64|wasm32|rp2040|avr`)

### Phase 4 — `zerogo` Integration & Ecosystem Adoption
- [ ] Add `github.com/fincore-lang/fmir` dependency to `fincore-lang/zerogo`
- [ ] Bridge `zerogo` (`gomir` → `fMIR`) to unlock `fmir` verification (`audit --format json`, `gamma-crown` float bounds, GPU eligibility, `EvalVM` Triple-Oracle) and **`--target=pe64` (Windows `.exe`) + ISLE-optimized x86-64** directly from Go source!
- [ ] Full regression suite across `fmir` + `zerogo`

### Phase 5 — `fincore` Migration (Follow-up)
- [ ] Decouple `fincore/compiler/codegen` from `codegen.Ctx` and migrate `fincore/compiler` to consume `fmir` (with pinned/vendored offline 3-stage `finc2 == finc3` bootstrap verification)
- [ ] Add `backend/aarch64/` and `backend/riscv64/` once for all languages in `fincore-lang`
