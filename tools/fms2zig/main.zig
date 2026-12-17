const std = @import("std");
const sexpr = @import("sexpr.zig");
const emit = @import("emit.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var args_it = try init.minimal.args.iterateAllocator(gpa);
    defer args_it.deinit();

    _ = args_it.next(); // program name
    const subcmd = args_it.next() orelse {
        usage();
        return error.InvalidArgs;
    };

    const mode: emit.Mode = if (std.mem.eql(u8, subcmd, "emit"))
        .emit
    else if (std.mem.eql(u8, subcmd, "test"))
        .@"test"
    else if (std.mem.eql(u8, subcmd, "build"))
        .build
    else {
        usage();
        return error.InvalidArgs;
    };

    var inputs: std.ArrayList([]const u8) = .empty;
    defer inputs.deinit(gpa);
    var out_path: ?[]const u8 = null;

    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "-o")) {
            out_path = args_it.next() orelse {
                usage();
                return error.InvalidArgs;
            };
        } else {
            try inputs.append(gpa, arg);
        }
    }

    if (inputs.items.len == 0) {
        usage();
        return error.InvalidArgs;
    }

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var all_forms: std.ArrayList(*sexpr.Node) = .empty;
    const cwd = std.Io.Dir.cwd();

    for (inputs.items) |path| {
        const src = cwd.readFileAlloc(io, path, a, .limited(64 * 1024 * 1024)) catch |err| {
            std.debug.print("fms2zig: cannot read '{s}': {}\n", .{ path, err });
            return err;
        };
        var parser = sexpr.Parser.init(a, src);
        const forms = parser.parseAll() catch |err| {
            std.debug.print("fms2zig: parse error in '{s}' at line {d}: {}\n", .{ path, parser.lex.line, err });
            return err;
        };
        try all_forms.appendSlice(a, forms);
    }

    var emitter = emit.Emitter.init(a);
    const zig_src = try emitter.emitProgram(all_forms.items, mode);

    if (out_path) |p| {
        try cwd.writeFile(io, .{ .sub_path = p, .data = zig_src });
    } else {
        try std.Io.File.stdout().writeStreamingAll(io, zig_src);
    }
}

fn usage() void {
    std.debug.print("Usage: fms2zig <emit|test|build> <in1.fms> [in2.fms ...] [-o <out.zig>]\n", .{});
}
