const std = @import("std");
const sexpr = @import("sexpr.zig");
const lexer = @import("lexer.zig");
const runtime = @import("runtime.zig");

const Node = sexpr.Node;
const USIZE_NODE = Node{ .kind = .{ .ident = "usize" }, .line = 0 };
const U8_NODE = Node{ .kind = .{ .ident = "u8" }, .line = 0 };

pub const Mode = enum {
    emit,
    @"test",
    build,
};

const FuncSig = struct {
    params: []const Param,
    ret: ?*const Node,
    effects: []const []const u8 = &.{},
};

const EffectOp = struct {
    eff_sym: []const u8,
    op_name: []const u8,
    full_sym: []const u8,
    params: []const Param,
    ret: ?*const Node,
};

const EffectDecl = struct {
    sym: []const u8,
    ops: []const EffectOp,
};

const Param = struct {
    name: []const u8,
    ty: *const Node,
};

const Binding = struct {
    fms_name: []const u8,
    zig_name: []const u8,
    ty: *const Node,
    const_usize: ?usize = null,
};

const LoopVar = struct {
    zig_name: []const u8,
    ty: *const Node,
};

const LoopCtx = struct {
    label_id: u32,
    vars: []const LoopVar,
    result_ty: ?*const Node,
};

pub const Emitter = struct {
    alloc: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    types: std.StringHashMap(*const Node),
    globals: std.StringHashMap(*const Node), // const & global symbol -> type
    const_vals: std.StringHashMap(*const Node), // const symbol -> value node
    funcs: std.StringHashMap(FuncSig),
    effects: std.StringHashMap(EffectDecl),
    effect_list: std.ArrayList(EffectDecl) = .empty,
    effect_ops: std.StringHashMap(EffectOp),
    abort_effects: std.StringHashMap(void),
    abort_funcs: std.StringHashMap(void),
    test_funcs: std.ArrayList([]const u8) = .empty,

    // Per-function state
    env: std.ArrayList(Binding) = .empty,
    loop_stack: std.ArrayList(LoopCtx) = .empty,
    cur_ret_ty: ?*const Node = null,
    cur_func_abortable: bool = false,
    cur_resume_k: ?[]const u8 = null,
    cur_resume_ty: ?*const Node = null,
    next_id: u32 = 1,

    pub fn init(alloc: std.mem.Allocator) Emitter {
        return .{
            .alloc = alloc,
            .types = std.StringHashMap(*const Node).init(alloc),
            .globals = std.StringHashMap(*const Node).init(alloc),
            .const_vals = std.StringHashMap(*const Node).init(alloc),
            .funcs = std.StringHashMap(FuncSig).init(alloc),
            .effects = std.StringHashMap(EffectDecl).init(alloc),
            .effect_ops = std.StringHashMap(EffectOp).init(alloc),
            .abort_effects = std.StringHashMap(void).init(alloc),
            .abort_funcs = std.StringHashMap(void).init(alloc),
        };
    }

    pub fn emitProgram(self: *Emitter, forms: []const *Node, mode: Mode) ![]const u8 {
        // Pass 1: collect all top-level declarations (types, consts, globals, effects, funcs, externs)
        for (forms) |form| {
            const items = form.asList() orelse continue;
            if (items.len < 2) continue;
            if (items[0].isIdent("type")) {
                if (items.len >= 3) {
                    const sym = try expectSym(items[1]);
                    try self.types.put(sym, items[2]);
                }
            } else if (items[0].isIdent("const")) {
                if (items.len >= 4) {
                    const sym = try expectSym(items[1]);
                    try self.globals.put(sym, items[2]);
                    try self.const_vals.put(sym, items[3]);
                }
            } else if (items[0].isIdent("global")) {
                if (items.len >= 3) {
                    const sym = try expectSym(items[1]);
                    try self.globals.put(sym, items[2]);
                }
            } else if (items[0].isIdent("effect")) {
                try self.parseEffectDecl(items);
            } else if (items[0].isIdent("func") or items[0].isIdent("extern")) {
                if (items.len >= 3) {
                    const sym = try expectSym(items[1]);
                    const sig = try self.parseFuncHeader(items[2]);
                    try self.funcs.put(sym, sig);
                    if (items[0].isIdent("func") and std.mem.startsWith(u8, sym, "@test.")) {
                        try self.test_funcs.append(self.alloc, sym);
                    }
                }
            }
        }

        // Pass 1.5: validate one-shot linearity of all handle blocks and compute abort_effects / abort_funcs
        try self.analyzeEffects(forms);

        // Emit runtime prelude
        try self.w(runtime.PRELUDE);
        try self.w("\n");

        // Emit effect handler structs & globals
        for (self.effect_list.items) |eff| {
            try self.emitEffectDecl(eff);
        }

        // Pass 2: emit all top-level forms
        for (forms) |form| {
            const items = form.asList() orelse continue;
            if (items.len < 2) continue;
            if (items[0].isIdent("const")) {
                try self.emitConst(items);
            } else if (items[0].isIdent("global")) {
                try self.emitGlobal(items);
            } else if (items[0].isIdent("type")) {
                try self.emitTypeDecl(items);
            } else if (items[0].isIdent("func")) {
                try self.emitFunc(items);
            } else if (items[0].isIdent("effect") or items[0].isIdent("extern")) {
                // Already emitted or unused
            }
        }

        if (mode == .@"test") {
            try self.emitTestMain();
        } else if (mode == .build) {
            try self.emitBuildMain();
        }

        return self.out.items;
    }

    fn parseEffectDecl(self: *Emitter, items: []const *Node) !void {
        // (effect @EffName (op opName {:params [...] :ret ...}) ...)
        const eff_sym = try expectSym(items[1]);
        var ops: std.ArrayList(EffectOp) = .empty;
        for (items[2..]) |op_node| {
            const op_items = op_node.asList() orelse return error.ExpectedOpList;
            if (op_items.len < 3 or !op_items[0].isIdent("op")) return error.ExpectedOpDecl;
            const op_name = switch (op_items[1].kind) {
                .ident => |s| s,
                else => return error.ExpectedOpName,
            };
            const sig = try self.parseFuncHeader(op_items[2]);
            const full_sym = try std.fmt.allocPrint(self.alloc, "{s}.{s}", .{ eff_sym, op_name });
            const eop = EffectOp{
                .eff_sym = eff_sym,
                .op_name = op_name,
                .full_sym = full_sym,
                .params = sig.params,
                .ret = sig.ret,
            };
            try ops.append(self.alloc, eop);
            try self.effect_ops.put(full_sym, eop);
        }
        const decl = EffectDecl{
            .sym = eff_sym,
            .ops = try ops.toOwnedSlice(self.alloc),
        };
        try self.effects.put(eff_sym, decl);
        try self.effect_list.append(self.alloc, decl);
    }

    fn analyzeEffects(self: *Emitter, forms: []const *Node) !void {
        // Step 0: verify all user-defined @Eff references in :effects [...] are declared
        {
            var fit = self.funcs.iterator();
            while (fit.next()) |entry| {
                for (entry.value_ptr.effects) |eff| {
                    if (!self.effects.contains(eff)) {
                        std.debug.print("fms2zig: error: undeclared effect '{s}' in function '{s}'\n", .{ eff, entry.key_ptr.* });
                        return error.UnknownEffect;
                    }
                }
            }
        }

        // Step A: scan all handle expressions for one-shot linearity and abort handlers
        for (forms) |form| {
            const items = form.asList() orelse continue;
            if (items.len >= 3 and items[0].isIdent("func")) {
                for (items[3..]) |stmt| {
                    try self.scanHandlesInNode(stmt);
                }
            }
        }

        // Step B: fixed-point propagation of abort_funcs
        if (self.abort_effects.count() == 0) return;

        // Seed from :effects in func headers
        var it = self.funcs.iterator();
        while (it.next()) |entry| {
            for (entry.value_ptr.effects) |eff| {
                if (self.abort_effects.contains(eff)) {
                    try self.abort_funcs.put(entry.key_ptr.*, {});
                    break;
                }
            }
        }

        // Propagate through function bodies (ignoring effects caught by enclosing handle)
        var changed = true;
        while (changed) {
            changed = false;
            for (forms) |form| {
                const items = form.asList() orelse continue;
                if (items.len < 3 or !items[0].isIdent("func")) continue;
                const sym = try expectSym(items[1]);
                if (self.abort_funcs.contains(sym)) continue;
                var caught: std.ArrayList([]const u8) = .empty;
                for (items[3..]) |stmt| {
                    if (self.nodeCanAbort(stmt, &caught)) {
                        try self.abort_funcs.put(sym, {});
                        changed = true;
                        break;
                    }
                }
            }
        }
    }

    fn scanHandlesInNode(self: *Emitter, node: *const Node) anyerror!void {
        switch (node.kind) {
            .list => |items| {
                if (items.len >= 3 and items[0].isIdent("handle")) {
                    // (handle body [@Eff (op ...) ...] ...)
                    try self.scanHandlesInNode(items[1]);
                    for (items[2..]) |clause| {
                        const citems = clause.asVec() orelse return error.ExpectedHandleClauseVec;
                        if (citems.len < 1) return error.ExpectedHandleClauseVec;
                        const eff_sym = try expectSym(citems[0]);
                        for (citems[1..]) |op_clause| {
                            const oitems = op_clause.asList() orelse return error.ExpectedOpClause;
                            if (oitems.len < 4 or !oitems[0].isIdent("op")) return error.ExpectedOpClause;
                            const k_name = switch (oitems[3].kind) {
                                .ident => |s| s,
                                else => return error.ExpectedContName,
                            };
                            const body = oitems[4..];
                            const rcount = try checkOneShotSeq(body, k_name);
                            if (rcount > 1) {
                                std.debug.print("fms2zig: error at line {d}: continuation '{s}' is not one-shot (resumed {d} times)\n", .{ op_clause.line, k_name, rcount });
                                return error.MultiShotResume;
                            }
                            if (rcount == 0) {
                                try self.abort_effects.put(eff_sym, {});
                            }
                            for (body) |b| {
                                try self.scanHandlesInNode(b);
                            }
                        }
                    }
                    return;
                }
                for (items) |it| {
                    try self.scanHandlesInNode(it);
                }
            },
            .vec => |items| {
                for (items) |it| try self.scanHandlesInNode(it);
            },
            else => {},
        }
    }

    fn nodeCanAbort(self: *Emitter, node: *const Node, caught: *std.ArrayList([]const u8)) bool {
        switch (node.kind) {
            .list => |items| {
                if (items.len == 0) return false;
                if (items[0].isIdent("perform") and items.len >= 2) {
                    const full_sym = switch (items[1].kind) {
                        .sym => |s| s,
                        else => return false,
                    };
                    if (self.effect_ops.get(full_sym)) |eop| {
                        if (self.abort_effects.contains(eop.eff_sym) and !sliceContainsStr(caught.items, eop.eff_sym)) {
                            return true;
                        }
                    }
                    for (items[2..]) |arg| {
                        if (self.nodeCanAbort(arg, caught)) return true;
                    }
                    return false;
                }
                if (items[0].isIdent("call") and items.len >= 2) {
                    const sym = switch (items[1].kind) {
                        .sym => |s| s,
                        else => return false,
                    };
                    if (self.abort_funcs.contains(sym)) {
                        // Check if all of sym's abort effects are caught
                        if (self.funcs.get(sym)) |sig| {
                            if (sig.effects.len > 0) {
                                for (sig.effects) |eff| {
                                    if (self.abort_effects.contains(eff) and !sliceContainsStr(caught.items, eff)) {
                                        return true;
                                    }
                                }
                            } else {
                                return true;
                            }
                        } else {
                            return true;
                        }
                    }
                    for (items[2..]) |arg| {
                        if (self.nodeCanAbort(arg, caught)) return true;
                    }
                    return false;
                }
                if (items[0].isIdent("handle") and items.len >= 3) {
                    const saved_len = caught.items.len;
                    for (items[2..]) |clause| {
                        if (clause.asVec()) |citems| {
                            if (citems.len >= 1) {
                                if (citems[0].kind == .sym) {
                                    caught.append(self.alloc, citems[0].kind.sym) catch {};
                                }
                            }
                        }
                    }
                    const body_aborts = self.nodeCanAbort(items[1], caught);
                    caught.shrinkRetainingCapacity(saved_len);
                    if (body_aborts) return true;
                    // Handler bodies run in the outer context
                    for (items[2..]) |clause| {
                        if (clause.asVec()) |citems| {
                            for (citems[1..]) |op_clause| {
                                if (op_clause.asList()) |oitems| {
                                    if (oitems.len >= 5) {
                                        for (oitems[4..]) |b| {
                                            if (self.nodeCanAbort(b, caught)) return true;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    return false;
                }
                for (items) |it| {
                    if (self.nodeCanAbort(it, caught)) return true;
                }
                return false;
            },
            .vec => |items| {
                for (items) |it| {
                    if (self.nodeCanAbort(it, caught)) return true;
                }
                return false;
            },
            else => return false,
        }
    }

    fn emitEffectDecl(self: *Emitter, eff: EffectDecl) !void {
        const is_abortable = self.abort_effects.contains(eff.sym);
        try self.w("const H_");
        try self.writeSymRaw(eff.sym);
        try self.w(" = struct {\n");
        try self.w("    ctx: ?*anyopaque = null,\n");
        for (eff.ops) |op| {
            try self.w("    op_");
            try self.w(op.op_name);
            try self.w(": *const fn (?*anyopaque");
            for (op.params) |p| {
                try self.w(", ");
                try self.emitType(p.ty);
            }
            try self.w(") ");
            if (is_abortable) try self.w("FmsAbort!");
            if (op.ret) |rty| {
                try self.emitType(rty);
            } else {
                try self.w("void");
            }
            try self.w(",\n");
        }
        try self.w("};\n");

        if (std.mem.eql(u8, eff.sym, "@linux.Syscall")) {
            for (eff.ops) |op| {
                if (std.mem.eql(u8, op.op_name, "write")) {
                    try self.w("fn fmsDefaultLinuxWrite(_: ?*anyopaque, fd: u8, msg: FmsStr) ");
                    if (is_abortable) try self.w("FmsAbort!");
                    try self.w("usize {\n    return fmsLinuxWrite(fd, msg);\n}\n");
                } else if (std.mem.eql(u8, op.op_name, "read")) {
                    try self.w("fn fmsDefaultLinuxRead(_: ?*anyopaque, fd: u8, buf: FmsSlice(u8)) ");
                    if (is_abortable) try self.w("FmsAbort!");
                    try self.w("usize {\n    return fmsLinuxRead(fd, buf);\n}\n");
                }
            }
            try self.w("var cur_H_");
            try self.writeSymRaw(eff.sym);
            try self.w(": ?H_");
            try self.writeSymRaw(eff.sym);
            try self.w(" = .{\n    .ctx = null,\n");
            for (eff.ops) |op| {
                if (std.mem.eql(u8, op.op_name, "write")) {
                    try self.w("    .op_write = &fmsDefaultLinuxWrite,\n");
                } else if (std.mem.eql(u8, op.op_name, "read")) {
                    try self.w("    .op_read = &fmsDefaultLinuxRead,\n");
                }
            }
            try self.w("};\n\n");
        } else {
            try self.w("var cur_H_");
            try self.writeSymRaw(eff.sym);
            try self.w(": ?H_");
            try self.writeSymRaw(eff.sym);
            try self.w(" = null;\n\n");
        }
    }

    fn parseFuncHeader(self: *Emitter, header: *const Node) !FuncSig {
        const kv = header.asMap() orelse return error.ExpectedFuncHeaderMap;
        var params: std.ArrayList(Param) = .empty;
        var effs: std.ArrayList([]const u8) = .empty;
        var ret: ?*const Node = null;
        var i: usize = 0;
        while (i + 1 < kv.len) : (i += 2) {
            const k = switch (kv[i].kind) {
                .kw => |s| s,
                else => return error.ExpectedKeyword,
            };
            const v = kv[i + 1];
            if (std.mem.eql(u8, k, ":params")) {
                const plist = v.asVec() orelse return error.ExpectedParamsVec;
                for (plist) |pnode| {
                    const pair = pnode.asVec() orelse return error.ExpectedParamPair;
                    if (pair.len != 2) return error.ExpectedParamPair;
                    const pname = switch (pair[0].kind) {
                        .ident => |s| s,
                        else => return error.ExpectedParamName,
                    };
                    try params.append(self.alloc, .{ .name = pname, .ty = pair[1] });
                }
            } else if (std.mem.eql(u8, k, ":ret")) {
                ret = v;
            } else if (std.mem.eql(u8, k, ":effects")) {
                const elist = v.asVec() orelse return error.ExpectedEffectsVec;
                for (elist) |enode| {
                    switch (enode.kind) {
                        .sym => |s| try effs.append(self.alloc, s),
                        .ident => |s| {
                            if (!std.mem.eql(u8, s, "State") and !std.mem.eql(u8, s, "Alloc") and !std.mem.eql(u8, s, "Unsafe")) {
                                std.debug.print("fms2zig: error at line {d}: unknown builtin effect '{s}' (only State, Alloc, Unsafe are built-in)\n", .{ enode.line, s });
                                return error.UnknownEffect;
                            }
                        },
                        else => return error.UnknownEffect,
                    }
                }
            }
        }
        return .{
            .params = try params.toOwnedSlice(self.alloc),
            .ret = ret,
            .effects = try effs.toOwnedSlice(self.alloc),
        };
    }

    fn emitConst(self: *Emitter, items: []const *Node) !void {
        // (const @Name T val)
        const sym = try expectSym(items[1]);
        const ty = items[2];
        const val = items[3];
        try self.w("const ");
        try self.writeSym(sym);
        try self.w(": ");
        try self.emitType(ty);
        try self.w(" = ");
        try self.emitConstVal(val, ty);
        try self.w(";\n");
    }

    fn emitConstVal(self: *Emitter, val: *const Node, ty: *const Node) anyerror!void {
        switch (val.kind) {
            .int => |s| try self.w(s),
            .sym => |s| try self.writeSym(s),
            .str => |raw| {
                try self.w("fmsStr(");
                try self.emitZigString(raw);
                try self.w(")");
            },
            .ident => |s| {
                if (std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "false")) {
                    try self.w(s);
                } else {
                    try self.w(s);
                }
            },
            .vec => |elems| {
                var pos: usize = 0;
                try self.emitFlatConst(elems, &pos, ty);
            },
            .list => |litems| {
                if (litems.len == 3) {
                    const op = switch (litems[0].kind) {
                        .ident => |s| s,
                        else => return error.UnsupportedConstExpr,
                    };
                    if (std.mem.eql(u8, op, "<<")) {
                        try self.w("(@as(");
                        try self.emitType(ty);
                        try self.w(", ");
                        try self.emitConstVal(litems[1], ty);
                        try self.w(") << ");
                        try self.emitConstVal(litems[2], ty);
                        try self.w(")");
                        return;
                    }
                    if (std.mem.eql(u8, op, ">>")) {
                        try self.w("(@as(");
                        try self.emitType(ty);
                        try self.w(", ");
                        try self.emitConstVal(litems[1], ty);
                        try self.w(") >> ");
                        try self.emitConstVal(litems[2], ty);
                        try self.w(")");
                        return;
                    }
                    try self.w("(");
                    try self.emitConstVal(litems[1], ty);
                    try self.w(" ");
                    try self.w(op);
                    try self.w(" ");
                    try self.emitConstVal(litems[2], ty);
                    try self.w(")");
                    return;
                }
                if (litems.len == 2 and litems[0].isIdent("-")) {
                    try self.w("(-");
                    try self.emitConstVal(litems[1], ty);
                    try self.w(")");
                    return;
                }
                if (litems.len == 2 and litems[0].isIdent("&")) {
                    try self.w("&");
                    try self.emitConstVal(litems[1], ty);
                    return;
                }
                return error.UnsupportedConstExpr;
            },
            else => return error.UnsupportedConstExpr,
        }
    }

    fn emitFlatConst(self: *Emitter, elems: []const *Node, pos: *usize, ty: *const Node) anyerror!void {
        const resolved = self.resolveType(ty);
        if (resolved.isIdent("str")) {
            if (pos.* >= elems.len) return error.FlatConstUnderflow;
            const el = elems[pos.*];
            if (el.kind == .str) {
                pos.* += 1;
                try self.emitConstVal(el, ty);
            } else {
                // Empty string in flat const table is represented as two 0s (ptr=0, len=0)
                pos.* += 2;
                try self.w("fmsZero(FmsStr)");
            }
            return;
        }
        if (resolved.asList()) |titems| {
            if (titems.len >= 3 and titems[0].isIdent("array")) {
                const count = try self.evalConstUsize(titems[2]);
                try self.emitType(ty);
                try self.w("{ ");
                var i: usize = 0;
                while (i < count) : (i += 1) {
                    if (i > 0) try self.w(", ");
                    try self.emitFlatConst(elems, pos, titems[1]);
                }
                try self.w(" }");
                return;
            }
            if (titems.len >= 1 and titems[0].isIdent("struct")) {
                try self.emitType(ty);
                try self.w("{ ");
                for (titems[1..], 0..) |_, idx| {
                    if (idx > 0) try self.w(", ");
                    const finfo = try self.structFieldAt(titems, idx);
                    try self.w(".");
                    try self.writeFieldName(finfo.name);
                    try self.w(" = ");
                    try self.emitFlatConst(elems, pos, finfo.ty orelse ty);
                }
                try self.w(" }");
                return;
            }
        }
        if (pos.* >= elems.len) return error.FlatConstUnderflow;
        const el = elems[pos.*];
        pos.* += 1;
        try self.emitConstVal(el, ty);
    }

    fn evalConstUsize(self: *Emitter, n: *const Node) anyerror!usize {
        switch (n.kind) {
            .int => |s| return try std.fmt.parseInt(usize, s, 0),
            .sym => |s| {
                const v = self.const_vals.get(s) orelse return error.UnknownConstSize;
                return try self.evalConstUsize(v);
            },
            .list => |items| {
                if (items.len == 3) {
                    const a = try self.evalConstUsize(items[1]);
                    const b = try self.evalConstUsize(items[2]);
                    if (items[0].isIdent("+")) return a + b;
                    if (items[0].isIdent("-")) return a - b;
                    if (items[0].isIdent("*")) return a * b;
                    if (items[0].isIdent("/")) return a / b;
                    if (items[0].isIdent("<<")) return a << @intCast(b);
                    if (items[0].isIdent(">>")) return a >> @intCast(b);
                }
                return error.UnsupportedConstSize;
            },
            else => return error.UnsupportedConstSize,
        }
    }

    fn emitGlobal(self: *Emitter, items: []const *Node) !void {
        // (global @Name T)
        const sym = try expectSym(items[1]);
        const ty = items[2];
        try self.w("var ");
        try self.writeSym(sym);
        try self.w(": ");
        try self.emitType(ty);
        try self.w(" = std.mem.zeroes(");
        try self.emitType(ty);
        try self.w(");\n");
    }

    fn emitTypeDecl(self: *Emitter, items: []const *Node) !void {
        // (type @Name Body)
        const sym = try expectSym(items[1]);
        const body = items[2];
        try self.w("const ");
        try self.writeSym(sym);
        try self.w(" = ");
        try self.emitType(body);
        try self.w(";\n");
    }

    fn emitType(self: *Emitter, ty: *const Node) anyerror!void {
        switch (ty.kind) {
            .ident => |s| {
                if (std.mem.eql(u8, s, "str")) {
                    try self.w("FmsStr");
                } else if (std.mem.eql(u8, s, "bytes")) {
                    try self.w("FmsSlice(u8)");
                } else {
                    // bool, u8..u64, usize, i8..i64, isize, f32, f64
                    try self.w(s);
                }
            },
            .sym => |s| try self.writeSym(s),
            .list => |items| {
                if (items.len == 0) return error.EmptyType;
                if (items[0].isIdent("refine")) {
                    try self.emitType(items[1]);
                } else if (items[0].isIdent("ptr")) {
                    if (items.len == 1) {
                        try self.w("?*anyopaque");
                    } else {
                        try self.w("*");
                        try self.emitType(items[1]);
                    }
                } else if (items[0].isIdent("slice")) {
                    try self.w("FmsSlice(");
                    try self.emitType(items[1]);
                    try self.w(")");
                } else if (items[0].isIdent("array")) {
                    try self.w("[@as(usize, ");
                    try self.emitConstLen(items[2]);
                    try self.w(")]");
                    try self.emitType(items[1]);
                } else if (items[0].isIdent("struct")) {
                    try self.w("extern struct { ");
                    for (items[1..], 0..) |fnode, idx| {
                        if (fnode.asVec()) |pair| {
                            const fname = switch (pair[0].kind) {
                                .ident => |s| s,
                                else => return error.ExpectedFieldName,
                            };
                            try self.writeFieldName(fname);
                            try self.w(": ");
                            try self.emitType(pair[1]);
                            try self.w(", ");
                        } else {
                            try self.wFmt("f{d}: ", .{idx});
                            try self.emitType(fnode);
                            try self.w(", ");
                        }
                    }
                    try self.w("}");
                } else {
                    return error.UnsupportedType;
                }
            },
            else => return error.UnsupportedType,
        }
    }

    fn emitConstLen(self: *Emitter, n: *const Node) !void {
        switch (n.kind) {
            .int => |s| try self.w(s),
            .sym => |s| try self.writeSym(s),
            else => try self.emitConstVal(n, n),
        }
    }

    fn emitFunc(self: *Emitter, items: []const *Node) !void {
        const sym = try expectSym(items[1]);
        const sig = self.funcs.get(sym) orelse return error.MissingFuncSig;

        self.env.clearRetainingCapacity();
        self.loop_stack.clearRetainingCapacity();
        self.cur_ret_ty = sig.ret;
        self.cur_func_abortable = self.abort_funcs.contains(sym);
        self.cur_resume_k = null;
        self.cur_resume_ty = null;

        try self.w("\nfn ");
        try self.writeSym(sym);
        try self.w("(");
        for (sig.params, 0..) |p, idx| {
            if (idx > 0) try self.w(", ");
            const zname = try self.freshLocal(p.name);
            try self.env.append(self.alloc, .{
                .fms_name = p.name,
                .zig_name = zname,
                .ty = p.ty,
            });
            try self.w(zname);
            try self.w(": ");
            try self.emitType(p.ty);
        }
        try self.w(") ");
        if (self.cur_func_abortable) try self.w("FmsAbort!");
        if (sig.ret) |rty| {
            try self.emitType(rty);
        } else {
            try self.w("void");
        }
        try self.w(" {\n");

        // Silence unused parameter warnings & assert param refinements
        for (self.env.items) |b| {
            try self.w("    _ = &");
            try self.w(b.zig_name);
            try self.w(";\n");
        }
        for (self.env.items) |b| {
            try self.emitRefineAssert(b.ty, b.zig_name, 1);
        }

        for (items[3..]) |stmt| {
            try self.emitStmt(stmt, 1, null);
        }

        try self.w("}\n");
    }

    fn emitStmt(self: *Emitter, node: *const Node, indent: usize, yield_label: ?u32) anyerror!void {
        const items = node.asList() orelse return error.ExpectedStmtList;
        if (items.len == 0) return;

        if (items[0].isIdent("let")) {
            // (let name T expr)
            const name = switch (items[1].kind) {
                .ident => |s| s,
                else => return error.ExpectedLetName,
            };
            const ty = items[2];
            const expr = items[3];
            const zname = try self.freshLocal(name);
            const skip_coerce = isDirectTypedExpr(expr);
            try self.writeIndent(indent);
            if (self.needsStructuralCoerce(ty) and !skip_coerce) {
                try self.w("const ");
                try self.w(zname);
                try self.w(" = fmsCoerce(");
                try self.emitType(ty);
                try self.w(", ");
                try self.emitExpr(expr, ty, indent);
                try self.w(");\n");
            } else {
                try self.w("const ");
                try self.w(zname);
                try self.w(": ");
                try self.emitType(ty);
                try self.w(" = ");
                try self.emitExpr(expr, ty, indent);
                try self.w(";\n");
            }
            try self.writeIndent(indent);
            try self.w("_ = &");
            try self.w(zname);
            try self.w(";\n");
            try self.env.append(self.alloc, .{
                .fms_name = name,
                .zig_name = zname,
                .ty = ty,
                .const_usize = self.tryEvalConstLocal(expr),
            });
        } else if (items[0].isIdent("ret")) {
            if (items.len == 1) {
                try self.writeIndent(indent);
                try self.w("return;\n");
            } else if (self.cur_ret_ty != null and extractRefinePred(self.cur_ret_ty.?) != null) {
                const rty = self.cur_ret_ty.?;
                const rname = try self.freshLocal("_ret");
                try self.writeIndent(indent);
                try self.w("const ");
                try self.w(rname);
                try self.w(": ");
                try self.emitType(rty);
                try self.w(" = ");
                try self.emitExpr(items[1], rty, indent);
                try self.w(";\n");
                try self.emitRefineAssert(rty, rname, indent);
                try self.writeIndent(indent);
                try self.w("return ");
                try self.w(rname);
                try self.w(";\n");
            } else {
                try self.writeIndent(indent);
                try self.w("return ");
                try self.emitExpr(items[1], self.cur_ret_ty, indent);
                try self.w(";\n");
            }
        } else if (items[0].isIdent("resume")) {
            // (resume k) or (resume k val) inside tail-resumptive op handler
            const kname = self.cur_resume_k orelse return error.ResumeOutsideHandler;
            if (items.len < 2 or !items[1].isIdent(kname)) return error.InvalidResumeTarget;
            try self.writeIndent(indent);
            if (items.len == 2) {
                try self.w("return;\n");
            } else {
                try self.w("return ");
                try self.emitExpr(items[2], self.cur_resume_ty, indent);
                try self.w(";\n");
            }
        } else if (items[0].isIdent("handle")) {
            // Statement-level handle
            try self.writeIndent(indent);
            try self.emitHandle(items, null, indent);
            try self.w("\n");
        } else if (items[0].isIdent("perform")) {
            // Statement-level perform
            const full_sym = try expectSym(items[1]);
            const eop = self.effect_ops.get(full_sym) orelse return error.UnknownEffectOp;
            try self.writeIndent(indent);
            if (eop.ret != null) try self.w("_ = ");
            try self.emitPerform(items, indent);
            try self.w(";\n");
        } else if (items[0].isIdent("yield")) {
            const lbl = yield_label orelse return error.YieldOutsideIf;
            try self.writeIndent(indent);
            if (items.len == 1) {
                try self.wFmt("break :blk_{d};\n", .{lbl});
            } else {
                try self.wFmt("break :blk_{d} ", .{lbl});
                try self.emitExpr(items[1], null, indent);
                try self.w(";\n");
            }
        } else if (items[0].isIdent("store")) {
            // (store ptr val)
            const elem_ty = self.inferPointeeType(items[1]);
            try self.writeIndent(indent);
            try self.w("fmsStore(");
            try self.emitExpr(items[1], null, indent);
            try self.w(", ");
            try self.emitExpr(items[2], elem_ty, indent);
            try self.w(");\n");
        } else if (items[0].isIdent("var_set")) {
            // (var_set @G steps... val)
            const sym = try expectSym(items[1]);
            const steps = items[2 .. items.len - 1];
            const val = items[items.len - 1];
            const gty = self.globals.get(sym);
            try self.writeIndent(indent);
            const target_ty = try self.emitVarPath(sym, gty, steps, indent);
            try self.w(" = ");
            try self.emitExpr(val, target_ty, indent);
            try self.w(";\n");
        } else if (items[0].isIdent("if")) {
            // Statement-level if: (if cond (do ...)) or (if cond (do ...) (do ...))
            const needs_lbl = containsDirectVoidYield(items[2]) or (items.len >= 4 and containsDirectVoidYield(items[3]));
            const inner_lbl: ?u32 = if (needs_lbl) self.freshId() else null;
            if (inner_lbl) |lbl| {
                try self.writeIndent(indent);
                try self.wFmt("blk_{d}: {{\n", .{lbl});
            }
            const body_ind = if (inner_lbl != null) indent + 1 else indent;
            try self.writeIndent(body_ind);
            try self.w("if (");
            try self.emitExpr(items[1], null, body_ind);
            try self.w(") {\n");
            try self.emitDoBlock(items[2], body_ind + 1, inner_lbl orelse yield_label, null);
            try self.writeIndent(body_ind);
            if (items.len >= 4) {
                try self.w("} else {\n");
                try self.emitDoBlock(items[3], body_ind + 1, inner_lbl orelse yield_label, null);
                try self.writeIndent(body_ind);
            }
            try self.w("}\n");
            if (inner_lbl != null) {
                try self.writeIndent(indent);
                try self.w("}\n");
            }
        } else if (items[0].isIdent("loop")) {
            // Statement-level loop (no value result)
            try self.writeIndent(indent);
            try self.emitLoop(items, null, indent);
            try self.w("\n");
        } else if (items[0].isIdent("break")) {
            if (self.loop_stack.items.len == 0) return error.BreakOutsideLoop;
            const lctx = self.loop_stack.items[self.loop_stack.items.len - 1];
            try self.writeIndent(indent);
            if (items.len == 1) {
                try self.wFmt("break :loop_{d};\n", .{lctx.label_id});
            } else {
                try self.wFmt("break :loop_{d} ", .{lctx.label_id});
                try self.emitExpr(items[1], lctx.result_ty, indent);
                try self.w(";\n");
            }
        } else if (items[0].isIdent("next")) {
            if (self.loop_stack.items.len == 0) return error.NextOutsideLoop;
            const lctx = self.loop_stack.items[self.loop_stack.items.len - 1];
            const vals = items[1..];
            if (vals.len != lctx.vars.len) return error.NextArgCountMismatch;
            try self.writeIndent(indent);
            try self.w("{\n");
            var tmp_names: std.ArrayList([]const u8) = .empty;
            for (vals, 0..) |v, idx| {
                const tname = try std.fmt.allocPrint(self.alloc, "_nx_{d}", .{self.freshId()});
                try tmp_names.append(self.alloc, tname);
                try self.writeIndent(indent + 1);
                try self.w("const ");
                try self.w(tname);
                try self.w(": ");
                try self.emitType(lctx.vars[idx].ty);
                try self.w(" = ");
                try self.emitExpr(v, lctx.vars[idx].ty, indent + 1);
                try self.w(";\n");
            }
            for (lctx.vars, 0..) |lv, idx| {
                try self.writeIndent(indent + 1);
                try self.w(lv.zig_name);
                try self.w(" = ");
                try self.w(tmp_names.items[idx]);
                try self.w(";\n");
            }
            try self.writeIndent(indent + 1);
            try self.w("continue;\n");
            try self.writeIndent(indent);
            try self.w("}\n");
        } else if (items[0].isIdent("call")) {
            // Void or discarded call statement
            const sym = try expectSym(items[1]);
            const sig = self.funcs.get(sym);
            const has_ret = if (sig) |s| s.ret != null else false;
            try self.writeIndent(indent);
            if (has_ret) try self.w("_ = ");
            try self.emitCall(items, indent);
            try self.w(";\n");
        } else if (items[0].isIdent("copy")) {
            try self.writeIndent(indent);
            try self.w("_ = ");
            try self.emitExpr(node, null, indent);
            try self.w(";\n");
        } else if (items[0].isIdent("do")) {
            try self.emitDoBlock(node, indent, yield_label, null);
        } else {
            // Expression used as statement
            try self.writeIndent(indent);
            try self.w("_ = ");
            try self.emitExpr(node, null, indent);
            try self.w(";\n");
        }
    }

    fn emitDoBlock(self: *Emitter, node: *const Node, indent: usize, yield_label: ?u32, yield_ty: ?*const Node) anyerror!void {
        const saved_env_len = self.env.items.len;
        defer self.env.shrinkRetainingCapacity(saved_env_len);

        const items = node.asList() orelse {
            try self.emitStmt(node, indent, yield_label);
            return;
        };
        if (items.len > 0 and items[0].isIdent("do")) {
            for (items[1..]) |stmt| {
                try self.emitStmtWithYieldTy(stmt, indent, yield_label, yield_ty);
            }
        } else {
            try self.emitStmtWithYieldTy(node, indent, yield_label, yield_ty);
        }
    }

    fn emitStmtWithYieldTy(self: *Emitter, node: *const Node, indent: usize, yield_label: ?u32, yield_ty: ?*const Node) anyerror!void {
        if (node.asList()) |items| {
            if (items.len >= 2 and items[0].isIdent("yield")) {
                const lbl = yield_label orelse return error.YieldOutsideIf;
                try self.writeIndent(indent);
                try self.wFmt("break :blk_{d} ", .{lbl});
                try self.emitExpr(items[1], yield_ty, indent);
                try self.w(";\n");
                return;
            }
            if (items.len >= 3 and items[0].isIdent("if") and yield_label != null) {
                try self.writeIndent(indent);
                try self.w("if (");
                try self.emitExpr(items[1], null, indent);
                try self.w(") {\n");
                try self.emitDoBlock(items[2], indent + 1, yield_label, yield_ty);
                try self.writeIndent(indent);
                if (items.len >= 4) {
                    try self.w("} else {\n");
                    try self.emitDoBlock(items[3], indent + 1, yield_label, yield_ty);
                    try self.writeIndent(indent);
                }
                try self.w("}\n");
                return;
            }
        }
        try self.emitStmt(node, indent, yield_label);
    }

    fn emitLoop(self: *Emitter, items: []const *Node, expected_ty: ?*const Node, indent: usize) anyerror!void {
        // (loop [[v0 T0 init0] ...] body...)
        const label_id = self.freshId();
        const bindings_vec = items[1].asVec() orelse return error.ExpectedLoopBindings;
        const saved_env_len = self.env.items.len;
        defer self.env.shrinkRetainingCapacity(saved_env_len);

        var lvars: std.ArrayList(LoopVar) = .empty;

        try self.wFmt("loop_{d}: {{\n", .{label_id});
        for (bindings_vec) |bnode| {
            const triple = bnode.asVec() orelse return error.ExpectedLoopBindingTriple;
            if (triple.len != 3) return error.ExpectedLoopBindingTriple;
            const vname = switch (triple[0].kind) {
                .ident => |s| s,
                else => return error.ExpectedLoopVarName,
            };
            const vty = triple[1];
            const vinit = triple[2];
            const zname = try self.freshLocal(vname);
            try self.writeIndent(indent + 1);
            try self.w("var ");
            try self.w(zname);
            try self.w(": ");
            try self.emitType(vty);
            try self.w(" = ");
            try self.emitExpr(vinit, vty, indent + 1);
            try self.w(";\n");
            try lvars.append(self.alloc, .{ .zig_name = zname, .ty = vty });
            try self.env.append(self.alloc, .{ .fms_name = vname, .zig_name = zname, .ty = vty });
        }

        const lvars_slice = try lvars.toOwnedSlice(self.alloc);
        try self.loop_stack.append(self.alloc, .{
            .label_id = label_id,
            .vars = lvars_slice,
            .result_ty = expected_ty,
        });
        defer _ = self.loop_stack.pop();

        try self.writeIndent(indent + 1);
        try self.w("while (true) {\n");
        for (items[2..]) |stmt| {
            try self.emitStmt(stmt, indent + 2, null);
        }
        try self.writeIndent(indent + 1);
        try self.w("}\n");
        try self.writeIndent(indent);
        try self.w("}");
    }

    fn emitExpr(self: *Emitter, node: *const Node, expected_ty: ?*const Node, indent: usize) anyerror!void {
        switch (node.kind) {
            .int => |s| {
                if (expected_ty) |ety| {
                    if (self.isNumericType(ety)) {
                        try self.w("@as(");
                        try self.emitType(ety);
                        try self.w(", ");
                        try self.w(s);
                        try self.w(")");
                        return;
                    }
                }
                try self.w(s);
            },
            .sym => |s| try self.writeSym(s),
            .ident => |s| {
                if (std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "false")) {
                    try self.w(s);
                    return;
                }
                if (self.lookupLocal(s)) |b| {
                    try self.w(b.zig_name);
                    return;
                }
                std.debug.print("fms2zig: unknown local '{s}' at line {d}\n", .{ s, node.line });
                return error.UnknownLocal;
            },
            .str => |raw| {
                try self.w("fmsStr(");
                try self.emitZigString(raw);
                try self.w(")");
            },
            .list => |items| {
                if (items.len == 0) return error.EmptyExpr;
                const op = switch (items[0].kind) {
                    .ident => |s| s,
                    else => return error.ExpectedOpIdent,
                };

                if (std.mem.eql(u8, op, "const") or std.mem.eql(u8, op, "refine") or std.mem.eql(u8, op, "unrefine")) {
                    try self.emitExpr(items[1], expected_ty, indent);
                } else if (std.mem.eql(u8, op, "const.bits")) {
                    const ety = expected_ty orelse return error.ConstBitsNeedsType;
                    try self.w("fmsFloatBits(");
                    try self.emitType(ety);
                    try self.w(", ");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "zero")) {
                    const ety = expected_ty orelse return error.ZeroNeedsType;
                    try self.w("fmsZero(");
                    try self.emitType(ety);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "text")) {
                    const raw = switch (items[1].kind) {
                        .str => |s| s,
                        else => return error.ExpectedStringLit,
                    };
                    try self.w("fmsStr(");
                    try self.emitZigString(raw);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "bytes_of")) {
                    try self.w("fmsBytesOf(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "str_of")) {
                    try self.w("fmsStrOf(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "new")) {
                    const ety = expected_ty orelse return error.NewNeedsType;
                    const elem_ty = self.unwrapPtrType(ety) orelse return error.NewNeedsPtrType;
                    try self.w("fmsNew(");
                    try self.emitType(elem_ty);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "new_slice")) {
                    const ety = expected_ty orelse return error.NewSliceNeedsType;
                    const elem_ty = self.unwrapSliceElemType(ety) orelse return error.NewSliceNeedsSliceType;
                    try self.w("fmsNewSlice(");
                    try self.emitType(elem_ty);
                    try self.w(", ");
                    try self.emitExpr(items[1], &USIZE_NODE, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], &USIZE_NODE, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "slice")) {
                    // (slice s lo hi cap) for slices, or (slice s lo hi) for str
                    const sty = expected_ty orelse self.inferType(items[1]) orelse return error.SliceNeedsType;
                    const rsty = self.resolveType(sty);
                    if (rsty.isIdent("str") or items.len == 4) {
                        try self.w("fmsSliceStr(");
                        try self.emitExpr(items[1], null, indent);
                        try self.w(", ");
                        try self.emitExpr(items[2], &USIZE_NODE, indent);
                        try self.w(", ");
                        try self.emitExpr(items[3], &USIZE_NODE, indent);
                        try self.w(")");
                    } else {
                        const elem_ty = self.unwrapSliceElemType(sty) orelse return error.SliceNeedsSliceType;
                        try self.w("fmsSlice(");
                        try self.emitType(elem_ty);
                        try self.w(", ");
                        try self.emitExpr(items[1], null, indent);
                        try self.w(", ");
                        try self.emitExpr(items[2], &USIZE_NODE, indent);
                        try self.w(", ");
                        try self.emitExpr(items[3], &USIZE_NODE, indent);
                        try self.w(", ");
                        try self.emitExpr(items[4], &USIZE_NODE, indent);
                        try self.w(")");
                    }
                } else if (std.mem.eql(u8, op, "copy")) {
                    // (copy dst src)
                    const dty = self.inferType(items[1]) orelse return error.CopyNeedsType;
                    const elem_ty = self.unwrapSliceElemType(dty) orelse return error.CopyNeedsSliceType;
                    try self.w("fmsCopy(");
                    try self.emitType(elem_ty);
                    try self.w(", ");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "add.wrap")) {
                    try self.emitBinOp(items[1], items[2], "+%", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "sub.wrap")) {
                    try self.emitBinOp(items[1], items[2], "-%", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "mul.wrap")) {
                    try self.emitBinOp(items[1], items[2], "*%", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "div")) {
                    const op_ty = expected_ty orelse self.inferType(items[1]) orelse self.inferType(items[2]);
                    try self.w("fmsDiv(");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], op_ty, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "rem")) {
                    const op_ty = expected_ty orelse self.inferType(items[1]) orelse self.inferType(items[2]);
                    try self.w("fmsRem(");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], op_ty, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "bit_and")) {
                    try self.emitBinOp(items[1], items[2], "&", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "bit_or")) {
                    try self.emitBinOp(items[1], items[2], "|", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "bit_xor")) {
                    try self.emitBinOp(items[1], items[2], "^", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "bit_not")) {
                    try self.w("(~(");
                    try self.emitExpr(items[1], expected_ty, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "shl")) {
                    const op_ty = expected_ty orelse self.inferType(items[1]);
                    try self.w("fmsShl(");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], op_ty orelse &USIZE_NODE, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "shr")) {
                    const op_ty = expected_ty orelse self.inferType(items[1]);
                    try self.w("fmsShr(");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], op_ty orelse &USIZE_NODE, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "and")) {
                    try self.w("(");
                    for (items[1..], 0..) |arg, idx| {
                        if (idx > 0) try self.w(" and ");
                        try self.w("(");
                        try self.emitExpr(arg, null, indent);
                        try self.w(")");
                    }
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "or")) {
                    try self.w("(");
                    for (items[1..], 0..) |arg, idx| {
                        if (idx > 0) try self.w(" or ");
                        try self.w("(");
                        try self.emitExpr(arg, null, indent);
                        try self.w(")");
                    }
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "not")) {
                    try self.w("(!(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "len")) {
                    try self.w("(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(").len");
                } else if (std.mem.eql(u8, op, "=")) {
                    try self.emitTypedCmp("fmsCmpEq", items[1..], indent);
                } else if (std.mem.eql(u8, op, "!=")) {
                    try self.emitTypedCmp("fmsCmpNe", items[1..], indent);
                } else if (std.mem.eql(u8, op, "<")) {
                    try self.emitTypedCmp("fmsCmpLt", items[1..], indent);
                } else if (std.mem.eql(u8, op, "<=")) {
                    try self.emitTypedCmp("fmsCmpLe", items[1..], indent);
                } else if (std.mem.eql(u8, op, ">")) {
                    try self.emitTypedCmp("fmsCmpGt", items[1..], indent);
                } else if (std.mem.eql(u8, op, ">=")) {
                    try self.emitTypedCmp("fmsCmpGe", items[1..], indent);
                } else if (std.mem.eql(u8, op, "perform")) {
                    try self.emitPerform(items, indent);
                } else if (std.mem.eql(u8, op, "handle")) {
                    try self.emitHandle(items, expected_ty, indent);
                } else if (std.mem.eql(u8, op, "eq")) {
                    const op_ty = self.inferType(items[1]) orelse self.inferType(items[2]);
                    try self.w("((");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(") == (");
                    try self.emitExpr(items[2], op_ty, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "ne")) {
                    const op_ty = self.inferType(items[1]) orelse self.inferType(items[2]);
                    try self.w("((");
                    try self.emitExpr(items[1], op_ty, indent);
                    try self.w(") != (");
                    try self.emitExpr(items[2], op_ty, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "ult")) {
                    try self.emitCmp("fmsCmpUlt", items[1], items[2], indent);
                } else if (std.mem.eql(u8, op, "ule")) {
                    try self.emitCmp("fmsCmpUle", items[1], items[2], indent);
                } else if (std.mem.eql(u8, op, "slt")) {
                    try self.emitCmp("fmsCmpSlt", items[1], items[2], indent);
                } else if (std.mem.eql(u8, op, "sle")) {
                    try self.emitCmp("fmsCmpSle", items[1], items[2], indent);
                } else if (std.mem.eql(u8, op, "fadd")) {
                    try self.emitBinOp(items[1], items[2], "+", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "fsub")) {
                    try self.emitBinOp(items[1], items[2], "-", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "fmul")) {
                    try self.emitBinOp(items[1], items[2], "*", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "fdiv")) {
                    try self.emitBinOp(items[1], items[2], "/", expected_ty, indent);
                } else if (std.mem.eql(u8, op, "feq")) {
                    try self.w("((");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(") == (");
                    try self.emitExpr(items[2], null, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "flt")) {
                    try self.w("((");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(") < (");
                    try self.emitExpr(items[2], null, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "fle")) {
                    try self.w("((");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(") <= (");
                    try self.emitExpr(items[2], null, indent);
                    try self.w("))");
                } else if (std.mem.eql(u8, op, "convert.wrap")) {
                    const ety = expected_ty orelse return error.ConvertNeedsType;
                    try self.w("fmsConvertWrap(");
                    try self.emitType(ety);
                    try self.w(", ");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "fconvert")) {
                    const ety = expected_ty orelse return error.FconvertNeedsType;
                    try self.w("fmsFconvert(");
                    try self.emitType(ety);
                    try self.w(", ");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "reinterpret")) {
                    const ety = expected_ty orelse return error.ReinterpretNeedsType;
                    try self.w("fmsReinterpret(");
                    try self.emitType(ety);
                    try self.w(", ");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "load")) {
                    try self.w("(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(").*");
                } else if (std.mem.eql(u8, op, "addr")) {
                    // (addr base step1 step2 ...)
                    const base_ty = self.inferType(items[1]);
                    try self.w("&(");
                    _ = try self.emitExprPath(items[1], base_ty, items[2..], indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "var_addr")) {
                    const sym = try expectSym(items[1]);
                    const gty = self.globals.get(sym);
                    try self.w("&(");
                    _ = try self.emitVarPath(sym, gty, items[2..], indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "var_get")) {
                    const sym = try expectSym(items[1]);
                    const gty = self.globals.get(sym);
                    try self.w("(");
                    _ = try self.emitVarPath(sym, gty, items[2..], indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "field")) {
                    // (field agg .Name) or (field agg idx)
                    const agg_ty = self.inferType(items[1]);
                    try self.emitFieldAccess(items[1], agg_ty, items[2], indent);
                } else if (std.mem.eql(u8, op, "elem")) {
                    // (elem arr/str/slice idx)
                    try self.w("fmsElem(");
                    try self.emitExpr(items[1], null, indent);
                    try self.w(", ");
                    try self.emitExpr(items[2], &USIZE_NODE, indent);
                    try self.w(")");
                } else if (std.mem.eql(u8, op, "with")) {
                    // (with agg .Field val) or (with agg idx val)
                    const lbl = self.freshId();
                    const agg_ty = expected_ty orelse self.inferType(items[1]);
                    const field_info = try self.resolveFieldSpec(agg_ty, items[2]);
                    try self.wFmt("blk_{d}: {{ var _w = ", .{lbl});
                    try self.emitExpr(items[1], agg_ty, indent);
                    try self.w("; _w.");
                    try self.writeFieldName(field_info.name);
                    try self.w(" = ");
                    try self.emitExpr(items[3], field_info.ty, indent);
                    try self.wFmt("; break :blk_{d} _w; }}", .{lbl});
                } else if (std.mem.eql(u8, op, "with_elem")) {
                    // (with_elem arr idx val)
                    const lbl = self.freshId();
                    const arr_ty = expected_ty orelse self.inferType(items[1]);
                    const elem_ty = self.unwrapArrayElemType(arr_ty);
                    try self.wFmt("blk_{d}: {{ var _w = ", .{lbl});
                    try self.emitExpr(items[1], arr_ty, indent);
                    try self.w("; _w[fmsConvertWrap(usize, ");
                    try self.emitExpr(items[2], &USIZE_NODE, indent);
                    try self.w(")] = ");
                    try self.emitExpr(items[3], elem_ty, indent);
                    try self.wFmt("; break :blk_{d} _w; }}", .{lbl});
                } else if (std.mem.eql(u8, op, "make")) {
                    const ety = expected_ty orelse return error.MakeNeedsType;
                    const resolved = self.resolveType(ety);
                    const titems = resolved.asList() orelse return error.MakeNeedsAggregateType;
                    if (titems[0].isIdent("array")) {
                        try self.emitType(ety);
                        try self.w("{ ");
                        for (items[1..], 0..) |arg, idx| {
                            if (idx > 0) try self.w(", ");
                            try self.emitExpr(arg, titems[1], indent);
                        }
                        try self.w(" }");
                    } else if (titems[0].isIdent("struct")) {
                        if (ety.kind == .sym) {
                            try self.emitType(ety);
                            try self.w("{ ");
                        } else {
                            try self.w(".{ ");
                        }
                        for (items[1..], 0..) |arg, idx| {
                            if (idx > 0) try self.w(", ");
                            const finfo = try self.structFieldAt(titems, idx);
                            try self.w(".");
                            try self.writeFieldName(finfo.name);
                            try self.w(" = ");
                            try self.emitCoercedExpr(arg, finfo.ty, indent);
                        }
                        try self.w(" }");
                    } else {
                        return error.MakeNeedsAggregateType;
                    }
                } else if (std.mem.eql(u8, op, "call")) {
                    try self.emitCall(items, indent);
                } else if (std.mem.eql(u8, op, "if")) {
                    // Value-producing if: (if cond (do ... (yield v1)) (do ... (yield v2)))
                    const lbl = self.freshId();
                    try self.wFmt("blk_{d}: {{\n", .{lbl});
                    try self.writeIndent(indent + 1);
                    try self.w("if (");
                    try self.emitExpr(items[1], null, indent + 1);
                    try self.w(") {\n");
                    try self.emitDoBlock(items[2], indent + 2, lbl, expected_ty);
                    try self.writeIndent(indent + 1);
                    if (items.len >= 4) {
                        try self.w("} else {\n");
                        try self.emitDoBlock(items[3], indent + 2, lbl, expected_ty);
                        try self.writeIndent(indent + 1);
                    }
                    try self.w("}\n");
                    try self.writeIndent(indent);
                    try self.w("}");
                } else if (std.mem.eql(u8, op, "loop")) {
                    try self.emitLoop(items, expected_ty, indent);
                } else {
                    std.debug.print("Unsupported op: {s} at line {d}\n", .{ op, node.line });
                    return error.UnsupportedOp;
                }
            },
            else => return error.UnsupportedExpr,
        }
    }

    fn emitBinOp(self: *Emitter, lhs: *const Node, rhs: *const Node, zig_op: []const u8, expected_ty: ?*const Node, indent: usize) !void {
        const op_ty = expected_ty orelse self.inferType(lhs) orelse self.inferType(rhs);
        try self.w("((");
        try self.emitExpr(lhs, op_ty, indent);
        try self.w(") ");
        try self.w(zig_op);
        try self.w(" (");
        try self.emitExpr(rhs, op_ty, indent);
        try self.w("))");
    }

    fn emitTypedCmp(self: *Emitter, fn_name: []const u8, args: []const *Node, indent: usize) !void {
        if (args.len < 2) return error.ExpectedAtLeastTwoCmpArgs;
        // Infer common type from first non-literal operand
        var op_ty: ?*const Node = null;
        for (args) |a| {
            if (self.inferType(a)) |t| {
                op_ty = t;
                break;
            }
        }
        if (args.len == 2) {
            try self.w(fn_name);
            try self.w("(");
            try self.emitExpr(args[0], op_ty, indent);
            try self.w(", ");
            try self.emitExpr(args[1], op_ty, indent);
            try self.w(")");
            return;
        }
        // N-ary chained comparison: bind each operand once to avoid double-evaluation
        const lbl = self.freshId();
        var tmp_names: std.ArrayList([]const u8) = .empty;
        try self.wFmt("blk_{d}: {{ ", .{lbl});
        for (args) |a| {
            const tname = try std.fmt.allocPrint(self.alloc, "_cmp_{d}", .{self.freshId()});
            try tmp_names.append(self.alloc, tname);
            try self.w("const ");
            try self.w(tname);
            try self.w(" = ");
            try self.emitExpr(a, op_ty, indent);
            try self.w("; ");
        }
        try self.wFmt("break :blk_{d} (", .{lbl});
        for (0..args.len - 1) |i| {
            if (i > 0) try self.w(" and ");
            try self.w(fn_name);
            try self.w("(");
            try self.w(tmp_names.items[i]);
            try self.w(", ");
            try self.w(tmp_names.items[i + 1]);
            try self.w(")");
        }
        try self.w("); }");
    }

    fn emitRefineAssert(self: *Emitter, ty: *const Node, zig_val_name: []const u8, indent: usize) !void {
        const pred = extractRefinePred(ty) orelse return;
        const saved_len = self.env.items.len;
        defer self.env.shrinkRetainingCapacity(saved_len);
        try self.env.append(self.alloc, .{
            .fms_name = "self",
            .zig_name = zig_val_name,
            .ty = ty,
        });
        try self.writeIndent(indent);
        try self.w("std.debug.assert(");
        try self.emitExpr(pred, null, indent);
        try self.w(");\n");
    }

    fn emitPerform(self: *Emitter, items: []const *Node, indent: usize) !void {
        // (perform @Eff.op arg0 arg1 ...)
        const full_sym = try expectSym(items[1]);
        const eop = self.effect_ops.get(full_sym) orelse return error.UnknownEffectOp;
        const args = items[2..];
        const is_abortable = self.abort_effects.contains(eop.eff_sym);
        const lbl = self.freshId();

        const saved_env_len = self.env.items.len;
        defer self.env.shrinkRetainingCapacity(saved_env_len);

        try self.wFmt("blk_{d}: {{\n", .{lbl});
        var arg_names: std.ArrayList([]const u8) = .empty;
        for (args, 0..) |arg, idx| {
            const p = if (idx < eop.params.len) eop.params[idx] else return error.PerformArgCountMismatch;
            const aname = try self.freshLocal(p.name);
            try arg_names.append(self.alloc, aname);
            try self.writeIndent(indent + 1);
            try self.w("const ");
            try self.w(aname);
            try self.w(": ");
            try self.emitType(p.ty);
            try self.w(" = ");
            try self.emitCoercedExpr(arg, p.ty, indent + 1);
            try self.w(";\n");
            try self.writeIndent(indent + 1);
            try self.w("_ = &");
            try self.w(aname);
            try self.w(";\n");
            try self.env.append(self.alloc, .{
                .fms_name = p.name,
                .zig_name = aname,
                .ty = p.ty,
            });
            try self.emitRefineAssert(p.ty, aname, indent + 1);
        }

        try self.writeIndent(indent + 1);
        try self.wFmt("const _eh_{d} = cur_H_", .{lbl});
        try self.writeSymRaw(eop.eff_sym);
        try self.wFmt(" orelse @panic(\"unhandled effect {s}\");\n", .{eop.eff_sym});

        try self.writeIndent(indent + 1);
        if (eop.ret) |rty| {
            const rname = try self.freshLocal("_eres");
            try self.w("const ");
            try self.w(rname);
            try self.w(": ");
            try self.emitType(rty);
            try self.w(" = ");
            if (is_abortable) try self.w("try ");
            try self.wFmt("_eh_{d}.op_", .{lbl});
            try self.w(eop.op_name);
            try self.wFmt("(_eh_{d}.ctx", .{lbl});
            for (arg_names.items) |an| {
                try self.w(", ");
                try self.w(an);
            }
            try self.w(");\n");
            try self.emitRefineAssert(rty, rname, indent + 1);
            try self.writeIndent(indent + 1);
            try self.wFmt("break :blk_{d} ", .{lbl});
            try self.w(rname);
            try self.w(";\n");
        } else {
            if (is_abortable) try self.w("try ");
            try self.wFmt("_eh_{d}.op_", .{lbl});
            try self.w(eop.op_name);
            try self.wFmt("(_eh_{d}.ctx", .{lbl});
            for (arg_names.items) |an| {
                try self.w(", ");
                try self.w(an);
            }
            try self.w(");\n");
            try self.writeIndent(indent + 1);
            try self.wFmt("break :blk_{d};\n", .{lbl});
        }
        try self.writeIndent(indent);
        try self.w("}");
    }

    fn emitHandle(self: *Emitter, items: []const *Node, expected_ty: ?*const Node, indent: usize) !void {
        // (handle body [@Eff (op opName [args...] k op_body...) ...] ...)
        const body_node = items[1];
        const clauses = items[2..];
        const hid = self.freshId();

        // Determine whether any op clause in this handle is an abort handler (resume_count == 0)
        var has_abort_op = false;
        for (clauses) |clause| {
            const citems = clause.asVec() orelse return error.ExpectedHandleClauseVec;
            for (citems[1..]) |op_clause| {
                const oitems = op_clause.asList() orelse return error.ExpectedOpClause;
                const k_name = switch (oitems[3].kind) {
                    .ident => |s| s,
                    else => return error.ExpectedContName,
                };
                const rc = try checkOneShotSeq(oitems[4..], k_name);
                if (rc == 0) has_abort_op = true;
            }
        }

        // Collect all outer locals referenced in op clauses (and in body if has_abort_op)
        var captured: std.ArrayList(Binding) = .empty;
        for (clauses) |clause| {
            const citems = clause.asVec() orelse return error.ExpectedHandleClauseVec;
            for (citems[1..]) |op_clause| {
                const oitems = op_clause.asList() orelse return error.ExpectedOpClause;
                for (oitems[4..]) |b| {
                    try self.collectCapturedLocals(b, &captured);
                }
            }
        }
        if (has_abort_op) {
            try self.collectCapturedLocals(body_node, &captured);
        }

        try self.wFmt("blk_{d}: {{\n", .{hid});

        // Emit context struct for captured locals (and abort state if needed)
        try self.writeIndent(indent + 1);
        try self.wFmt("const _Ctx_{d} = struct {{\n", .{hid});
        for (captured.items, 0..) |b, ci| {
            try self.writeIndent(indent + 2);
            try self.wFmt("c_{d}: ", .{ci});
            try self.emitType(b.ty);
            try self.w(",\n");
        }
        if (has_abort_op) {
            try self.writeIndent(indent + 2);
            try self.w("aborted: bool = false,\n");
            if (expected_ty) |ety| {
                try self.writeIndent(indent + 2);
                try self.w("abort_val: ");
                try self.emitType(ety);
                try self.w(" = undefined,\n");
            }
        }
        try self.writeIndent(indent + 1);
        try self.w("};\n");

        try self.writeIndent(indent + 1);
        try self.wFmt("var _ctx_{d} = _Ctx_{d}{{", .{ hid, hid });
        for (captured.items, 0..) |b, ci| {
            if (ci > 0) try self.w(",");
            try self.wFmt(" .c_{d} = {s}", .{ ci, b.zig_name });
        }
        try self.w(" };\n");
        try self.writeIndent(indent + 1);
        try self.wFmt("_ = &_ctx_{d};\n", .{hid});

        // Emit local struct with handler op functions (and body runner if has_abort_op)
        try self.writeIndent(indent + 1);
        try self.wFmt("const _Impl_{d} = struct {{\n", .{hid});

        for (clauses) |clause| {
            const citems = clause.asVec() orelse return error.ExpectedHandleClauseVec;
            const eff_sym = try expectSym(citems[0]);
            const eff_abortable = self.abort_effects.contains(eff_sym);
            for (citems[1..]) |op_clause| {
                const oitems = op_clause.asList() orelse return error.ExpectedOpClause;
                const op_name = switch (oitems[1].kind) {
                    .ident => |s| s,
                    else => return error.ExpectedOpName,
                };
                const arg_names_vec = oitems[2].asVec() orelse return error.ExpectedOpArgVec;
                const k_name = switch (oitems[3].kind) {
                    .ident => |s| s,
                    else => return error.ExpectedContName,
                };
                const op_body = oitems[4..];
                const full_sym = try std.fmt.allocPrint(self.alloc, "{s}.{s}", .{ eff_sym, op_name });
                const eop = self.effect_ops.get(full_sym) orelse return error.UnknownEffectOp;
                const rcount = try checkOneShotSeq(op_body, k_name);

                // Save outer emitter state
                const saved_env = self.env;
                const saved_loops = self.loop_stack;
                const saved_ret = self.cur_ret_ty;
                const saved_abortable = self.cur_func_abortable;
                const saved_rk = self.cur_resume_k;
                const saved_rty = self.cur_resume_ty;
                self.env = .empty;
                self.loop_stack = .empty;
                self.cur_ret_ty = eop.ret;
                self.cur_func_abortable = eff_abortable;
                self.cur_resume_k = if (rcount == 1) k_name else null;
                self.cur_resume_ty = eop.ret;
                defer {
                    self.env = saved_env;
                    self.loop_stack = saved_loops;
                    self.cur_ret_ty = saved_ret;
                    self.cur_func_abortable = saved_abortable;
                    self.cur_resume_k = saved_rk;
                    self.cur_resume_ty = saved_rty;
                }

                try self.writeIndent(indent + 2);
                try self.w("fn op_");
                try self.writeSymRaw(eff_sym);
                try self.w("_");
                try self.w(op_name);
                try self.w("(_ctx_raw_");
                try self.wFmt("{d}: ?*anyopaque", .{hid});
                var param_znames: std.ArrayList([]const u8) = .empty;
                for (arg_names_vec, 0..) |anode, idx| {
                    const aname = switch (anode.kind) {
                        .ident => |s| s,
                        else => return error.ExpectedOpArgName,
                    };
                    const pty = if (idx < eop.params.len) eop.params[idx].ty else return error.OpArgCountMismatch;
                    const zname = try self.freshLocal(aname);
                    try param_znames.append(self.alloc, zname);
                    try self.w(", ");
                    try self.w(zname);
                    try self.w(": ");
                    try self.emitType(pty);
                    try self.env.append(self.alloc, .{ .fms_name = aname, .zig_name = zname, .ty = pty });
                }
                try self.w(") ");
                if (eff_abortable) try self.w("FmsAbort!");
                if (eop.ret) |rty| {
                    try self.emitType(rty);
                } else {
                    try self.w("void");
                }
                try self.w(" {\n");

                // Unpack context
                if (captured.items.len > 0 or rcount == 0) {
                    try self.writeIndent(indent + 3);
                    try self.wFmt("const _ctx_p_{d}: *_Ctx_{d} = @ptrCast(@alignCast(_ctx_raw_{d}.?));\n", .{ hid, hid, hid });
                    try self.writeIndent(indent + 3);
                    try self.wFmt("_ = &_ctx_p_{d};\n", .{hid});
                } else {
                    try self.writeIndent(indent + 3);
                    try self.wFmt("_ = _ctx_raw_{d};\n", .{hid});
                }
                for (captured.items, 0..) |b, ci| {
                    const cname = try self.freshLocal(b.fms_name);
                    try self.writeIndent(indent + 3);
                    try self.wFmt("const {s} = _ctx_p_{d}.c_{d};\n", .{ cname, hid, ci });
                    try self.writeIndent(indent + 3);
                    try self.wFmt("_ = &{s};\n", .{cname});
                    // Prepend captured locals before op params (so op params shadow outer locals if same name)
                    try self.env.insert(self.alloc, ci, .{
                        .fms_name = b.fms_name,
                        .zig_name = cname,
                        .ty = b.ty,
                        .const_usize = b.const_usize,
                    });
                }
                for (param_znames.items) |pz| {
                    try self.writeIndent(indent + 3);
                    try self.wFmt("_ = &{s};\n", .{pz});
                }

                if (rcount == 1) {
                    // Tail-resumptive handler: emit statements directly; (resume k val) -> return val;
                    for (op_body) |stmt| {
                        try self.emitStmt(stmt, indent + 3, null);
                    }
                } else {
                    // Abort handler (rcount == 0): evaluate body, store abort_val, return error.EffectAbort
                    const abort_lbl = self.freshId();
                    if (expected_ty) |ety| {
                        try self.writeIndent(indent + 3);
                        try self.wFmt("const _aval_{d}: ", .{hid});
                        try self.emitType(ety);
                        try self.wFmt(" = blk_{d}: {{\n", .{abort_lbl});
                        for (op_body, 0..) |stmt, si| {
                            const is_last = (si + 1 == op_body.len);
                            if (is_last and !isStmtForm(stmt)) {
                                try self.writeIndent(indent + 4);
                                try self.wFmt("break :blk_{d} ", .{abort_lbl});
                                try self.emitCoercedExpr(stmt, ety, indent + 4);
                                try self.w(";\n");
                            } else {
                                try self.emitStmtWithYieldTy(stmt, indent + 4, abort_lbl, ety);
                            }
                        }
                        try self.writeIndent(indent + 3);
                        try self.w("};\n");
                        try self.writeIndent(indent + 3);
                        try self.wFmt("_ctx_p_{d}.abort_val = _aval_{d};\n", .{ hid, hid });
                    } else {
                        for (op_body) |stmt| {
                            try self.emitStmt(stmt, indent + 3, null);
                        }
                    }
                    try self.writeIndent(indent + 3);
                    try self.wFmt("_ctx_p_{d}.aborted = true;\n", .{hid});
                    try self.writeIndent(indent + 3);
                    try self.w("return error.EffectAbort;\n");
                }

                try self.writeIndent(indent + 2);
                try self.w("}\n");
            }
        }

        // If has_abort_op, emit run_body helper inside _Impl
        if (has_abort_op) {
            const saved_env = self.env;
            const saved_loops = self.loop_stack;
            const saved_abortable = self.cur_func_abortable;
            self.env = .empty;
            self.loop_stack = .empty;
            self.cur_func_abortable = true;
            defer {
                self.env = saved_env;
                self.loop_stack = saved_loops;
                self.cur_func_abortable = saved_abortable;
            }

            try self.writeIndent(indent + 2);
            try self.wFmt("fn run_body(_ctx_b_{d}: *_Ctx_{d}) FmsAbort!", .{ hid, hid });
            if (expected_ty) |ety| {
                try self.emitType(ety);
            } else {
                try self.w("void");
            }
            try self.w(" {\n");
            try self.writeIndent(indent + 3);
            try self.wFmt("_ = &_ctx_b_{d};\n", .{hid});
            for (captured.items, 0..) |b, ci| {
                const cname = try self.freshLocal(b.fms_name);
                try self.writeIndent(indent + 3);
                try self.wFmt("const {s} = _ctx_b_{d}.c_{d};\n", .{ cname, hid, ci });
                try self.writeIndent(indent + 3);
                try self.wFmt("_ = &{s};\n", .{cname});
                try self.env.append(self.alloc, .{
                    .fms_name = b.fms_name,
                    .zig_name = cname,
                    .ty = b.ty,
                    .const_usize = b.const_usize,
                });
            }
            if (expected_ty) |ety| {
                if (body_node.asList()) |bitems| {
                    if (bitems.len > 0 and bitems[0].isIdent("do")) {
                        const rlbl = self.freshId();
                        try self.writeIndent(indent + 3);
                        try self.wFmt("return blk_{d}: {{\n", .{rlbl});
                        try self.emitDoBlock(body_node, indent + 4, rlbl, ety);
                        try self.writeIndent(indent + 3);
                        try self.w("};\n");
                    } else {
                        try self.writeIndent(indent + 3);
                        try self.w("return ");
                        try self.emitCoercedExpr(body_node, ety, indent + 3);
                        try self.w(";\n");
                    }
                } else {
                    try self.writeIndent(indent + 3);
                    try self.w("return ");
                    try self.emitCoercedExpr(body_node, ety, indent + 3);
                    try self.w(";\n");
                }
            } else {
                try self.emitStmt(body_node, indent + 3, null);
            }
            try self.writeIndent(indent + 2);
            try self.w("}\n");
        }

        try self.writeIndent(indent + 1);
        try self.w("};\n");

        // Save previous handlers and install new ones with defer restore
        for (clauses, 0..) |clause, ci| {
            const citems = clause.asVec() orelse return error.ExpectedHandleClauseVec;
            const eff_sym = try expectSym(citems[0]);
            const decl = self.effects.get(eff_sym) orelse return error.UnknownEffect;

            try self.writeIndent(indent + 1);
            try self.wFmt("const _prev_{d}_{d} = cur_H_", .{ hid, ci });
            try self.writeSymRaw(eff_sym);
            try self.w(";\n");
            try self.writeIndent(indent + 1);
            try self.w("defer cur_H_");
            try self.writeSymRaw(eff_sym);
            try self.wFmt(" = _prev_{d}_{d};\n", .{ hid, ci });

            try self.writeIndent(indent + 1);
            try self.w("cur_H_");
            try self.writeSymRaw(eff_sym);
            try self.w(" = .{\n");
            try self.writeIndent(indent + 2);
            try self.wFmt(".ctx = @ptrCast(&_ctx_{d}),\n", .{hid});
            for (decl.ops) |op| {
                try self.writeIndent(indent + 2);
                try self.w(".op_");
                try self.w(op.op_name);
                try self.wFmt(" = &_Impl_{d}.op_", .{hid});
                try self.writeSymRaw(eff_sym);
                try self.w("_");
                try self.w(op.op_name);
                try self.w(",\n");
            }
            try self.writeIndent(indent + 1);
            try self.w("};\n");
        }

        // Execute body
        if (has_abort_op) {
            try self.writeIndent(indent + 1);
            if (expected_ty != null) {
                try self.wFmt("const _hres_{d} = _Impl_{d}.run_body(&_ctx_{d}) catch |err| switch (err) {{\n", .{ hid, hid, hid });
                try self.writeIndent(indent + 2);
                if (self.cur_func_abortable) {
                    try self.wFmt("error.EffectAbort => if (_ctx_{d}.aborted) break :blk_{d} _ctx_{d}.abort_val else return error.EffectAbort,\n", .{ hid, hid, hid });
                } else {
                    try self.wFmt("error.EffectAbort => if (_ctx_{d}.aborted) break :blk_{d} _ctx_{d}.abort_val else unreachable,\n", .{ hid, hid, hid });
                }
                try self.writeIndent(indent + 1);
                try self.w("};\n");
                try self.writeIndent(indent + 1);
                try self.wFmt("break :blk_{d} _hres_{d};\n", .{ hid, hid });
            } else {
                try self.wFmt("_Impl_{d}.run_body(&_ctx_{d}) catch |err| switch (err) {{\n", .{ hid, hid });
                try self.writeIndent(indent + 2);
                if (self.cur_func_abortable) {
                    try self.wFmt("error.EffectAbort => if (_ctx_{d}.aborted) break :blk_{d} else return error.EffectAbort,\n", .{ hid, hid });
                } else {
                    try self.wFmt("error.EffectAbort => if (_ctx_{d}.aborted) break :blk_{d} else unreachable,\n", .{ hid, hid });
                }
                try self.writeIndent(indent + 1);
                try self.w("};\n");
                try self.writeIndent(indent + 1);
                try self.wFmt("break :blk_{d};\n", .{hid});
            }
        } else {
            if (expected_ty) |ety| {
                if (body_node.asList()) |bitems| {
                    if (bitems.len > 0 and bitems[0].isIdent("do")) {
                        try self.emitDoBlock(body_node, indent + 1, hid, ety);
                    } else {
                        try self.writeIndent(indent + 1);
                        try self.wFmt("break :blk_{d} ", .{hid});
                        try self.emitCoercedExpr(body_node, ety, indent + 1);
                        try self.w(";\n");
                    }
                } else {
                    try self.writeIndent(indent + 1);
                    try self.wFmt("break :blk_{d} ", .{hid});
                    try self.emitCoercedExpr(body_node, ety, indent + 1);
                    try self.w(";\n");
                }
            } else {
                try self.emitStmt(body_node, indent + 1, null);
                try self.writeIndent(indent + 1);
                try self.wFmt("break :blk_{d};\n", .{hid});
            }
        }

        try self.writeIndent(indent);
        try self.w("}");
    }

    fn collectCapturedLocals(self: *Emitter, node: *const Node, out: *std.ArrayList(Binding)) !void {
        switch (node.kind) {
            .ident => |s| {
                if (self.lookupLocal(s)) |b| {
                    for (out.items) |existing| {
                        if (std.mem.eql(u8, existing.zig_name, b.zig_name)) return;
                    }
                    try out.append(self.alloc, b);
                }
            },
            .list => |items| {
                for (items) |it| try self.collectCapturedLocals(it, out);
            },
            .vec => |items| {
                for (items) |it| try self.collectCapturedLocals(it, out);
            },
            else => {},
        }
    }

    fn emitCmp(self: *Emitter, fn_name: []const u8, lhs: *const Node, rhs: *const Node, indent: usize) !void {
        const op_ty = self.inferType(lhs) orelse self.inferType(rhs);
        try self.w(fn_name);
        try self.w("(");
        try self.emitExpr(lhs, op_ty, indent);
        try self.w(", ");
        try self.emitExpr(rhs, op_ty, indent);
        try self.w(")");
    }

    fn emitCall(self: *Emitter, items: []const *Node, indent: usize) !void {
        const sym = try expectSym(items[1]);
        const sig = self.funcs.get(sym);
        if (self.abort_funcs.contains(sym)) {
            try self.w("try ");
        }
        try self.writeSym(sym);
        try self.w("(");
        for (items[2..], 0..) |arg, idx| {
            if (idx > 0) try self.w(", ");
            const pty: ?*const Node = if (sig) |s| (if (idx < s.params.len) s.params[idx].ty else null) else null;
            try self.emitCoercedExpr(arg, pty, indent);
        }
        try self.w(")");
    }

    fn emitFieldAccess(self: *Emitter, agg: *const Node, agg_ty: ?*const Node, spec: *const Node, indent: usize) !void {
        if (agg_ty) |aty| {
            const resolved = self.resolveType(aty);
            if (resolved.isIdent("str") or resolved.isIdent("bytes")) {
                const idx = try parseFieldIdx(spec);
                try self.w("(");
                try self.emitExpr(agg, null, indent);
                if (idx == 1) {
                    try self.w(").len");
                } else if (idx == 2) {
                    try self.w(").cap");
                } else {
                    try self.w(").ptr");
                }
                return;
            }
            if (resolved.asList()) |titems| {
                if (titems.len >= 2 and titems[0].isIdent("slice")) {
                    const idx = try parseFieldIdx(spec);
                    try self.w("(");
                    try self.emitExpr(agg, null, indent);
                    if (idx == 1) {
                        try self.w(").len");
                    } else if (idx == 2) {
                        try self.w(").cap");
                    } else {
                        try self.w(").ptr");
                    }
                    return;
                }
            }
        }
        const finfo = try self.resolveFieldSpec(agg_ty, spec);
        try self.w("(");
        try self.emitExpr(agg, null, indent);
        try self.w(").");
        try self.writeFieldName(finfo.name);
    }

    fn emitVarPath(self: *Emitter, sym: []const u8, start_ty: ?*const Node, steps: []const *Node, indent: usize) !?*const Node {
        try self.writeSym(sym);
        return try self.emitPathSteps(start_ty, steps, indent);
    }

    fn emitExprPath(self: *Emitter, base: *const Node, start_ty: ?*const Node, steps: []const *Node, indent: usize) !?*const Node {
        try self.w("(");
        try self.emitExpr(base, null, indent);
        try self.w(")");
        return try self.emitPathSteps(start_ty, steps, indent);
    }

    fn emitPathSteps(self: *Emitter, start_ty: ?*const Node, steps: []const *Node, indent: usize) !?*const Node {
        var cur_ty = start_ty;
        for (steps) |step| {
            // Unwrap pointer for indexing/field access
            if (cur_ty) |ct| {
                const r = self.resolveType(ct);
                if (r.asList()) |l| {
                    if (l.len >= 2 and l[0].isIdent("ptr")) {
                        // For [idx] on *array, Zig needs .*; for .Field on *struct, Zig auto-derefs (or .* also works).
                        try self.w(".*");
                        cur_ty = l[1];
                    }
                }
            }
            switch (step.kind) {
                .field => |s| {
                    const fname = s[1..];
                    try self.w(".");
                    try self.writeFieldName(fname);
                    cur_ty = self.lookupStructFieldType(cur_ty, fname);
                },
                .int => {
                    const finfo = try self.resolveFieldSpec(cur_ty, step);
                    try self.w(".");
                    try self.writeFieldName(finfo.name);
                    cur_ty = finfo.ty;
                },
                .vec => |vitems| {
                    if (vitems.len != 1) return error.ExpectedSingleIndex;
                    // Check if cur_ty is a struct (constant field index via [const_var]!)
                    if (cur_ty) |ct| {
                        const r = self.resolveType(ct);
                        if (r.asList()) |l| {
                            if (l.len > 0 and l[0].isIdent("struct")) {
                                const fidx = self.tryEvalConstLocal(vitems[0]) orelse return error.ExpectedConstStructFieldIdx;
                                const finfo = try self.structFieldAt(l, fidx);
                                try self.w(".");
                                try self.writeFieldName(finfo.name);
                                cur_ty = finfo.ty;
                                continue;
                            }
                        }
                    }
                    // Check if cur_ty is slice or str/bytes -> .ptr.?[idx]
                    var is_slice = false;
                    var elem_ty: ?*const Node = null;
                    if (cur_ty) |ct| {
                        const r = self.resolveType(ct);
                        if (r.isIdent("str") or r.isIdent("bytes")) {
                            is_slice = true;
                        } else if (r.asList()) |l| {
                            if (l.len >= 2 and l[0].isIdent("slice")) {
                                is_slice = true;
                                elem_ty = l[1];
                            } else if (l.len >= 2 and l[0].isIdent("array")) {
                                elem_ty = l[1];
                            }
                        }
                    }
                    if (is_slice) {
                        try self.w(".ptr.?[fmsConvertWrap(usize, ");
                    } else {
                        try self.w("[fmsConvertWrap(usize, ");
                    }
                    try self.emitExpr(vitems[0], &USIZE_NODE, indent);
                    try self.w(")]");
                    cur_ty = elem_ty;
                },
                else => return error.UnsupportedPathStep,
            }
        }
        return cur_ty;
    }

    fn emitBuildMain(self: *Emitter) !void {
        const sig = self.funcs.get("@main") orelse return error.MissingMainFunc;
        const is_abort = self.abort_funcs.contains("@main");
        try self.w("\npub fn main() u8 {\n");
        if (sig.ret != null) {
            try self.w("    const r = S_main()");
            if (is_abort) try self.w(" catch return 1");
            try self.w(";\n    return fmsConvertWrap(u8, r);\n");
        } else {
            try self.w("    S_main()");
            if (is_abort) try self.w(" catch return 1");
            try self.w(";\n    return 0;\n");
        }
        try self.w("}\n");
    }

    fn emitTestMain(self: *Emitter) !void {
        try self.w(
            \\
            \\pub fn main(init: std.process.Init) u8 {
            \\    const stdout = std.Io.File.stdout();
            \\    var failed: usize = 0;
            \\
        );
        for (self.test_funcs.items) |sym| {
            const display = sym[1..]; // strip '@'
            try self.w("    {\n");
            try self.w("        fmsResetArena();\n");
            try self.w("        const r = ");
            try self.writeSym(sym);
            try self.w("();\n");
            try self.w("        if (r == 0) {\n");
            try self.wFmt("            stdout.writeStreamingAll(init.io, \"--- PASS: {s}\\n\") catch {{}};\n", .{display});
            try self.w("        } else {\n");
            try self.w("            var buf: [256]u8 = undefined;\n");
            try self.wFmt("            const msg = std.fmt.bufPrint(&buf, \"--- FAIL: {s} (code {{d}})\\n\", .{{r}}) catch \"--- FAIL\\n\";\n", .{display});
            try self.w("            stdout.writeStreamingAll(init.io, msg) catch {};\n");
            try self.w("            failed += 1;\n");
            try self.w("        }\n");
            try self.w("    }\n");
        }
        try self.w(
            \\    return if (failed == 0) 0 else 1;
            \\}
            \\
        );
    }

    // ---- Type & symbol helpers ----

    fn resolveType(self: *Emitter, ty: *const Node) *const Node {
        var cur = ty;
        var depth: usize = 0;
        while (depth < 16) : (depth += 1) {
            switch (cur.kind) {
                .sym => |s| {
                    if (self.types.get(s)) |next| {
                        cur = next;
                        continue;
                    }
                    return cur;
                },
                .list => |items| {
                    if (items.len >= 2 and items[0].isIdent("refine")) {
                        cur = items[1];
                        continue;
                    }
                    return cur;
                },
                else => return cur,
            }
        }
        return cur;
    }

    fn isNumericType(self: *Emitter, ty: *const Node) bool {
        const r = self.resolveType(ty);
        return switch (r.kind) {
            .ident => |s| std.mem.eql(u8, s, "u8") or std.mem.eql(u8, s, "u16") or
                std.mem.eql(u8, s, "u32") or std.mem.eql(u8, s, "u64") or std.mem.eql(u8, s, "usize") or
                std.mem.eql(u8, s, "i8") or std.mem.eql(u8, s, "i16") or
                std.mem.eql(u8, s, "i32") or std.mem.eql(u8, s, "i64") or std.mem.eql(u8, s, "isize") or
                std.mem.eql(u8, s, "f32") or std.mem.eql(u8, s, "f64"),
            else => false,
        };
    }

    fn unwrapPtrType(self: *Emitter, ty: ?*const Node) ?*const Node {
        const t = ty orelse return null;
        const r = self.resolveType(t);
        const items = r.asList() orelse return null;
        if (items.len >= 2 and items[0].isIdent("ptr")) return items[1];
        return null;
    }

    fn unwrapSliceElemType(self: *Emitter, ty: ?*const Node) ?*const Node {
        const t = ty orelse return null;
        const r = self.resolveType(t);
        if (r.isIdent("bytes")) return &U8_NODE;
        const items = r.asList() orelse return null;
        if (items.len >= 2 and items[0].isIdent("slice")) return items[1];
        return null;
    }

    fn needsStructuralCoerce(self: *Emitter, ty: ?*const Node) bool {
        const t = ty orelse return false;
        const r = self.resolveType(t);
        const items = r.asList() orelse return false;
        if (items.len == 0) return false;
        return items[0].isIdent("ptr") or items[0].isIdent("struct");
    }

    fn tryEvalConstLocal(self: *Emitter, node: *const Node) ?usize {
        switch (node.kind) {
            .int => |s| return std.fmt.parseInt(usize, s, 0) catch null,
            .sym => return self.evalConstUsize(node) catch null,
            .ident => |s| {
                if (self.lookupLocal(s)) |b| return b.const_usize;
                return null;
            },
            .list => |items| {
                if (items.len == 2 and items[0].isIdent("const")) {
                    return self.tryEvalConstLocal(items[1]);
                }
                return null;
            },
            else => return null,
        }
    }

    fn emitCoercedExpr(self: *Emitter, expr: *const Node, expected_ty: ?*const Node, indent: usize) !void {
        if (self.needsStructuralCoerce(expected_ty) and !isDirectTypedExpr(expr)) {
            const ety = expected_ty.?;
            try self.w("fmsCoerce(");
            try self.emitType(ety);
            try self.w(", ");
            try self.emitExpr(expr, ety, indent);
            try self.w(")");
        } else {
            try self.emitExpr(expr, expected_ty, indent);
        }
    }

    fn unwrapArrayElemType(self: *Emitter, ty: ?*const Node) ?*const Node {
        const t = ty orelse return null;
        const r = self.resolveType(t);
        const items = r.asList() orelse return null;
        if (items.len >= 2 and items[0].isIdent("array")) return items[1];
        return null;
    }

    const FieldInfo = struct {
        name: []const u8,
        ty: ?*const Node,
    };

    fn structFieldAt(self: *Emitter, struct_items: []const *Node, idx: usize) !FieldInfo {
        if (idx + 1 >= struct_items.len) return error.FieldIndexOutOfBounds;
        const fnode = struct_items[idx + 1];
        if (fnode.asVec()) |pair| {
            const fname = switch (pair[0].kind) {
                .ident => |s| s,
                else => return error.ExpectedFieldName,
            };
            return .{ .name = fname, .ty = pair[1] };
        }
        const fname = try std.fmt.allocPrint(self.alloc, "f{d}", .{idx});
        return .{ .name = fname, .ty = fnode };
    }

    fn lookupStructFieldType(self: *Emitter, agg_ty: ?*const Node, fname: []const u8) ?*const Node {
        const t = agg_ty orelse return null;
        const r = self.resolveType(t);
        const items = r.asList() orelse return null;
        if (items.len == 0 or !items[0].isIdent("struct")) return null;
        for (items[1..]) |fnode| {
            if (fnode.asVec()) |pair| {
                if (pair[0].isIdent(fname)) return pair[1];
            }
        }
        return null;
    }

    fn resolveFieldSpec(self: *Emitter, agg_ty: ?*const Node, spec: *const Node) !FieldInfo {
        switch (spec.kind) {
            .field => |s| {
                const fname = s[1..];
                return .{ .name = fname, .ty = self.lookupStructFieldType(agg_ty, fname) };
            },
            .int => |s| {
                const idx = try std.fmt.parseInt(usize, s, 10);
                if (agg_ty) |aty| {
                    const r = self.resolveType(aty);
                    if (r.asList()) |items| {
                        if (items.len > 0 and items[0].isIdent("struct")) {
                            return try self.structFieldAt(items, idx);
                        }
                    }
                }
                const fname = try std.fmt.allocPrint(self.alloc, "f{d}", .{idx});
                return .{ .name = fname, .ty = null };
            },
            else => return error.ExpectedFieldSpec,
        }
    }

    fn inferType(self: *Emitter, node: *const Node) ?*const Node {
        switch (node.kind) {
            .ident => |s| {
                if (self.lookupLocal(s)) |b| return b.ty;
                return null;
            },
            .sym => |s| return self.globals.get(s),
            .list => |items| {
                if (items.len == 0) return null;
                if (items[0].isIdent("call")) {
                    const sym = switch (items[1].kind) {
                        .sym => |s| s,
                        else => return null,
                    };
                    if (self.funcs.get(sym)) |sig| return sig.ret;
                } else if (items[0].isIdent("perform")) {
                    const sym = switch (items[1].kind) {
                        .sym => |s| s,
                        else => return null,
                    };
                    if (self.effect_ops.get(sym)) |eop| return eop.ret;
                } else if (items[0].isIdent("len")) {
                    return &USIZE_NODE;
                } else if (items[0].isIdent("field")) {
                    const aty = self.inferType(items[1]) orelse return null;
                    const fi = self.resolveFieldSpec(aty, items[2]) catch return null;
                    return fi.ty;
                } else if (items[0].isIdent("elem")) {
                    const aty = self.inferType(items[1]) orelse return null;
                    return self.unwrapArrayElemType(aty);
                } else if (items[0].isIdent("load")) {
                    return self.inferPointeeType(items[1]);
                } else if (items[0].isIdent("var_get")) {
                    const sym = switch (items[1].kind) {
                        .sym => |s| s,
                        else => return null,
                    };
                    var cur = self.globals.get(sym);
                    for (items[2..]) |step| {
                        cur = self.stepType(cur, step);
                    }
                    return cur;
                } else if (items[0].isIdent("addr")) {
                    // Would need to synthesize (ptr T), rarely needed for nested addr
                    return null;
                }
                return null;
            },
            else => return null,
        }
    }

    fn inferPointeeType(self: *Emitter, ptr_expr: *const Node) ?*const Node {
        if (ptr_expr.asList()) |items| {
            if (items.len >= 2 and items[0].isIdent("addr")) {
                var cur = self.inferType(items[1]);
                for (items[2..]) |step| {
                    cur = self.stepType(cur, step);
                }
                return cur;
            }
            if (items.len >= 2 and items[0].isIdent("var_addr")) {
                const sym = switch (items[1].kind) {
                    .sym => |s| s,
                    else => return null,
                };
                var cur = self.globals.get(sym);
                for (items[2..]) |step| {
                    cur = self.stepType(cur, step);
                }
                return cur;
            }
        }
        return self.unwrapPtrType(self.inferType(ptr_expr));
    }

    fn stepType(self: *Emitter, cur_ty: ?*const Node, step: *const Node) ?*const Node {
        var ct = cur_ty orelse return null;
        const r0 = self.resolveType(ct);
        if (r0.asList()) |l| {
            if (l.len >= 2 and l[0].isIdent("ptr")) {
                ct = l[1];
            }
        }
        switch (step.kind) {
            .field => |s| return self.lookupStructFieldType(ct, s[1..]),
            .vec => {
                const r = self.resolveType(ct);
                if (r.asList()) |l| {
                    if (l.len >= 2 and (l[0].isIdent("slice") or l[0].isIdent("array"))) return l[1];
                }
                return null;
            },
            else => return null,
        }
    }

    fn lookupLocal(self: *Emitter, name: []const u8) ?Binding {
        var i = self.env.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.env.items[i].fms_name, name)) {
                return self.env.items[i];
            }
        }
        return null;
    }

    fn freshId(self: *Emitter) u32 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    fn freshLocal(self: *Emitter, name: []const u8) ![]const u8 {
        const id = self.freshId();
        var buf: std.ArrayList(u8) = .empty;
        try buf.appendSlice(self.alloc, "v_");
        for (name) |c| {
            if (std.ascii.isAlphanumeric(c) or c == '_') {
                try buf.append(self.alloc, c);
            } else {
                try buf.append(self.alloc, '_');
            }
        }
        try buf.print(self.alloc, "_{d}", .{id});
        return try buf.toOwnedSlice(self.alloc);
    }

    fn writeSym(self: *Emitter, sym: []const u8) !void {
        try self.w("S_");
        try self.writeSymRaw(sym);
    }

    fn writeSymRaw(self: *Emitter, sym: []const u8) !void {
        const s = if (sym.len > 0 and sym[0] == '@') sym[1..] else sym;
        for (s) |c| {
            if (c == '.') {
                try self.w("__");
            } else if (std.ascii.isAlphanumeric(c) or c == '_') {
                try self.out.append(self.alloc, c);
            } else {
                try self.out.append(self.alloc, '_');
            }
        }
    }

    fn writeFieldName(self: *Emitter, name: []const u8) !void {
        if (isZigKeyword(name)) {
            try self.w("@\"");
            try self.w(name);
            try self.w("\"");
        } else {
            try self.w(name);
        }
    }

    fn emitZigString(self: *Emitter, raw: []const u8) !void {
        const bytes = try lexer.unescapeString(self.alloc, raw);
        try self.w("\"");
        for (bytes) |b| {
            if (b >= 0x20 and b <= 0x7e and b != '"' and b != '\\') {
                try self.out.append(self.alloc, b);
            } else {
                try self.wFmt("\\x{x:0>2}", .{b});
            }
        }
        try self.w("\"");
    }

    fn writeIndent(self: *Emitter, indent: usize) !void {
        var i: usize = 0;
        while (i < indent) : (i += 1) {
            try self.w("    ");
        }
    }

    fn w(self: *Emitter, s: []const u8) !void {
        try self.out.appendSlice(self.alloc, s);
    }

    fn wFmt(self: *Emitter, comptime fmt: []const u8, args: anytype) !void {
        try self.out.print(self.alloc, fmt, args);
    }
};

fn extractRefinePred(ty: *const Node) ?*const Node {
    const items = ty.asList() orelse return null;
    if (items.len >= 3 and items[0].isIdent("refine")) return items[2];
    return null;
}

fn sliceContainsStr(list: []const []const u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn isStmtForm(node: *const Node) bool {
    const items = node.asList() orelse return false;
    if (items.len == 0) return false;
    return items[0].isIdent("let") or items[0].isIdent("ret") or items[0].isIdent("yield") or
        items[0].isIdent("store") or items[0].isIdent("var_set") or items[0].isIdent("break") or
        items[0].isIdent("next") or items[0].isIdent("resume") or items[0].isIdent("do");
}

/// Static one-shot linearity check: returns the maximum number of times `k_name`
/// may be resumed along any execution path in `nodes`.
fn checkOneShotSeq(nodes: []const *Node, k_name: []const u8) !usize {
    var total: usize = 0;
    for (nodes) |n| {
        total += try checkOneShotNode(n, k_name);
    }
    return total;
}

fn checkOneShotNode(node: *const Node, k_name: []const u8) anyerror!usize {
    switch (node.kind) {
        .list => |items| {
            if (items.len == 0) return 0;
            if (items[0].isIdent("resume")) {
                var c: usize = 0;
                if (items.len >= 2 and items[1].isIdent(k_name)) {
                    c = 1;
                }
                for (items[2..]) |arg| {
                    c += try checkOneShotNode(arg, k_name);
                }
                return c;
            }
            if (items[0].isIdent("if") and items.len >= 3) {
                const cond_c = try checkOneShotNode(items[1], k_name);
                const then_c = try checkOneShotNode(items[2], k_name);
                const else_c = if (items.len >= 4) try checkOneShotNode(items[3], k_name) else 0;
                return cond_c + @max(then_c, else_c);
            }
            if (items[0].isIdent("do")) {
                return try checkOneShotSeq(items[1..], k_name);
            }
            if (items[0].isIdent("loop") and items.len >= 2) {
                var c = try checkOneShotNode(items[1], k_name);
                const body_c = try checkOneShotSeq(items[2..], k_name);
                if (body_c > 0) {
                    // Resuming k inside a loop could execute multiple times; conservatively reject.
                    c += 2;
                }
                return c;
            }
            return try checkOneShotSeq(items[1..], k_name);
        },
        .vec => |items| return try checkOneShotSeq(items, k_name),
        else => return 0,
    }
}

fn isDirectTypedExpr(node: *const Node) bool {
    const items = node.asList() orelse return false;
    if (items.len == 0) return false;
    return items[0].isIdent("make") or items[0].isIdent("zero") or items[0].isIdent("new");
}

fn containsDirectVoidYield(node: *const Node) bool {
    const items = node.asList() orelse return false;
    if (items.len == 0) return false;
    if (items[0].isIdent("yield") and items.len == 1) return true;
    if (items[0].isIdent("do")) {
        for (items[1..]) |stmt| {
            if (containsDirectVoidYield(stmt)) return true;
        }
    }
    return false;
}

fn expectSym(n: *const Node) ![]const u8 {
    return switch (n.kind) {
        .sym => |s| s,
        else => error.ExpectedSymbol,
    };
}

fn parseFieldIdx(n: *const Node) !usize {
    return switch (n.kind) {
        .int => |s| try std.fmt.parseInt(usize, s, 10),
        else => error.ExpectedFieldIndex,
    };
}

fn isZigKeyword(s: []const u8) bool {
    const kws = [_][]const u8{
        "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async", "await",
        "break", "callconv", "catch", "comptime", "const", "continue", "defer", "else", "enum",
        "errdefer", "error", "export", "extern", "false", "fn", "for", "if", "inline", "linksection",
        "noalias", "noinline", "nosuspend", "null", "opaque", "or", "orelse", "packed", "pub",
        "resume", "return", "struct", "suspend", "switch", "test", "threadlocal", "true", "try",
        "type", "undefined", "union", "unreachable", "usingnamespace", "var", "volatile", "while",
    };
    for (kws) |kw| {
        if (std.mem.eql(u8, s, kw)) return true;
    }
    return false;
}
