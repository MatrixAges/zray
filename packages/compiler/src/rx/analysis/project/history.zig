//! What one mixed analysis leaves for the next. Modules are linked in dependency order into append-only shared tables,
//! so a later analysis that reaches a module with the tables exactly as the earlier one had them, and whose source and
//! dependencies are unchanged, appends the same rows: it copies them instead of analyzing the module again. The rows
//! keep pointing into the earlier analysis, so its memory, its inputs and every parse result it used must outlive the
//! later one.
//!
//! When every changed ZX source differs only inside its function body, the source graph, signatures and RX
//! constraints cannot differ either, so the later analysis also takes the `Frame` the earlier one derived.
const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const frontend = @import("frontend");
const Graph = @import("source_graph/model.zig").Graph;
const Types = frontend.project.artifact.type_link.Table;
const generated = @import("rx_options").generated_graph;
pub const OriginStorage = @FieldType(@FieldType(Types, "origins"), "items");
pub const OriginTable = @typeInfo(@TypeOf(OriginStorage.view)).@"fn".return_type.?;
pub const Word = extern struct { value: usize };
const source_fields = .{ .paths = "path", .texts = "source" };

/// What an analysis derives from everything but the ZX function bodies.
pub const Frame = struct {
    stores: []const @import("rx").ModuleSource = &.{},
    modules: []const @import("rx").ModuleSource,
    dependencies: Graph,
    export_roots: []const usize,
    definitions: []@import("../store.zig").Definition,
    loaded: @import("prepare.zig").Loaded,
    signatures: frontend.project.signature_project.Data,
    signature_indices: []const i64,
    resolved: @import("signatures.zig").Table,
    types: ir.TypeTable,
};

/// The shared tables' extent at one point of an analysis.
pub const Checkpoint = extern struct {
    pub const type_count = @typeInfo(ir.TypeStorage).@"struct".field_names.len;
    pub const origin_count = @typeInfo(OriginStorage).@"struct".field_names.len;
    pub const function_slot = type_count + origin_count;
    pub const stride = function_slot + 4;
    words: [stride]usize,
    pub fn Tables(comptime ABI: type) type {
        return struct {
            const TypeColumns = std.meta.Child(@FieldType(ABI, "types"));
            const OriginColumns = std.meta.Child(@FieldType(ABI, "origins"));
            types: TypeColumns,
            origins: OriginColumns,
            pub fn init(types: ir.TypeTable, origins: OriginTable) @This() {
                return .{
                    .types = borrowColumns(TypeColumns, types),
                    .origins = borrowColumns(OriginColumns, origins),
                };
            }
            pub fn view(self: *const @This()) ABI {
                return .{ .types = &self.types, .origins = &self.origins };
            }
        };
    }
    fn borrowColumns(comptime ABI: type, table: anytype) ABI {
        var result: ABI = undefined;

        inline for (@typeInfo(ABI).@"struct".field_names) |name| {
            const column = @field(table, name);

            @field(result, name) = if (comptime std.meta.Elem(@TypeOf(column)) == u32) std.mem.sliceAsBytes(column) else column;
        }

        return result;
    }
    pub fn start(target: *Checkpoint, state: *const @import("mixed/state.zig"), previous: ?*const Retained, shape: *const [32]u8) std.mem.Allocator.Error!bool {
        const rule = @import("generated_rx_mixed_history_start");
        const Input = std.meta.Child(rule.Input);
        const Capture = std.meta.Child(@FieldType(Input, "capture"));
        const Earlier = std.meta.Child(std.meta.Child(@FieldType(Input, "earlier")));
        const Columns = Tables(std.meta.Child(@FieldType(Capture, "tables")));
        const live = Columns.init(state.types.items.view(), state.types.origins.items.view());
        const retained = if (previous) |saved| Columns.init(saved.types, saved.origins) else undefined;
        const capture: Capture = .{ .tables = &live.view(), .extent = &extent(std.meta.Child(@FieldType(Capture, "extent")), state) };
        const graph = &state.graph;
        const earlier = if (previous) |saved| &saved.derived.dependencies else null;
        const words = if (previous) |saved| zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(Word, std.mem.sliceAsBytes(saved.boundaries))) else undefined;
        const before = if (earlier) |value| value.modules.items(.path) else &.{};
        const after = graph.modules.items(.path);
        var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer arena.deinit();

        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const result = rule.executeIn(scratch.allocator(), &.{
            .capture = &capture,
            .earlier = if (previous) |saved| &Earlier{
                .inputs = &.{ .earlier = &saved.shape, .current = shape, .earlier_count = before.len, .current_count = after.len },
                .checkpoints = &.{ .tables = &retained.view(), .words = @ptrCast(&words), .stride = stride },
                .graph = &.{ .earlier_order = std.mem.sliceAsBytes(earlier.?.order), .current_order = std.mem.sliceAsBytes(graph.order), .earlier_paths = before, .current_paths = after, .shared_paths = before.ptr == after.ptr },
                .functions = &frontend.compare_ir.range(std.meta.Child(@FieldType(Earlier, "functions")), &saved.functions, &state.functions, 0, 0),
            } else null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        target.publish(result.checkpoint);

        return result.aligned;
    }

    pub fn extent(comptime ABI: type, state: *const @import("mixed/state.zig")) ABI {
        return .{ .functions = state.functions.count(), .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len, .libraries = state.libraries.count() };
    }
    pub fn publish(target: *Checkpoint, words: []const u64) void {
        for (&target.words, words) |*slot, value| slot.* = @intCast(value);
    }

    fn checkColumnOrder(comptime Storage: type, comptime expected: []const []const u8) void {
        const names = @typeInfo(Storage).@"struct".field_names;

        for (names, expected) |name, column| {
            if (!std.mem.eql(u8, name, column)) @compileError("mixed history columns must follow the checkpoint word order");
        }
    }

    comptime {
        // Checkpoint words and replay transfers use the order declared in snapshot.zx.
        checkColumnOrder(ir.TypeStorage, &.{ "kinds", "first", "second", "labels", "children", "field_types", "field_names", "names" });
        checkColumnOrder(OriginStorage, &.{ "ids", "kinds", "owners", "members", "names" });
    }
};

/// Owned SHA-256 data, indexed by source graph row.
pub const SourceDigests = struct {
    data: []const u8 = &.{},
    present: []const bool = &.{},
};

/// One finished analysis: its tables and, for each source graph module, where its rows start and end.
pub const Retained = struct {
    frame: [32]u8,
    shape: [32]u8,
    /// The inputs the analysis read: the selected RX modules and every source.
    modules: []const @import("rx").ModuleSource,
    sources: []const frontend.project.Source,
    derived: Frame,
    /// Each module's source digest.
    digests: SourceDigests,
    /// The initial extent, followed by each scheduled module's ending extent in dependency order.
    boundaries: []const Checkpoint,
    finished: @import("mixed/state.zig").Finished,
    types: ir.TypeTable,
    origins: OriginTable,
    functions: ir.FunctionTable,
};

/// An RX module's source digest, listed by path.
pub const Digest = struct { path: []const u8, digest: [32]u8 };

/// Carries one analysis to the next.
pub const History = struct {
    /// Everything the analysis reads besides ZX sources: RX sources, entries, packages and interfaces.
    frame: [32]u8,
    /// The frame without the RX sources' texts: an analysis with the same shape reuses each RX module whose own text,
    /// dependencies and resolved signature are unchanged.
    shape: [32]u8 = @splat(0),
    /// The digests of the RX sources, ordered by path.
    rx_digests: []const Digest = &.{},
    previous: ?Retained = null,
    /// Set by an analysis that succeeds, for the caller to pass on as `previous`.
    next: ?Retained = null,
    reused: usize = 0,
    analyzed: usize = 0,
    /// Set by the caller when `bodiesOnly` holds, so the analysis takes the earlier `Frame`.
    bodies_only: bool = false,
    /// Set when the analysis takes the earlier signatures, which then outlive it.
    signatures_reused: bool = false,
    pub fn exceedsBudget(capacities: []const u64) bool {
        if (comptime @import("rx_options").generated_graph) {
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return @import("generated_rx_history_budget").executeValue(empty.allocator(), capacities) catch unreachable;
        }

        const seed_retained_limit = 3 << 30;
        var available: u64 = seed_retained_limit;

        for (capacities) |capacity| {
            if (capacity > available) return true;

            available -= capacity;
        }

        return false;
    }

    pub fn borrowsPrevious(self: *const History) bool {
        if (comptime @import("rx_options").generated_graph) {
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return @import("generated_rx_history_borrows").executeValue(empty.allocator(), &.{
                .modules = self.reused,
                .frame = self.bodies_only,
                .signatures = self.signatures_reused,
            }) catch unreachable;
        }

        return false;
    }

    /// Whether `sources` differ from the earlier analysis's only inside ZX function bodies: the same files, and each
    /// changed one identical up to and including its body's opening brace. Nothing may follow a body, so the rest of
    /// such a file is that body.
    pub fn bodiesOnly(self: *const History, sources: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
        if (comptime !generated) return false;

        const earlier = if (self.previous) |*value| value else return false;

        return checkBodyEdits(self, earlier, sources, cache);
    }

    /// The earlier analysis's signatures when they hold again: the same shape, the same ZX sources, and `entries`, the
    /// modules signed, in the same order. An edit to RX sources alone keeps them.
    pub fn signatures(self: *const History, sources: []const frontend.project.Source, graph: *const Graph, entries: []const u64) ?frontend.project.signature_project.Data {
        const earlier = if (self.previous) |*value| value else return null;

        return if (sameSignatures(self, earlier, sources, graph, entries)) earlier.derived.signatures else null;
    }
};

fn checkBodyEdits(history: *const History, earlier: *const Retained, current: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
    const rule = @import("generated_rx_history_body_edits");
    const Input = std.meta.Child(rule.Input);
    const Pair = std.meta.Child(@FieldType(Input, "sources"));
    const View = std.meta.Child(@FieldType(Pair, "earlier"));
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    const Snapshot = std.meta.Child(Store);
    const before = zx.memory.borrowReadFields(source_fields, earlier.sources);
    const after = zx.memory.borrowReadFields(source_fields, current);
    var snapshot: Snapshot = .{ .row = 0, .opening = null };
    var store: Store = &snapshot;
    var arena = std.heap.ArenaAllocator.init(cache.allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const Host = struct {
        cache: *frontend.project.ParseCache,
        paths: []const []const u8,
        sources: []const frontend.project.Source,
        store_0: *Store,
        snapshot: *Snapshot,
        pub fn commit(self: *@This(), pending: rule.zx_pending) std.mem.Allocator.Error!void {
            const effect = pending.store_0 orelse return;
            const row: usize = @intCast(effect.row);
            const parsed = try self.cache.getModule(self.sources[row].source, self.paths[row]);

            self.snapshot.* = .{ .row = effect.row, .opening = parsed.bodyStart() };
        }
    };

    var host: Host = .{
        .cache = cache,
        .paths = earlier.derived.dependencies.modules.items(.path)[0..earlier.sources.len],
        .sources = current,
        .store_0 = &store,
        .snapshot = &snapshot,
    };

    const input: Input = .{
        .identity = &.{
            .earlier = &earlier.frame,
            .current = &history.frame,
        },
        .sources = &.{
            .earlier = &before.bind(View),
            .current = &after.bind(View),
        },
    };

    return rule.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };
}

fn sameSignatures(history: *const History, earlier: *const Retained, sources: []const frontend.project.Source, after: *const Graph, rows: []const u64) bool {
    const before = &earlier.derived.dependencies;
    const earlier_paths = before.modules.items(.path)[0..before.sources.zx_count];
    const current_paths = after.modules.items(.path)[0..after.sources.zx_count];
    const rule = @import("generated_rx_history_signatures");
    const Input = std.meta.Child(rule.Input);
    const Pair = std.meta.Child(@FieldType(Input, "sources"));
    const View = std.meta.Child(@FieldType(Pair, "earlier"));
    const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(Word, std.mem.sliceAsBytes(before.order)));
    const old_sources = zx.memory.borrowReadFields(source_fields, earlier.sources);
    const new_sources = zx.memory.borrowReadFields(source_fields, sources);
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return rule.executeIn(scratch.allocator(), &.{
        .inputs = &.{
            .earlier = &earlier.shape,
            .current = &history.shape,
        },
        .entries = &.{
            .earlier_order = @ptrCast(&order),
            .earlier_paths = earlier_paths,
            .current_paths = current_paths,
            .current_rows = rows,
        },
        .sources = &.{
            .earlier = &old_sources.bind(View),
            .current = &new_sources.bind(View),
        },
    }) catch unreachable;
}

pub const DigestPublication = struct {
    const memory = @import("zx").memory;
    const project = @import("frontend").project;

    pub fn collect(allocator: std.mem.Allocator, cache: *const project.ParseCache, graph: *const Graph, sources: []const project.Source, rx_digests: []const Digest, retained: ?*const Retained) std.mem.Allocator.Error!SourceDigests {
        const rule = @import("generated_rx_history_digest_source");
        const Input = std.meta.Child(rule.Input);
        const Borrowed = std.meta.Child(@typeInfo(@FieldType(Input, "retained")).optional.child);
        const entries = &cache.entries;
        const digests = memory.borrowReferenceColumn("digest", entries.values.items);
        const names = memory.borrowTextColumn("path", rx_digests);
        const current = memory.borrowTextColumn("source", sources);
        const earlier = if (retained) |previous| memory.borrowTextColumn("source", previous.sources) else undefined;

        const borrowed: Borrowed = if (retained) |previous| .{
            .earlier = @ptrCast(&earlier),
            .current = @ptrCast(&current),
            .data = previous.digests.data,
            .present = previous.digests.present,
        } else undefined;

        const input: Input = .{
            .cache = &.{
                .keys = entries.keys.items,
                .buckets = @ptrCast(&entries.buckets),
                .capacity = entries.buckets.len,
                .digests = @ptrCast(&digests),
            },
            .paths = graph.modules.items(.path),
            .zx_count = graph.sources.zx_count,
            .rx_end = graph.sources.rx_end,
            .rx_digests = &.{
                .paths = @ptrCast(&names),
                .count = rx_digests.len,
                .bytes = std.mem.sliceAsBytes(rx_digests),
                .first = @offsetOf(Digest, "digest"),
                .stride = @sizeOf(Digest),
            },
            .retained = if (retained != null) &borrowed else null,
        };

        const result = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .data = result.data, .present = result.present };
    }
};

pub const Resident = struct {
    const memory = zx.memory;
    const Source = frontend.project.Source;
    const Error = std.mem.Allocator.Error;
    const rule = @import("generated_rx_history_parent");
    const Input = std.meta.Child(rule.Input);
    pub const Selection = struct { parent_count: usize = 0, rx_only: bool = false, same_input: bool = false };

    pub const Publication = struct {
        restore: bool,
        parent_count: usize,
        release_history: bool,
        slots: usize,
        edits: ?[]const u64,
    };
    /// Returns the latest prefix with this fingerprint.
    pub fn exact(epochs: anytype, fingerprint: *const [32]u8) usize {
        if (comptime !generated) return @import("history/resident/seed.zig").exact(epochs, fingerprint);

        const rows = memory.borrowReadColumn([32]u8, "fingerprint", epochs);
        var bytes: [512]u8 = undefined;
        var empty = std.heap.FixedBufferAllocator.init(&bytes);

        const result = rule.executeIn(empty.allocator(), &.{
            .fingerprints = &.{ .count = epochs.len, .rows = @ptrCast(&rows), .current = fingerprint },
            .select = null,
            .commit = null,
            .capacity = null,
        }) catch unreachable;

        return @intCast(result.exact.?);
    }
    pub fn select(epochs: anytype, frame: *const [32]u8, shape: *const [32]u8, digests: []const Digest, sources: []const Source) Selection {
        if (epochs.len == 0) return .{};

        if (comptime !generated) {
            const latest = &epochs[epochs.len - 1];
            const same = @import("history/resident/seed.zig").sameInput(latest, frame, shape, digests, sources);

            return .{ .parent_count = epochs.len, .same_input = same };
        }

        const Request = std.meta.Child(std.meta.Child(@FieldType(Input, "select")));
        const Pair = std.meta.Child(@FieldType(Request, "sources"));
        const View = std.meta.Child(@FieldType(Pair, "earlier"));
        const latest = &epochs[epochs.len - 1];
        const earlier = latest.snapshot.sources;
        const before = memory.borrowReadFields(source_fields, earlier);
        const after = memory.borrowReadFields(source_fields, sources);
        const old_rx_paths = memory.borrowTextColumn("path", latest.rx_digests);
        const new_rx_paths = memory.borrowTextColumn("path", digests);
        const earlier_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", latest.rx_digests);
        const current_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", digests);
        const frames = memory.borrowNestedColumn([32]u8, &.{ "snapshot", "frame" }, epochs);
        const edits = memory.borrowOptionalListColumn("edited_rx", null, epochs);

        const input: Request = .{
            .shape = &.{ .earlier = &latest.snapshot.shape, .current = shape },
            .paths = &.{ .earlier = @ptrCast(&old_rx_paths), .current = @ptrCast(&new_rx_paths) },
            .sources = &.{
                .earlier = &before.bind(View),
                .current = &after.bind(View),
            },
            .epochs = &.{ .frames = @ptrCast(&frames), .edits = @ptrCast(&edits), .count = epochs.len },
            .digests = &.{ .earlier = @ptrCast(&earlier_digests), .current = @ptrCast(&current_digests), .width = @sizeOf(@FieldType(Digest, "digest")) },
            .frame = frame,
        };

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const result = rule.executeIn(scratch.allocator(), &.{
            .select = &input,
            .fingerprints = null,
            .commit = null,
            .capacity = null,
        }) catch unreachable;

        const found = result.selection.?;

        return .{ .parent_count = @intCast(found.parent_count), .rx_only = found.rx_only, .same_input = found.same_input };
    }
    pub fn publication(allocator: std.mem.Allocator, selected: Selection, borrowed: bool, previous: []const Digest, current: []const Digest) Error!Publication {
        if (comptime !generated) return .{
            .restore = selected.same_input,
            .parent_count = if (selected.same_input) selected.parent_count else 0,
            .release_history = !selected.same_input,
            .slots = if (selected.same_input) selected.parent_count else 1,
            .edits = null,
        };

        const earlier = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", previous);
        const after = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", current);

        const request: std.meta.Child(std.meta.Child(@FieldType(Input, "commit"))) = .{
            .selection = &.{ .parent_count = selected.parent_count, .rx_only = selected.rx_only, .same_input = selected.same_input, .borrows_previous = borrowed },
            .digests = &.{ .earlier = @ptrCast(&earlier), .current = @ptrCast(&after), .width = @sizeOf(@FieldType(Digest, "digest")) },
        };

        const result = rule.executeIn(allocator, &.{
            .commit = &request,
            .select = null,
            .fingerprints = null,
            .capacity = null,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };

        const plan = result.publication.?;

        return .{
            .restore = plan.action.restore,
            .parent_count = @intCast(plan.action.parent_count),
            .release_history = plan.action.release_history,
            .slots = @intCast(plan.action.slots),
            .edits = plan.edits,
        };
    }
    pub fn capacity(parent: u64, analysis: usize, inputs: usize) u64 {
        if (comptime !generated) return parent + analysis + inputs;

        var scratch: [512]u8 = undefined;
        var local = std.heap.FixedBufferAllocator.init(&scratch);

        const result = rule.executeIn(local.allocator(), &.{
            .capacity = &.{ .parent = parent, .analysis = analysis, .inputs = inputs },
            .select = null,
            .fingerprints = null,
            .commit = null,
        }) catch unreachable;

        return result.capacity.?;
    }
};
