const std = @import("std");
pub const Span = @import("memory").SourceSpan;

pub const Location = struct {
    line: usize,
    column: usize,
};

pub fn locate(text: []const u8, offset: usize) Location {
    const prefix = text[0..@min(offset, text.len)];
    const last = std.mem.lastIndexOfScalar(u8, prefix, '\n');

    return .{
        .line = std.mem.countScalar(u8, prefix, '\n') + 1,
        .column = if (last) |i| prefix.len - i else prefix.len + 1,
    };
}

pub const Code = enum {
    lexical,
    syntax,
    unsupported,
    contract,
    name,
    type_mismatch,
    return_path,
    naming,
    spacing,
    ownership,
    module,
    capability,
    style,
};

pub const Diagnostic = struct {
    code: Code,
    span: Span,
    message: []const u8,
    source_index: ?usize = null,
    message_allocator: ?std.mem.Allocator = null,
    pub fn clone(self: Diagnostic, allocator: std.mem.Allocator) !Diagnostic {
        var owned = self;
        owned.message = try allocator.dupe(u8, self.message);
        owned.message_allocator = allocator;

        return owned;
    }
    pub fn deinit(self: Diagnostic) void {
        if (self.message_allocator) |allocator| allocator.free(self.message);
    }
};

pub const HostError = std.mem.Allocator.Error || error{InternalOverflow};
pub const Error = error{ InvalidSource, OutOfMemory, InternalOverflow };

pub const Reporter = struct {
    diagnostic: ?Diagnostic = null,
    pub fn fail(self: *Reporter, code: Code, span: Span, message: []const u8) Error {
        if (self.diagnostic == null) {
            self.diagnostic = .{ .code = code, .span = span, .message = message };
        }

        return error.InvalidSource;
    }
    pub fn failOwned(self: *Reporter, allocator: std.mem.Allocator, code: Code, span: Span, message: []const u8) Error {
        if (self.diagnostic == null) {
            const owned = try allocator.dupe(u8, message);

            self.diagnostic = .{ .code = code, .span = span, .message = owned, .message_allocator = allocator };
        }

        return error.InvalidSource;
    }
};
