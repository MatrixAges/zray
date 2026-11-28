const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Names = @import("genz").zx.modules.Names;
const Cache = @import("../cache.zig");
const modules = @import("../modules.zig");
const Library = @import("../../../library/root.zig").Result;
const generated_parser = @import("parser_options").generated_parser;

file: modules.File,
entry: modules.StoreInitializer,
pub fn emit(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
    return emitPrepared(output, backing, try Identity.create(output, .Store, identity), version, program, names, cache);
}

pub fn emitPrepared(output: std.mem.Allocator, backing: std.mem.Allocator, published: Identity, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
    var view = program.*;
    view.file_name = published.module;
    const source = try modules.emitBacked(output, backing, view, names, .entry, cache);

    return .{
        .file = .{ .name = published.module, .source = source, .imports = &.{} },
        .entry = .{ .identity = published.identity, .schema_version = version, .module_name = published.module, .type_name = names.types[@backingInt(view.output_type)] },
    };
}

pub const Identity = struct {
    const generated = @import("parser_options").generated_parser;
    const entry = if (generated) @import("generated_publication_name") else void;
    const Kind = if (generated) @FieldType(std.meta.Child(entry.Input), "kind") else enum { Public, Store };
    const Self = @This();
    identity: []const u8,
    module: []const u8,
    pub fn create(allocator: std.mem.Allocator, comptime kind: Kind, name: []const u8) std.mem.Allocator.Error!Self {
        const width = zx.Sha256.digest_length;
        var bytes: [width + width * 2]u8 = undefined;

        if (generated) {
            var scratch = std.heap.FixedBufferAllocator.init(&bytes);
            const input: std.meta.Child(entry.Input) = .{ .kind = kind, .identity = name };

            const parts = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return pack(allocator, name, parts.prefix, parts.digest);
        }

        zx.Sha256.hash(name, bytes[0..width], .{});

        const hex = std.fmt.bytesToHex(bytes[0..width].*, .lower);

        return pack(allocator, name, if (kind == .Public) "public_" else "zxc_store_initial_", &hex);
    }
    pub fn pack(allocator: std.mem.Allocator, name: []const u8, prefix: []const u8, digest: []const u8) std.mem.Allocator.Error!Self {
        const data = try std.mem.concat(allocator, u8, &.{ prefix, digest, name });
        const end = data.len - name.len;

        return .{ .module = data[0..end], .identity = data[end..] };
    }
};

pub const Result = struct { files: []const modules.File, entries: []const modules.StoreInitializer };

pub fn publishBacked(allocator: std.mem.Allocator, backing: std.mem.Allocator, library: *const Library, names: Names, cache: ?*Cache) modules.Error!Result {
    const count = library.store_initializers.len;
    const files = try allocator.alloc(modules.File, count);
    const entries = try allocator.alloc(modules.StoreInitializer, count);

    if (comptime generated_parser) {
        const rule = @import("generated_library_initializer_workflow");
        const Input = std.meta.Child(std.meta.Elem(rule.Input));
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const scratch = arena.allocator();
        const rows = try scratch.alloc(Input, count);
        const pointers = try scratch.alloc(*const Input, count);

        for (library.store_initializers, rows, pointers) |initializer, *row, *pointer| {
            row.* = .{ .identity = initializer.identity, .function = @backingInt(initializer.function), .schema_version = initializer.schema_version };
            pointer.* = row;
        }

        const prepared = rule.executeIn(scratch, pointers) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        for (prepared, files, entries) |row, *file, *entry| {
            const identity = try Identity.pack(allocator, row.identity, row.prefix, row.digest);
            const program = initializerProgram(library, @fromBackingInt(row.function));
            const published = try emitPrepared(allocator, backing, identity, row.schema_version, &program, names, cache);

            file.* = published.file;
            entry.* = published.entry;
        }
    } else {
        for (library.store_initializers, files, entries) |row, *file, *entry| {
            const program = initializerProgram(library, row.function);
            const published = try emit(allocator, backing, row.identity, row.schema_version, &program, names, cache);

            file.* = published.file;
            entry.* = published.entry;
        }
    }

    return .{ .files = files, .entries = entries };
}

fn initializerProgram(library: *const Library, function: zx.ir.FunctionId) zx.ir.Program {
    var program = library.program;

    @import("../../../library/entry_view.zig").apply(&program, function, true);

    program.exports = &.{};

    return program;
}
