const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const zx = @import("zx");
const Inputs = @import("watch_inputs").Inputs;
const Text = @import("../sources/text.zig");
const Libraries = @import("../library/inputs.zig");
const abi = @import("cli_abi").native.@"zig:rx_preparation_host";
const Role = abi.Role;
const ModuleReferenceLayout = @import("cli_abi").layouts.@"zig:rx_preparation_host".ModuleReference;
const ModuleReference = @import("cli_abi").native.@"zig:rx_preparation_host".ModuleReference;
const ResolvedTarget = @import("cli_abi").layouts.@"zig:rx_preparation_host".ResolvedTarget;
const CompiledTarget = @import("cli_abi").layouts.@"zig:rx_preparation_host".CompiledTarget;

const Cursor = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    project: compiler.project.Options,
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource = &.{},
    writer: *std.Io.Writer,
    inputs: ?*Inputs,
    libraries: ?*Libraries = null,
    texts: ?*Text.Cache = null,
    type_sources: std.ArrayList(rx.TextSource) = .empty,
    ref_items: []ModuleReferenceLayout = &.{},
    ref_ptrs: []ModuleReference = &.{},
    fn deinit(self: *Cursor) void {
        self.allocator.free(self.ref_ptrs);
        self.allocator.free(self.ref_items);

        self.ref_ptrs = &.{};
        self.ref_items = &.{};
    }
    fn report(self: *Cursor, reference: ModuleReference, message: []const u8) !void {
        try self.writer.print("{s}:{d}:{d}: module: {s}\n", .{ reference.path, reference.line, reference.column, message });
    }
};

fn selectPreparationModule(self: *Cursor, index: u64) ![]const ModuleReference {
    const row: usize = @intCast(index);
    const module = if (row < self.modules.len) &self.modules[row] else &self.stores[row - self.modules.len];
    const owner = try std.fs.path.resolve(self.allocator, &.{ self.project.root_dir, module.path });
    const packages = rx.module_reference.dependencies(self.project, owner);
    const entries = module.indexedReferences() orelse unreachable;

    self.ref_items = try self.allocator.realloc(self.ref_items, entries.len);
    self.ref_ptrs = try self.allocator.realloc(self.ref_ptrs, entries.len);

    for (entries, self.ref_items, self.ref_ptrs) |entry, *slot, *ptr| {
        const role: Role = if (entry.role == .TypeImport) .TypeImport else if (entry.role == .Call and entry.target == .Module) .ModuleCall else .Other;
        const attribute = entry.attribute;
        const value = if (attribute) |item| item.value else "";
        const location: rx.ast.Location = if (attribute) |item| item.value_location else .{ .line = 0, .column = 0, .offset = 0 };

        slot.* = .{
            .role = role,
            .is_package = role != .Other and rx.module_reference.isPackage(value, packages),
            .owner = owner,
            .path = module.path,
            .value = value,
            .offset = location.offset,
            .line = location.line,
            .column = location.column,
        };

        ptr.* = slot;
    }

    return self.ref_ptrs;
}

fn resolvePreparationTarget(
    allocator: std.mem.Allocator,
    self: *Cursor,
    reference: ModuleReference,
    at_attribute: bool,
) !*const ResolvedTarget {
    const offset: usize = if (at_attribute) @intCast(reference.offset) else 0;
    const result = try allocator.create(ResolvedTarget);
    var reporter: zx.Reporter = .{};

    const target = compiler.project.resolveModuleTarget(self.allocator, reference.owner, reference.value, self.project, &reporter, .{ .start = offset, .end = offset }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        try self.report(reference, reporter.diagnostic.?.message);

        result.* = .{ .target = .Invalid, .source_path = "", .compiled = null };

        return result;
    };

    switch (target) {
        .source => |source| {
            const path = try std.fs.path.resolve(self.allocator, &.{ self.project.root_dir, source });

            result.* = .{ .target = .Source, .source_path = path, .compiled = null };
        },
        .compiled => |compiled| {
            const view = try allocator.create(CompiledTarget);
            view.* = .{ .name = compiled.name, .instance = compiled.instance, .artifact = compiled.artifact };
            result.* = .{ .target = .Compiled, .source_path = "", .compiled = view };
        },
    }

    return result;
}

fn prepareCompiledReference(self: *Cursor, target: *const CompiledTarget) !bool {
    const exported = try self.libraries.?.add(self.io, .{ .name = target.name, .instance = target.instance, .artifact = target.artifact }, self.project, self.inputs);

    return exported.function != null;
}

pub const CompiledOptions = struct {
    io: std.Io,
    modules: []const rx.ModuleSource,
    project: compiler.project.Options,
    libraries: *Libraries,
    inputs: ?*Inputs,
    writer: *std.Io.Writer,
};

pub fn collectCompiled(allocator: std.mem.Allocator, options: CompiledOptions) !bool {
    var cursor: Cursor = .{
        .allocator = allocator,
        .io = options.io,
        .project = options.project,
        .modules = options.modules,
        .writer = options.writer,
        .inputs = options.inputs,
        .libraries = options.libraries,
    };

    defer cursor.deinit();

    return runScan(@import("cli_source").prepare_rx_libraries, &cursor, false, &.{});
}

pub const Options = struct {
    io: std.Io,
    project: compiler.project.Options,
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource = &.{},
    functions: []const rx.TextSource,
    writer: *std.Io.Writer,
    inputs: ?*Inputs = null,
    texts: ?*Text.Cache = null,
};

pub fn collect(allocator: std.mem.Allocator, options: Options) !?[]const rx.TextSource {
    var cursor: Cursor = .{
        .allocator = allocator,
        .io = options.io,
        .project = options.project,
        .modules = options.modules,
        .stores = options.stores,
        .writer = options.writer,
        .inputs = options.inputs,
        .texts = options.texts,
    };

    try cursor.type_sources.appendSlice(allocator, options.functions);

    const initial_paths = try allocator.alloc([]const u8, options.functions.len);

    for (options.functions, 0..) |source, index| {
        initial_paths[index] = try std.fs.path.resolve(allocator, &.{ options.project.root_dir, source.path });
    }

    defer cursor.deinit();

    return if (try runScan(@import("cli_source").prepare_rx_types, &cursor, true, initial_paths))
        cursor.type_sources.items
    else
        null;
}

fn runScan(comptime rule: type, cursor: *Cursor, types: bool, initial_paths: []const []const u8) !bool {
    const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Host = struct {
        store_0: *StoreState,
        pub fn commit(self: *@This(), pending: anytype) error{}!void {
            if (pending.store_0) |next| self.store_0.* = next;
        }
    };

    var arena = std.heap.ArenaAllocator.init(cursor.allocator);

    defer arena.deinit();

    var visited: StoreState = &.{ .paths = &.{} };
    var host: Host = .{ .store_0 = &visited };

    var input: std.meta.Child(rule.Input) = .{
        .phase = .Start,
        .waiting = false,
        .types = types,
        .scoped = cursor.project.package_scopes.len != 0,
        .root = cursor.project.root_dir,
        .initial_paths = initial_paths,
        .module_count = cursor.modules.len + cursor.stores.len,
        .module = 0,
        .index = 0,
        .items = &.{},
        .reference = null,
        .target = null,
        .valid = false,
        .outside = false,
        .issue = null,
    };

    while (true) {
        const step = try rule.execute(&arena, &input, &host, cursor.io);

        input = step.*;
        input.waiting = false;

        switch (input.phase) {
            .ReadModule => input.items = try selectPreparationModule(cursor, input.module),
            .Resolve => input.target = try resolvePreparationTarget(arena.allocator(), cursor, input.reference.?, types),
            .ValidatePath => try validateTypeSourceFile(cursor, input.target.?.source_path),
            .ReadSource => input.valid = try readPreparedTypeSource(cursor, input.reference.?, input.target.?.source_path),
            .AdmitLibrary => input.valid = try prepareCompiledReference(cursor, input.target.?.compiled.?),
            .Done => {
                if (input.outside) return error.RxSourceOutsideProject;
                if (input.issue) |issue| try cursor.report(issue.reference, issue.message);

                return input.valid;
            },
            .Start, .NextReference, .NextModule => unreachable,
        }
    }
}

fn validateTypeSourceFile(cursor: *Cursor, path: []const u8) !void {
    if (cursor.inputs) |inputs| try inputs.add(cursor.io, path);
    try @import("../../package/project.zig").validateWithInputs(cursor.io, cursor.allocator, path, cursor.project.package_scopes, cursor.inputs);
}

fn readPreparedTypeSource(cursor: *Cursor, reference: ModuleReference, path: []const u8) !bool {
    const allocator = cursor.allocator;

    const text = Text.read(cursor.io, allocator, path, cursor.texts) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        try cursor.report(reference, @errorName(err));

        return false;
    };

    if (text.fresh) if (cursor.inputs) |inputs| try inputs.record(cursor.io, path, text.bytes);
    try cursor.type_sources.append(allocator, .{ .path = path, .source = text.bytes });

    return true;
}
