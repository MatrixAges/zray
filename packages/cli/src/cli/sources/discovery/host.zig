const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const Traversal = @import("../../sources.zig").Traversal;
const effects = @import("../effects.zig");
const Error = effects.Error;
const Text = @import("../text.zig");
const abi = @import("cli_abi").layouts.@"zig:source_loader_host";
const rule = @import("cli_source").discover_sources;
pub const KnownSources = *const abi.KnownSources;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

const State = struct {
    traversal: *Traversal,
    project: compiler.project.Options,
    failure: effects.Failure = .{},
    resolved_view: abi.ResolvedImport = undefined,
    compiled_view: abi.CompiledImport = undefined,
};

pub fn run(traversal: *Traversal, path: []const u8, source: []const u8, recorded: bool, known: ?KnownSources) !bool {
    var project = traversal.project;
    project.entry = path;

    var load: State = .{ .traversal = traversal, .project = project };
    const reference = &load;

    if (traversal.seen_arena == null) traversal.seen_arena = std.heap.ArenaAllocator.init(traversal.allocator);

    var state_value: std.meta.Child(StoreState) = .{ .paths = traversal.seen_paths, .has_rx = false };
    var state_ptr: StoreState = &state_value;
    var host: StoreHost = .{ .store_0 = &state_ptr };

    rule.execute(&traversal.seen_arena.?, &.{
        .discovery = @ptrCast(&reference),
        .path = path,
        .source = source,
        .root = project.root_dir,
        .recorded = recorded,
        .known = known,
    }, &host) catch |err| return load.failure.unwrap(err);

    traversal.seen_paths = state_ptr.paths;

    return state_ptr.has_rx;
}

pub fn registerRoot(handle: *const anyopaque, path: []const u8, source: []const u8, recorded: bool) Error!u64 {
    const self = effects.state(State, handle);
    const traversal = self.traversal;

    if (traversal.inputs) |inputs| inputs.add(traversal.io, path) catch |err| return self.failure.save(err);
    @import("../../../package/source.zig").validateWithInputs(traversal.io, traversal.allocator, path, self.project.package_scopes, traversal.inputs) catch |err| return self.failure.save(err);

    if (!recorded) if (traversal.inputs) |inputs| inputs.record(traversal.io, path, source) catch |err| return self.failure.save(err);

    const first = traversal.sources.items.len;

    traversal.append(.{ .path = path, .source = source }) catch |err| return self.failure.save(err);

    return first;
}

pub fn prepareSource(handle: *const anyopaque, row: u64) Error![]const u8 {
    const self = effects.state(State, handle);
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];
    item.* = @import("../templates.zig").prepare(traversal.io, traversal.allocator, item.*, self.project, traversal.inputs) catch |err| return self.failure.save(err);

    return item.path;
}

pub fn openHeader(allocator: std.mem.Allocator, handle: *const anyopaque, row: u64, owner: []const u8) Error![]const *const abi.HeaderImport {
    const self = effects.state(State, handle);
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];
    const parsed = traversal.cache.getModule(item.source, owner) catch |err| return self.failure.save(err);

    if (parsed.diagnostic() != null) return &.{};

    return switch (parsed.*) {
        .native => |*result| borrowImports(allocator, zx.syntax.header.Native{ .program = result.value.parsed.ast }) catch |err| self.failure.save(err),
        .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled)
            borrowImports(allocator, result.header()) catch |err| self.failure.save(err)
        else
            unreachable,
    };
}

fn borrowImports(allocator: std.mem.Allocator, header: anytype) std.mem.Allocator.Error![]const *const abi.HeaderImport {
    const values = try allocator.alloc(abi.HeaderImport, header.importCount());
    const refs = try allocator.alloc(*const abi.HeaderImport, values.len);

    for (values, refs, 0..) |*value, *ref, index| {
        const item = header.importAt(index);
        value.* = .{ .path = item.path, .start = item.span.start, .end = item.span.end };
        ref.* = value;
    }

    return refs;
}

pub fn resolveImport(handle: *const anyopaque, imported: *const abi.HeaderImport, owner: []const u8) Error!*const abi.ResolvedImport {
    const self = effects.state(State, handle);
    var reporter: zx.Reporter = .{};
    const span: zx.Span = .{ .start = @intCast(imported.start), .end = @intCast(imported.end) };

    const reference = compiler.project.resolveModuleReference(self.traversal.allocator, owner, imported.path, self.project, &reporter, span) catch |err| {
        if (err == error.OutOfMemory) return self.failure.save(err);

        self.resolved_view = .{ .target = .Deferred, .path = "", .file = false, .compiled = null };

        return &self.resolved_view;
    };

    self.resolved_view = switch (reference.target) {
        .compiled => |target| compiled: {
            self.compiled_view = .{ .name = target.name, .instance = target.instance, .artifact = target.artifact };

            break :compiled .{ .target = .Compiled, .path = "", .file = false, .compiled = &self.compiled_view };
        },
        .source => |path| .{ .target = .Source, .path = path, .file = reference.file, .compiled = null },
    };

    return &self.resolved_view;
}

pub fn admitCompiledImport(handle: *const anyopaque, target: *const abi.CompiledImport) Error!void {
    const self = effects.state(State, handle);
    const traversal = self.traversal;
    const libraries = traversal.libraries orelse return self.failure.save(error.CompiledLibraryLoaderRequired);

    _ = libraries.add(traversal.io, .{ .name = target.name, .instance = target.instance, .artifact = target.artifact }, self.project, traversal.inputs) catch |err| return self.failure.save(err);
}

pub fn selectImportFile(handle: *const anyopaque, owner: []const u8, source: []const u8, reference: *const abi.HeaderImport) Error!?[]const u8 {
    const self = effects.state(State, handle);
    const traversal = self.traversal;
    const path = @import("../module_path.zig").select(traversal.io, traversal.allocator, source, traversal.inputs) catch |err| return self.failure.save(err);
    const span: zx.Span = .{ .start = @intCast(reference.start), .end = @intCast(reference.end) };
    var reporter: zx.Reporter = .{};

    compiler.project.checkFileTarget(owner, path, self.project, &reporter, span) catch |err| {
        if (err == error.OutOfMemory) return self.failure.save(err);

        return null;
    };

    return path;
}

pub fn loadImportText(handle: *const anyopaque, path: []const u8, known: ?[]const u8) Error!bool {
    const self = effects.state(State, handle);
    const traversal = self.traversal;
    const io = traversal.io;
    const allocator = traversal.allocator;
    const inputs = traversal.inputs;

    if (inputs) |observed| observed.add(io, path) catch |err| return self.failure.save(err);

    @import("../../../package/source.zig").validateWithInputs(io, allocator, path, self.project.package_scopes, inputs) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return self.failure.save(err),
    };

    const text: Text.Read = if (known) |bytes|
        .{ .bytes = bytes, .fresh = false }

    else
        Text.read(io, allocator, path, traversal.texts) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return self.failure.save(err),
        };

    if (text.fresh) if (inputs) |observed| observed.record(io, path, text.bytes) catch |err| return self.failure.save(err);

    traversal.append(.{ .path = path, .source = text.bytes }) catch |err| return self.failure.save(err);

    return true;
}
