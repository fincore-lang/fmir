const std = @import("std");

pub const Tag = enum {
    lparen, // (
    rparen, // )
    lbracket, // [
    rbracket, // ]
    lbrace, // {
    rbrace, // }
    string, // "..."
    sym, // @foo.bar
    kw, // :params
    field, // .Field
    int, // 123, -45, 0xff
    ident, // add.wrap, let, u32, <<, +, ...
    eof,
};

pub const Token = struct {
    tag: Tag,
    lexeme: []const u8,
    line: u32,
};

pub const Lexer = struct {
    src: []const u8,
    pos: usize = 0,
    line: u32 = 1,

    pub fn init(src: []const u8) Lexer {
        return .{ .src = src };
    }

    fn isDelim(c: u8) bool {
        return switch (c) {
            ' ', '\t', '\r', '\n', ',', ';', '(', ')', '[', ']', '{', '}', '"' => true,
            else => false,
        };
    }

    fn skipWsAndComments(self: *Lexer) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\r' or c == ',') {
                self.pos += 1;
            } else if (c == '\n') {
                self.pos += 1;
                self.line += 1;
            } else if (c == ';') {
                while (self.pos < self.src.len and self.src[self.pos] != '\n') {
                    self.pos += 1;
                }
            } else {
                break;
            }
        }
    }

    pub fn next(self: *Lexer) !Token {
        self.skipWsAndComments();
        if (self.pos >= self.src.len) {
            return .{ .tag = .eof, .lexeme = "", .line = self.line };
        }
        const start = self.pos;
        const line = self.line;
        const c = self.src[self.pos];
        switch (c) {
            '(' => {
                self.pos += 1;
                return .{ .tag = .lparen, .lexeme = self.src[start..self.pos], .line = line };
            },
            ')' => {
                self.pos += 1;
                return .{ .tag = .rparen, .lexeme = self.src[start..self.pos], .line = line };
            },
            '[' => {
                self.pos += 1;
                return .{ .tag = .lbracket, .lexeme = self.src[start..self.pos], .line = line };
            },
            ']' => {
                self.pos += 1;
                return .{ .tag = .rbracket, .lexeme = self.src[start..self.pos], .line = line };
            },
            '{' => {
                self.pos += 1;
                return .{ .tag = .lbrace, .lexeme = self.src[start..self.pos], .line = line };
            },
            '}' => {
                self.pos += 1;
                return .{ .tag = .rbrace, .lexeme = self.src[start..self.pos], .line = line };
            },
            '"' => {
                self.pos += 1;
                while (self.pos < self.src.len) {
                    const ch = self.src[self.pos];
                    if (ch == '\\') {
                        self.pos += 1;
                        if (self.pos < self.src.len) self.pos += 1;
                    } else if (ch == '"') {
                        self.pos += 1;
                        return .{ .tag = .string, .lexeme = self.src[start..self.pos], .line = line };
                    } else {
                        if (ch == '\n') self.line += 1;
                        self.pos += 1;
                    }
                }
                return error.UnterminatedString;
            },
            else => {
                while (self.pos < self.src.len and !isDelim(self.src[self.pos])) {
                    self.pos += 1;
                }
                const lex = self.src[start..self.pos];
                if (lex[0] == '@') {
                    return .{ .tag = .sym, .lexeme = lex, .line = line };
                }
                if (lex[0] == ':') {
                    return .{ .tag = .kw, .lexeme = lex, .line = line };
                }
                if (lex[0] == '.' and lex.len > 1) {
                    return .{ .tag = .field, .lexeme = lex, .line = line };
                }
                if (isIntLexeme(lex)) {
                    return .{ .tag = .int, .lexeme = lex, .line = line };
                }
                return .{ .tag = .ident, .lexeme = lex, .line = line };
            },
        }
    }

    fn isIntLexeme(s: []const u8) bool {
        if (s.len == 0) return false;
        var i: usize = 0;
        if (s[0] == '-') {
            if (s.len == 1) return false;
            i = 1;
        }
        if (i + 2 <= s.len and s[i] == '0' and (s[i + 1] == 'x' or s[i + 1] == 'X')) {
            if (i + 2 == s.len) return false;
            i += 2;
            while (i < s.len) : (i += 1) {
                if (!std.ascii.isHex(s[i])) return false;
            }
            return true;
        }
        while (i < s.len) : (i += 1) {
            if (!std.ascii.isDigit(s[i])) return false;
        }
        return true;
    }
};

/// Unescape a `.fms` string literal (including surrounding quotes).
/// High-MIR `.fms` uses `\xx` (two hex digits) as well as standard escapes (`\\`, `\"`, `\n`, `\r`, `\t`).
pub fn unescapeString(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    if (raw.len < 2 or raw[0] != '"' or raw[raw.len - 1] != '"') {
        return error.InvalidString;
    }
    const inner = raw[1 .. raw.len - 1];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < inner.len) {
        if (inner[i] == '\\' and i + 1 < inner.len) {
            const nxt = inner[i + 1];
            switch (nxt) {
                '\\' => {
                    try out.append(gpa, '\\');
                    i += 2;
                },
                '"' => {
                    try out.append(gpa, '"');
                    i += 2;
                },
                'n' => {
                    try out.append(gpa, '\n');
                    i += 2;
                },
                'r' => {
                    try out.append(gpa, '\r');
                    i += 2;
                },
                't' => {
                    try out.append(gpa, '\t');
                    i += 2;
                },
                'x' => {
                    if (i + 3 < inner.len and std.ascii.isHex(inner[i + 2]) and std.ascii.isHex(inner[i + 3])) {
                        const b = (hexVal(inner[i + 2]) << 4) | hexVal(inner[i + 3]);
                        try out.append(gpa, b);
                        i += 4;
                    } else {
                        return error.InvalidEscape;
                    }
                },
                else => {
                    if (i + 2 < inner.len and std.ascii.isHex(nxt) and std.ascii.isHex(inner[i + 2])) {
                        const b = (hexVal(nxt) << 4) | hexVal(inner[i + 2]);
                        try out.append(gpa, b);
                        i += 3;
                    } else {
                        return error.InvalidEscape;
                    }
                },
            }
        } else {
            try out.append(gpa, inner[i]);
            i += 1;
        }
    }
    return try out.toOwnedSlice(gpa);
}

fn hexVal(c: u8) u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return 0;
}
