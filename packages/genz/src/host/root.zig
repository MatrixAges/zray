const std = @import("std");
const zx = @import("zx");
const Printing = @import("../render.zig");

pub const Output = struct { types: zx.ir.TypeTable, id: zx.ir.TypeId };

pub fn gateway(allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const entry = @import("generated_gateway_host");
    const input: std.meta.Child(entry.Input) = .{};

    return Printing.generatedChunks(allocator, allocator, entry, &input, null);
}

pub fn cli(allocator: std.mem.Allocator, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    return renderProgram(allocator, @import("generated_cli_host"), stateful, output);
}

pub fn wasm(allocator: std.mem.Allocator, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    return renderProgram(allocator, @import("generated_wasm_host"), stateful, output);
}

fn renderProgram(allocator: std.mem.Allocator, comptime entry: type, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    const Input = std.meta.Child(entry.Input);
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), output.types);

    const input: Input = .{
        .stateful = stateful,
        .types = &types,
        .output_type = @backingInt(output.id),
    };

    return Printing.generatedChunks(allocator, allocator, entry, &input, null);
}

pub const BootstrapEntries = struct {
    member: []const u8,
    value_entry: bool,
    state_entry: bool,
    allocator_entry: bool,
    pending_entry: bool = false,
    constant_only: bool,
};

pub fn reexports(allocator: std.mem.Allocator, module: []const u8, member: []const u8, names: []const []const u8) std.mem.Allocator.Error![]u8 {
    const input: Binding = .{ .reexports = &.{ .module = module, .member = member, .names = names }, .bootstrap = null, .emit = null };

    return Printing.generatedChunks(allocator, allocator, bindings, &input, null);
}

pub fn bootstrapReexports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, entries: BootstrapEntries) std.mem.Allocator.Error![]u8 {
    if (comptime !@import("genz_options").generated_analysis) return @import("bindings_seed.zig").bootstrapReexports(allocator, workspace, entries);

    const Bootstrap = std.meta.Child(@typeInfo(@FieldType(Binding, "bootstrap")).optional.child);
    const bootstrap = zx.columns.view(Bootstrap, entries);
    const input: Binding = .{ .reexports = null, .bootstrap = &bootstrap, .emit = null };

    return Printing.generatedChunks(allocator, workspace, bindings, &input, null);
}

pub fn result(allocator: std.mem.Allocator, emit: bool) std.mem.Allocator.Error![]u8 {
    const input: Binding = .{ .reexports = null, .bootstrap = null, .emit = emit };

    return Printing.generatedChunks(allocator, allocator, bindings, &input, null);
}

pub fn cAdapter(allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const input: Binding = .{ .reexports = null, .bootstrap = null, .emit = null };

    return Printing.generatedChunks(allocator, allocator, bindings, &input, null);
}

const bindings = @import("generated_host_binding_source");
const Binding = std.meta.Child(bindings.Input);

pub const library = struct {
    const entry = @import("generated_library_build");
    const Input = std.meta.Child(entry.Input);
    pub const Module = std.meta.Child(std.meta.Child(@FieldType(Input, "generated")));
    pub const Native = std.meta.Child(std.meta.Child(@FieldType(Input, "native")));

    pub const Options = struct {
        native: []const Native,
        generated: []const Module,
        public: []const Module,
        libraries: []const []const u8,
        library_paths: []const []const u8,
    };
    pub const Error = std.mem.Allocator.Error || error{UnknownModuleDependency};

    pub fn render(allocator: std.mem.Allocator, options: Options) Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const workspace = arena.allocator();

        const input: Input = .{
            .native = try zx.columns.pointers(@FieldType(Input, "native"), workspace, options.native),
            .generated = try zx.columns.pointers(@FieldType(Input, "generated"), workspace, options.generated),
            .public = try zx.columns.pointers(@FieldType(Input, "public"), workspace, options.public),
            .libraries = options.libraries,
            .library_paths = options.library_paths,
        };

        return Printing.copyGeneratedChunks(allocator, workspace, entry, &input, error.UnknownModuleDependency);
    }
};

pub const catalog = struct {
    pub const Module = struct {
        implementation_path: []const u8,
        module: []const u8,
        namespace: []const []const u8,
        path: []const u8,
        source: []const u8,
        specifier: []const u8,
        text: ?[]const u8 = null,
    };
    pub fn render(allocator: std.mem.Allocator, modules: []const Module) std.mem.Allocator.Error![]u8 {
        if (comptime !@import("genz_options").generated_analysis) return @import("catalog_seed.zig").render(allocator, modules);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const entry = @import("generated_host_catalog");
        const input = try zx.columns.pointers(entry.Input, arena.allocator(), modules);

        return Printing.copyGeneratedChunks(allocator, arena.allocator(), entry, input, null);
    }
};

pub const resources = struct {
    pub const Options = struct {
        digest: []const u8,
        resources_digest: []const u8,
        zig_digest: []const u8,
        zig_version: []const u8,
        zig_host: []const u8,
        zig_directory: []const u8,
        zig_format: enum { zip, xz },
    };
    pub fn render(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error![]u8 {
        const entry = @import("generated_host_resources");
        const input = zx.columns.view(std.meta.Child(entry.Input), options);

        return Printing.generatedChunks(allocator, allocator, entry, &input, null);
    }
};

pub const node = struct {
    const scripts = @import("generated_node_host");
    const Script = std.meta.Child(scripts.Input);
    pub const context = source(.Context);
    pub const runner = source(.Runner);
    pub const enqueue = source(.Enqueue);
    pub const task = source(.Task);

    fn source(comptime part: @FieldType(Script, "part")) fn (std.mem.Allocator, bool) std.mem.Allocator.Error![]u8 {
        return struct {
            fn render(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
                const input: Script = .{ .part = part, .stateful = stateful };

                return Printing.generatedChunks(allocator, allocator, scripts, &input, null);
            }
        }.render;
    }
    pub const napi = struct {
        pub const Error = std.mem.Allocator.Error || error{UnsupportedNodeType};

        pub fn render(allocator: std.mem.Allocator, types: zx.ir.TypeTable, input_id: zx.ir.TypeId, output_id: zx.ir.TypeId) Error![]u8 {
            const entry = @import("generated_node_napi");
            const Input = std.meta.Child(entry.Input);
            const table = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), types);
            const input: Input = .{ .types = &table, .input = @backingInt(input_id), .output = @backingInt(output_id) };

            return Printing.generatedChunks(allocator, allocator, entry, &input, error.UnsupportedNodeType);
        }
    };
};
