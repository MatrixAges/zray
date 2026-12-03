const std = @import("std");
pub const source = @import("source.zig");
pub const syntax = @import("syntax.zig");
pub const ast = @import("ast.zig");
pub const ir = @import("ir.zig");
pub const utf8 = @import("utf8.zig");
pub const columns = @import("columns.zig");
pub const facade = @import("facade.zig");
pub const memory = @import("memory");
pub const error_effects = @import("error_effects.zig");
pub const parallel = @import("parallel.zig");
pub const Arena = memory.ScratchArena;

pub const bytes = struct {
    const fast = @import("bytes_backend");
    pub const equal = fast.equal;
    pub const hash = fast.hash;
    pub const StringId = @import("bytes/intern.zig").StringId;
    pub const StringInterner = @import("bytes/intern.zig").StringInterner;

    /// Keys maps by byte strings hashed and compared through `hash` and `equal`.
    pub const Context = struct {
        pub fn hash(_: Context, key: []const u8) u64 {
            return bytes.hash(0, key);
        }
        pub fn eql(_: Context, left: []const u8, right: []const u8) bool {
            return equal(left, right);
        }
    };
    pub fn Map(comptime Value: type) type {
        return std.HashMapUnmanaged([]const u8, Value, Context, std.hash_map.default_max_load_percentage);
    }
};

pub const Sha256 = @import("sha256_backend").Sha256;
pub const Diagnostic = source.Diagnostic;
pub const Reporter = source.Reporter;
pub const Error = source.Error;
pub const Span = source.Span;
pub const language_version = "0.1.0";
pub const ir_version: u32 = 37;

pub fn staticSequence(comptime rule: type, comptime input: rule.Input) []const std.meta.Child(rule.Output) {
    const Step = std.meta.Child(rule.Output);

    return &struct {
        const order = blk: {
            var storage: [@typeInfo(Step).@"enum".field_names.len * @sizeOf(Step)]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&storage);
            const sequence = rule.executeValue(scratch.allocator(), input) catch unreachable;

            break :blk sequence[0..sequence.len].*;
        };
    }.order;
}

pub const native_lookup = struct {
    pub const marker = "$zray";
    pub const field = "resolveNative";

    pub fn Resolver(comptime modules: []const type) type {
        return struct {
            pub fn resolve(comptime name: []const u8) @TypeOf(@field(owner(name), name)) {
                return @field(owner(name), name);
            }
            fn owner(comptime name: []const u8) type {
                @setEvalBranchQuota(10_000);

                if (@hasDecl(modules[0], name)) return modules[0];

                var match: ?type = null;

                inline for (modules[1..]) |module| {
                    if (@hasDecl(module, name)) {
                        if (match != null) @compileError("More than one native module exports " ++ name);
                        match = module;
                    }
                }

                return match orelse @compileError("No native module exports " ++ name);
            }
        };
    }
};
