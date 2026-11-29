const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Module = @import("module.zig");
const SourceMap = @import("module.zig").SourceMap;
const Inputs = @import("project/prepare.zig").CallInputs;
const target = @import("call/target.zig");
pub const source_graph = @import("project/source_graph.zig");
pub const History = @import("project/history.zig").History;
pub const ModuleDigest = @import("project/history.zig").Digest;
pub const resident = @import("project/history/resident.zig");

pub const Options = struct {
    entry: []const u8,
    exports: []const Export = &.{},
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource = &.{},
    sources: []const frontend.project.Source,
    project: frontend.project.Options = .{ .entry = "" },
    /// Backing for temporary analysis arenas when `allocator` itself retains freed allocations.
    scratch_allocator: ?std.mem.Allocator = null,
    /// Shared with earlier source graph passes so each module is parsed once; it must outlive the result.
    parse_cache: ?*frontend.project.ParseCache = null,
    /// Reuses modules of the analysis it names; the parse cache must then keep the results that analysis used.
    history: ?*History = null,
};

pub const Export = struct { name: []const u8, path: []const u8 };

pub fn infer(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Module.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try inferIn(arena.allocator(), options.scratch_allocator orelse allocator, options);

    return .{ .arena = arena, .value = value };
}

fn inferIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Module.Value {
    var local = frontend.project.ParseCache{ .allocator = allocator };

    defer local.deinit();

    var inputs: Inputs = .{ .arena = .init(backing) };

    defer inputs.arena.deinit();

    var state: InferencePhase.State = .{
        .allocator = allocator,
        .backing = backing,
        .options = options,
        .cache = options.parse_cache orelse &local,
        .inputs = &inputs,
    };

    return state.run();
}

pub fn report(allocator: std.mem.Allocator, source_map: SourceMap, reporter: zx.Reporter, err: zx.Error) std.mem.Allocator.Error!Module.Value {
    if (err == error.OutOfMemory) return error.OutOfMemory;

    const issue = reporter.diagnostic.?;
    const origin = source_map.find(issue.span.start).?;

    return failure(allocator, .{ .path = origin.path, .location = origin.location, .code = @tagName(issue.code), .message = issue.message });
}

pub fn failure(allocator: std.mem.Allocator, issue: target.Diagnostic) std.mem.Allocator.Error!Module.Value {
    const value = try target.failure(allocator, issue);

    return .{ .diagnostic = value.diagnostic };
}

pub fn remap(allocator: std.mem.Allocator, options: Options, issue: target.Diagnostic) std.mem.Allocator.Error!Module.Value {
    for (options.sources) |source| {
        if (source.template_origins.len == 0) continue;

        const path = try std.fs.path.resolve(allocator, &.{ options.project.root_dir, source.path });

        if (!std.mem.eql(u8, path, issue.path)) continue;

        const origin = frontend.project.resources.locate(source, issue.location.offset);
        const position = zx.source.locate(origin.source, origin.offset);

        return failure(allocator, .{ .path = origin.path, .location = .{ .offset = origin.offset, .line = position.line, .column = position.column }, .code = issue.code, .message = issue.message });
    }

    return failure(allocator, issue);
}

pub const execution = struct {
    pub fn snapshot(comptime Object: type, values: anytype) Object {
        var object: Object = undefined;

        inline for (@typeInfo(Object).@"struct".field_names) |name| {
            @field(object, name) = if (comptime @hasField(@TypeOf(values), name)) @field(values, name) else null;
        }

        return object;
    }
    pub fn run(comptime entry: type, backing: std.mem.Allocator, input: entry.Input, host: anytype) zx.Error!void {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        return entry.executeIn(scratch.allocator(), input, host) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => @import("frontend").project.executionError(err),
        };
    }
};

const InferencePhase = struct {
    const Frame = @import("project/history.zig").Frame;
    const registry = @import("store/registry.zig");
    const Error = zx.Error;
    const generated = @import("rx_options").generated_graph;

    pub const State = struct {
        allocator: std.mem.Allocator,
        backing: std.mem.Allocator,
        options: Options,
        cache: *frontend.project.ParseCache,
        inputs: *Inputs,
        frame: Frame = undefined,
        result: ?Module.Value = null,
        issue: ?target.Diagnostic = null,
        pub fn run(self: *State) std.mem.Allocator.Error!Module.Value {
            self.execute() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidSource => {
                    if (self.result) |result| return result;

                    return remap(self.allocator, self.options, self.issue.?);
                },
            };

            return self.result.?;
        }
        fn execute(self: *State) Error!void {
            const history = self.options.history;
            const previous = if (history) |record| record.previous != null else false;
            const bodies_only = if (history) |record| record.bodies_only else false;
            const stores = self.options.stores.len;

            if (comptime generated) {
                const entry = @import("generated_rx_execute_inference");
                const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

                const Native = struct {
                    state: *State,
                    store_0: *Store,
                    pub fn commit(native: *@This(), pending: anytype) Error!void {
                        const effect = pending.store_0 orelse return;
                        const state = native.state;

                        switch (effect.step) {
                            .Normalize => try state.normalize(),
                            .Restore => state.restore(),
                            .Derive => try state.derive(effect.signatures),
                            .Compile => try state.compile(),
                            .Publish => try state.publishStores(effect.retained),
                        }
                    }
                };

                const snapshot: std.meta.Child(Store) = .{ .step = .Normalize, .signatures = false, .retained = false };
                var store: Store = &snapshot;
                var host: Native = .{ .state = self, .store_0 = &store };

                return execution.run(entry, self.backing, &.{
                    .previous = previous,
                    .bodies_only = bodies_only,
                    .stores = stores,
                }, &host);
            }

            const retained = previous and bodies_only;

            try self.normalize();
            if (retained) self.restore() else try self.derive(previous and stores == 0);
            try self.compile();
            try self.publishStores(retained);
        }
        fn restore(self: *State) void {
            self.frame = self.options.history.?.previous.?.derived;
        }

        fn derive(self: *State, signatures: bool) Error!void {
            return @import("project/workflow/derive/host.zig").run(self.allocator, self.backing, &self.options, self.cache, self.inputs, &self.frame, &self.issue, signatures);
        }
        fn publishStores(self: *State, retained: bool) Error!void {
            const contract = &self.result.?.contract;
            contract.store_definitions = try registry.publish(self.allocator, self.frame.definitions, contract, retained);
        }

        fn normalize(self: *State) Error!void {
            self.options.sources = switch (try frontend.project.prepareSources(self.allocator, self.options.sources, self.options.project)) {
                .sources => |items| items,
                .diagnostic => |issue| {
                    const source = self.options.sources[issue.source_index.?];
                    const location = zx.source.locate(source.source, issue.span.start);

                    self.result = try failure(self.allocator, .{
                        .path = source.path,
                        .location = .{ .offset = issue.span.start, .line = location.line, .column = location.column },
                        .code = @tagName(issue.code),
                        .message = issue.message,
                    });

                    return error.InvalidSource;
                },
            };
        }
        fn compile(self: *State) Error!void {
            const result = try @import("project/mixed.zig").compile(self.allocator, self.backing, self.frame, self.options.modules, self.options.sources, self.options.exports, self.cache, self.options.history, self.inputs);

            if (result == .diagnostic) {
                self.issue = result.diagnostic;

                return error.InvalidSource;
            }

            self.result = result;
        }
    };
};
