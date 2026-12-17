pub const PRELUDE: []const u8 =
    \\const std = @import("std");
    \\
    \\var fms_arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    \\
    \\fn fmsResetArena() void {
    \\    _ = fms_arena.reset(.free_all);
    \\}
    \\
    \\fn fmsNew(comptime T: type) *T {
    \\    const p = fms_arena.allocator().create(T) catch @panic("fmsNew: out of memory");
    \\    @memset(std.mem.asBytes(p), 0);
    \\    return p;
    \\}
    \\
    \\pub fn FmsSlice(comptime T: type) type {
    \\    return extern struct {
    \\        ptr: ?[*]T = null,
    \\        len: usize = 0,
    \\        cap: usize = 0,
    \\    };
    \\}
    \\
    \\pub const FmsStr = extern struct {
    \\    ptr: ?[*]const u8 = null,
    \\    len: usize = 0,
    \\};
    \\
    \\fn fmsStr(lit: []const u8) FmsStr {
    \\    return .{ .ptr = lit.ptr, .len = lit.len };
    \\}
    \\
    \\fn fmsBytesOf(s: FmsStr) FmsSlice(u8) {
    \\    if (s.len == 0) return .{ .ptr = null, .len = 0, .cap = 0 };
    \\    return .{ .ptr = @constCast(s.ptr.?), .len = s.len, .cap = s.len };
    \\}
    \\
    \\fn fmsStrOf(s: FmsSlice(u8)) FmsStr {
    \\    if (s.len == 0) return .{ .ptr = null, .len = 0 };
    \\    return .{ .ptr = s.ptr.?, .len = s.len };
    \\}
    \\
    \\fn fmsNewSlice(comptime T: type, len_in: anytype, cap_in: anytype) FmsSlice(T) {
    \\    const len: usize = fmsConvertWrap(usize, len_in);
    \\    const cap_req: usize = fmsConvertWrap(usize, cap_in);
    \\    const c = @max(len, cap_req);
    \\    if (c == 0) return .{ .ptr = null, .len = 0, .cap = 0 };
    \\    const mem = fms_arena.allocator().alloc(T, c) catch @panic("fmsNewSlice: out of memory");
    \\    @memset(std.mem.sliceAsBytes(mem), 0);
    \\    return .{ .ptr = mem.ptr, .len = len, .cap = c };
    \\}
    \\
    \\fn fmsSlice(comptime T: type, s: anytype, lo_in: anytype, hi_in: anytype, cap_in: anytype) FmsSlice(T) {
    \\    const lo: usize = fmsConvertWrap(usize, lo_in);
    \\    const hi: usize = fmsConvertWrap(usize, hi_in);
    \\    const cap: usize = fmsConvertWrap(usize, cap_in);
    \\    const S = @TypeOf(s);
    \\    if (S == FmsSlice(T)) {
    \\        const p = s.ptr orelse return .{ .ptr = null, .len = 0, .cap = 0 };
    \\        return .{ .ptr = p + lo, .len = hi - lo, .cap = cap - lo };
    \\    }
    \\    const p: [*]T = @ptrCast(s);
    \\    return .{ .ptr = p + lo, .len = hi - lo, .cap = cap - lo };
    \\}
    \\
    \\fn fmsSliceStr(s: FmsStr, lo_in: anytype, hi_in: anytype) FmsStr {
    \\    const lo: usize = fmsConvertWrap(usize, lo_in);
    \\    const hi: usize = fmsConvertWrap(usize, hi_in);
    \\    const p = s.ptr orelse return .{ .ptr = null, .len = 0 };
    \\    return .{ .ptr = p + lo, .len = hi - lo };
    \\}
    \\
    \\fn fmsStore(ptr: anytype, val: anytype) void {
    \\    const Elem = @typeInfo(@TypeOf(ptr)).pointer.child;
    \\    ptr.* = fmsCoerce(Elem, val);
    \\}
    \\
    \\fn fmsCoerce(comptime Dst: type, val: anytype) Dst {
    \\    const Src = @TypeOf(val);
    \\    if (Src == Dst) return val;
    \\    if (@typeInfo(Dst) == .pointer and @typeInfo(Src) == .pointer) {
    \\        return @ptrCast(@alignCast(val));
    \\    }
    \\    if (@typeInfo(Dst) == .@"struct" and @typeInfo(Src) == .@"struct") {
    \\        var out: Dst = undefined;
    \\        const di = @typeInfo(Dst).@"struct";
    \\        const si = @typeInfo(Src).@"struct";
    \\        inline for (di.field_names, di.field_types, si.field_names) |dname, dty, sname| {
    \\            @field(out, dname) = fmsCoerce(dty, @field(val, sname));
    \\        }
    \\        return out;
    \\    }
    \\    return val;
    \\}
    \\
    \\fn fmsCopy(comptime T: type, dst: FmsSlice(T), src: anytype) usize {
    \\    const n = @min(dst.len, src.len);
    \\    if (n > 0) {
    \\        const dp = dst.ptr.?;
    \\        const sp = src.ptr.?;
    \\        std.mem.copyForwards(T, dp[0..n], sp[0..n]);
    \\    }
    \\    return n;
    \\}
    \\
    \\fn fmsConvertWrap(comptime Dst: type, val: anytype) Dst {
    \\    const Src = @TypeOf(val);
    \\    if (Src == Dst) return val;
    \\    if (Src == comptime_int) {
    \\        const Udst = @Int(.unsigned, @bitSizeOf(Dst));
    \\        return @bitCast(@as(Udst, @truncate(@as(u128, @bitCast(@as(i128, val))))));
    \\    }
    \\    const src_bits = @bitSizeOf(Src);
    \\    const dst_bits = @bitSizeOf(Dst);
    \\    if (dst_bits == src_bits) return @bitCast(val);
    \\    if (dst_bits < src_bits) {
    \\        const Usrc = @Int(.unsigned, src_bits);
    \\        const Udst = @Int(.unsigned, dst_bits);
    \\        const uval: Usrc = @bitCast(val);
    \\        const trunc: Udst = @truncate(uval);
    \\        return @bitCast(trunc);
    \\    }
    \\    if (@typeInfo(Src).int.signedness == .signed) {
    \\        const Idst = @Int(.signed, dst_bits);
    \\        const ext: Idst = @intCast(val);
    \\        return @bitCast(ext);
    \\    } else {
    \\        const Udst = @Int(.unsigned, dst_bits);
    \\        const ext: Udst = @intCast(val);
    \\        return @bitCast(ext);
    \\    }
    \\}
    \\
    \\fn fmsShl(a: anytype, b: anytype) @TypeOf(a) {
    \\    const T = @TypeOf(a);
    \\    const bits = @bitSizeOf(T);
    \\    const shift = fmsConvertWrap(usize, b);
    \\    if (shift >= bits) return 0;
    \\    const U = @Int(.unsigned, bits);
    \\    const ua: U = @bitCast(a);
    \\    return @bitCast(ua << @intCast(shift));
    \\}
    \\
    \\fn fmsShr(a: anytype, b: anytype) @TypeOf(a) {
    \\    const T = @TypeOf(a);
    \\    const bits = @bitSizeOf(T);
    \\    const shift = fmsConvertWrap(usize, b);
    \\    if (shift >= bits) {
    \\        if (@typeInfo(T).int.signedness == .signed) return if (a < 0) -1 else 0;
    \\        return 0;
    \\    }
    \\    return a >> @intCast(shift);
    \\}
    \\
    \\fn fmsDiv(a: anytype, b: anytype) @TypeOf(a) {
    \\    const T = @TypeOf(a);
    \\    const vb: T = b;
    \\    return @divTrunc(a, vb);
    \\}
    \\
    \\fn fmsRem(a: anytype, b: anytype) @TypeOf(a) {
    \\    const T = @TypeOf(a);
    \\    const vb: T = b;
    \\    return @rem(a, vb);
    \\}
    \\
    \\fn fmsFconvert(comptime Dst: type, val: anytype) Dst {
    \\    const src_ti = @typeInfo(@TypeOf(val));
    \\    const dst_ti = @typeInfo(Dst);
    \\    if (src_ti == .float and dst_ti == .int) return @intFromFloat(val);
    \\    if (src_ti == .int and dst_ti == .float) return @floatFromInt(val);
    \\    if (src_ti == .float and dst_ti == .float) return @floatCast(val);
    \\    return fmsConvertWrap(Dst, val);
    \\}
    \\
    \\fn fmsReinterpret(comptime Dst: type, val: anytype) Dst {
    \\    return @bitCast(val);
    \\}
    \\
    \\fn fmsZero(comptime T: type) T {
    \\    return std.mem.zeroes(T);
    \\}
    \\
    \\fn fmsFloatBits(comptime T: type, bits: anytype) T {
    \\    if (T == f64) return @bitCast(@as(u64, bits));
    \\    if (T == f32) return @bitCast(@as(u32, bits));
    \\    @compileError("fmsFloatBits expects f32 or f64");
    \\}
    \\
    \\fn fmsCmpUlt(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a < b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const U = @Int(.unsigned, @bitSizeOf(T));
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return @as(U, @bitCast(va)) < @as(U, @bitCast(vb));
    \\}
    \\
    \\fn fmsCmpUle(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a <= b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const U = @Int(.unsigned, @bitSizeOf(T));
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return @as(U, @bitCast(va)) <= @as(U, @bitCast(vb));
    \\}
    \\
    \\fn fmsCmpSlt(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a < b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const I = @Int(.signed, @bitSizeOf(T));
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return @as(I, @bitCast(va)) < @as(I, @bitCast(vb));
    \\}
    \\
    \\fn fmsCmpSle(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a <= b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const I = @Int(.signed, @bitSizeOf(T));
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return @as(I, @bitCast(va)) <= @as(I, @bitCast(vb));
    \\}
    \\
    \\fn fmsElem(c: anytype, idx_in: anytype) if (@typeInfo(@TypeOf(c)) == .array) @typeInfo(@TypeOf(c)).array.child else if (@TypeOf(c) == FmsStr) u8 else @typeInfo(@TypeOf(c.ptr.?)).pointer.child {
    \\    const idx = fmsConvertWrap(usize, idx_in);
    \\    if (@typeInfo(@TypeOf(c)) == .array) return c[idx];
    \\    return c.ptr.?[idx];
    \\}
    \\
    \\const FmsAbort = error{EffectAbort};
    \\
    \\fn fmsLinuxWrite(fd: u8, msg: FmsStr) usize {
    \\    if (msg.len == 0) return 0;
    \\    const p = msg.ptr orelse return 0;
    \\    const rc = std.os.linux.write(@intCast(fd), p, msg.len);
    \\    if (@as(isize, @bitCast(rc)) < 0) return 0;
    \\    return rc;
    \\}
    \\
    \\fn fmsLinuxRead(fd: u8, buf: FmsSlice(u8)) usize {
    \\    if (buf.len == 0) return 0;
    \\    const p = buf.ptr orelse return 0;
    \\    const rc = std.os.linux.read(@intCast(fd), p, buf.len);
    \\    if (@as(isize, @bitCast(rc)) < 0) return 0;
    \\    return rc;
    \\}
    \\
    \\fn fmsCmpEq(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == FmsStr and Tb == FmsStr) {
    \\        if (a.len != b.len) return false;
    \\        if (a.len == 0) return true;
    \\        return std.mem.eql(u8, a.ptr.?[0..a.len], b.ptr.?[0..b.len]);
    \\    }
    \\    if (Ta == comptime_int and Tb == comptime_int) return a == b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return va == vb;
    \\}
    \\
    \\fn fmsCmpNe(a: anytype, b: anytype) bool {
    \\    return !fmsCmpEq(a, b);
    \\}
    \\
    \\fn fmsCmpLt(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a < b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return va < vb;
    \\}
    \\
    \\fn fmsCmpLe(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a <= b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return va <= vb;
    \\}
    \\
    \\fn fmsCmpGt(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a > b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return va > vb;
    \\}
    \\
    \\fn fmsCmpGe(a: anytype, b: anytype) bool {
    \\    const Ta = @TypeOf(a);
    \\    const Tb = @TypeOf(b);
    \\    if (Ta == comptime_int and Tb == comptime_int) return a >= b;
    \\    const T = if (Ta == comptime_int) Tb else Ta;
    \\    const va: T = a;
    \\    const vb: T = b;
    \\    return va >= vb;
    \\}
    \\
;
