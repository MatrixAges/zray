const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../analysis/types.zig");
pub const Ports = SignaturePorts;

const SignaturePorts = struct {
    input_type: ir.TypeId,
    output_type: ir.TypeId,
};

pub const Member = struct {
    pub const Kind = enum(u8) { callable, deferred, intrinsic };

    name: []const u8,
    kind: Kind,
    ports: Ports = .{ .input_type = Types.scalarId(.void), .output_type = Types.scalarId(.void) },
    source: []const u8 = &.{},
    has_store: bool = false,
};

pub const Result = struct {
    ports: Ports,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    members: []const Member = &.{},
    type_only: bool,
    has_store: bool,
    has_deferred_source: bool = false,
    deferred_source: []const u8 = &.{},
};

pub fn kinds(comptime Kinds: type) Kinds {
    return .{ .callable = @backingInt(Member.Kind.callable), .intrinsic = @backingInt(Member.Kind.intrinsic) };
}

pub fn bindingFacts(comptime Facts: type, source: @FieldType(Facts, "members"), stores: []const *const ir.StoreTable) Facts {
    return .{ .members = source, .stores = zx.columns.slice(@FieldType(Facts, "stores"), stores), .void_type = @backingInt(Types.scalarId(.void)) };
}

pub fn ports(types: *Types, program: anytype) zx.Error!Ports {
    const span = if (program.body) |body| body.span else zx.Span{ .start = 0, .end = 0 };

    return .{
        .input_type = if (program.body != null) try types.named(.{ .text = "Input", .span = span }) else Types.scalarId(.void),
        .output_type = if (program.body != null) try types.named(.{ .text = "Output", .span = span }) else Types.scalarId(.void),
    };
}

pub fn exports(types: *Types, view: anytype) zx.Error![]const ir.Export {
    const declarations = view.declarations();
    const result = try types.allocator.alloc(ir.Export, declarations.count());
    var iterator = declarations.iterator();

    for (result) |*item| {
        const declaration = iterator.next().?;

        item.* = .{
            .name = try types.allocator.dupe(u8, declaration.name.text),
            .type_id = try types.named(declaration.name),
        };
    }

    return result;
}

pub fn resolve(types: *Types, program: anytype, view: anytype, constants: []const ir.Constant) zx.Error!Result {
    const signature = try ports(types, program);

    return .{
        .ports = signature,
        .exports = try exports(types, view),
        .constant_exports = (try @import("../analysis/constants/declarations/seed.zig").apply(types, program.constants, constants)).exports,
        .type_only = program.body == null,
        .has_store = program.has_store,
    };
}

pub const Publication = struct {
    pub fn commit(allocator: std.mem.Allocator, target: []Member, source: []const Member, change: anytype) std.mem.Allocator.Error!void {
        const row: usize = @intCast(change.row);

        switch (change.action) {
            .Reserve => unreachable,
            .Forwarded => @memcpy(target[row..][0..source.len], source),
            .Reexport => {
                var member = source[@intCast(change.source_row)];
                member.name = try allocator.dupe(u8, change.name);
                target[row] = member;
            },
            .Value => {
                const name = if (change.own_name) try allocator.dupe(u8, change.name) else change.name;

                target[row] = .{
                    .name = name,
                    .kind = @fromBackingInt(change.kind),
                    .ports = .{ .input_type = @fromBackingInt(change.input_type), .output_type = @fromBackingInt(change.output_type) },
                    .has_store = change.has_store,
                };
            },
        }
    }
};

pub const Project = struct {
    const Origins = @import("nominal_origins.zig");
    pub const Ports = SignaturePorts;
    pub const missing_entry: zx.Diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "signature entry module is missing" };

    pub const Entries = union(enum) {
        paths: []const []const u8,
        rows: []const u64,
    };
    pub const Module = struct {
        path: []const u8,
        source_row: usize,
        signature: @import("source_signature.zig").Result,
        type_imports: []const zx.ir.Export,
        function_imports: []const @import("function_import.zig"),
        constant_imports: []const zx.ir.Constant = &.{},
        reexport_functions: []const @import("function_import.zig") = &.{},
    };
    pub const Data = struct {
        types: zx.ir.TypeTable,
        nominal_types: Origins.Table,
        native_modules: zx.ir.NativeModuleTable,
        functions: zx.ir.FunctionTable,
        store_initializers: []const @import("compiled.zig").StoreInitializer,
        modules: []const Module,
        libraries: @import("compiled.zig").imports.Snapshot,
    };
    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { data: Data, diagnostic: zx.Diagnostic },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
};
