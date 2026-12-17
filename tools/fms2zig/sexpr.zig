const std = @import("std");
const lexer = @import("lexer.zig");

pub const Node = struct {
    kind: Kind,
    line: u32,

    pub const Kind = union(enum) {
        list: []const *Node,
        vec: []const *Node,
        map: []const *Node, // alternating key, val
        sym: []const u8, // includes leading '@'
        kw: []const u8, // includes leading ':'
        field: []const u8, // includes leading '.'
        int: []const u8,
        ident: []const u8,
        str: []const u8, // raw token including quotes
    };

    pub fn isIdent(self: *const Node, name: []const u8) bool {
        return switch (self.kind) {
            .ident => |s| std.mem.eql(u8, s, name),
            else => false,
        };
    }

    pub fn asList(self: *const Node) ?[]const *Node {
        return switch (self.kind) {
            .list => |items| items,
            else => null,
        };
    }

    pub fn asVec(self: *const Node) ?[]const *Node {
        return switch (self.kind) {
            .vec => |items| items,
            else => null,
        };
    }

    pub fn asMap(self: *const Node) ?[]const *Node {
        return switch (self.kind) {
            .map => |items| items,
            else => null,
        };
    }
};

pub const Parser = struct {
    alloc: std.mem.Allocator,
    lex: lexer.Lexer,
    peek_tok: ?lexer.Token = null,

    pub fn init(alloc: std.mem.Allocator, src: []const u8) Parser {
        return .{
            .alloc = alloc,
            .lex = lexer.Lexer.init(src),
        };
    }

    fn peek(self: *Parser) !lexer.Token {
        if (self.peek_tok) |t| return t;
        const t = try self.lex.next();
        self.peek_tok = t;
        return t;
    }

    fn advance(self: *Parser) !lexer.Token {
        if (self.peek_tok) |t| {
            self.peek_tok = null;
            return t;
        }
        return try self.lex.next();
    }

    pub fn parseAll(self: *Parser) ![]const *Node {
        var forms: std.ArrayList(*Node) = .empty;
        while (true) {
            const t = try self.peek();
            if (t.tag == .eof) break;
            const n = try self.parseNode();
            try forms.append(self.alloc, n);
        }
        return try forms.toOwnedSlice(self.alloc);
    }

    fn parseSeq(self: *Parser, close_tag: lexer.Tag) ![]const *Node {
        var items: std.ArrayList(*Node) = .empty;
        while (true) {
            const t = try self.peek();
            if (t.tag == close_tag) {
                _ = try self.advance();
                return try items.toOwnedSlice(self.alloc);
            }
            if (t.tag == .eof) return error.UnexpectedEof;
            const n = try self.parseNode();
            try items.append(self.alloc, n);
        }
    }

    pub fn parseNode(self: *Parser) anyerror!*Node {
        const t = try self.advance();
        const node = try self.alloc.create(Node);
        node.line = t.line;
        switch (t.tag) {
            .lparen => {
                node.kind = .{ .list = try self.parseSeq(.rparen) };
            },
            .lbracket => {
                node.kind = .{ .vec = try self.parseSeq(.rbracket) };
            },
            .lbrace => {
                const items = try self.parseSeq(.rbrace);
                if (items.len % 2 != 0) return error.OddMapLength;
                node.kind = .{ .map = items };
            },
            .sym => node.kind = .{ .sym = t.lexeme },
            .kw => node.kind = .{ .kw = t.lexeme },
            .field => node.kind = .{ .field = t.lexeme },
            .int => node.kind = .{ .int = t.lexeme },
            .ident => node.kind = .{ .ident = t.lexeme },
            .string => node.kind = .{ .str = t.lexeme },
            .rparen, .rbracket, .rbrace => return error.UnexpectedCloseDelim,
            .eof => return error.UnexpectedEof,
        }
        return node;
    }
};
