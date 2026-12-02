const std = @import("std");
const zx = @import("zx");
const Index = @import("../../source_index.zig").Map;
const interface = @import("../../interface.zig");
const Target = @import("../target/host.zig");
const Claims = ImportIndex;
const enabled = @import("parser_options").generated_parser;
pub const State = enum(u8) { Fresh, Visiting, Done };
pub const Phase = enum { body, signature };
const Admission = enum { Push, Skip, Cycle, Depth };
const SourceAction = enum { Descend, Bind, DeferSignature, SkipSignature, RejectRx, Missing, Cycle, Depth };

pub fn RouteView(comptime Input: type) type {
    return struct {
        const Self = @This();
        const Claim = std.meta.Child(std.meta.Child(@FieldType(Input, "claim")));
        const Bucket = std.meta.Child(@FieldType(Claim, "buckets"));
        const NativeClaim = std.meta.Child(std.meta.Child(@FieldType(Claim, "native")));
        const TargetInput = std.meta.Child(@FieldType(Input, "target"));
        const Interfaces = std.meta.Child(@FieldType(TargetInput, "interfaces"));
        const Native = std.meta.Child(@FieldType(Interfaces, "native"));
        const Rows = std.meta.Child(@FieldType(Native, "standard"));

        standard: zx.memory.TextColumn,
        local: zx.memory.TextColumn,
        legacy: zx.memory.TextColumn,
        internal: zx.memory.TextColumn,
        standard_rows: Rows,
        local_rows: Rows,
        legacy_rows: Rows,
        internal_rows: Rows,
        buckets: []u64,
        claims: *Claims,
        pending_names: []const zx.ast.Name = &.{},
        names_column: zx.memory.TextColumn = undefined,
        native_claim: NativeClaim = undefined,
        bucket_view: Bucket = undefined,
        claim: Claim = undefined,
        native: Native,
        interfaces: Interfaces,
        target: TargetInput,
        input: Input,
        pub fn bind(self: *Self, allocator: std.mem.Allocator, claims: *Claims, internal: []const interface.Native, scoped: []const interface.Native, externals: []const interface.External, item: anytype) std.mem.Allocator.Error!void {
            const indexed = @hasField(@TypeOf(item.header), "storage");
            self.claims = claims;
            self.pending_names = &.{};
            self.standard = zx.memory.borrowTextColumn("specifier", @as([]const interface.Native, &interface.standard));
            self.local = zx.memory.borrowTextColumn("specifier", scoped);
            self.legacy = zx.memory.borrowTextColumn("specifier", externals);
            self.internal = zx.memory.borrowTextColumn("module", internal);
            self.standard_rows = rows(&self.standard);
            self.local_rows = rows(&self.local);
            self.legacy_rows = rows(&self.legacy);
            self.internal_rows = rows(&self.internal);

            self.native = .{
                .standard = &self.standard_rows,
                .scoped = &self.local_rows,
                .name = item.path,
                .check_duplicates = true,
            };

            self.interfaces = .{
                .native = &self.native,
                .external = &self.legacy_rows,
                .function_import = item.kind == .function,
                .binding_count = item.nameCount(),
            };

            self.target = .{
                .path = item.path,
                .intrinsic = @import("../../function_import.zig").Intrinsic.specifier,
                .internal = &self.internal_rows,
                .interfaces = &self.interfaces,
            };

            self.input = .{ .target = &self.target, .claim = null };

            const count = item.nameCount();

            if (item.exported or count == 0) return;

            if (comptime indexed) {
                const row = item.header.storage.imports[item.index];

                self.buckets = try claims.buckets(allocator, item.header.importBindingCount());

                self.claim = .{
                    .source = item.header.source,
                    .names = zx.columns.slice(@FieldType(Claim, "names"), item.header.storage.import_names),
                    .native = null,
                    .first = row.first,
                    .count = count,
                    .buckets = &self.bucket_view,
                    .capacity = self.buckets.len,
                };
            } else {
                if (claims.state == .empty) claims.state = .{ .names = try Index.init(allocator, item.header.importBindingCount()) };

                const index = &claims.state.names;

                self.pending_names = item.header.program.imports[item.index].names;
                self.names_column = zx.memory.borrowTextColumn("text", self.pending_names);

                self.native_claim = .{
                    .previous = index.keys[0..claims.claimed],
                    .current = zx.columns.pointer(@FieldType(NativeClaim, "current"), @as(*const zx.memory.TextColumn, &self.names_column)),
                };

                self.buckets = index.buckets;

                self.claim = .{
                    .source = "",
                    .names = &.{},
                    .native = &self.native_claim,
                    .first = claims.claimed,
                    .count = count,
                    .buckets = &self.bucket_view,
                    .capacity = self.buckets.len,
                };
            }

            self.bucket_view = .{ .values = self.buckets };
            self.input.claim = &self.claim;
        }
        fn rows(column: *const zx.memory.TextColumn) Rows {
            return .{ .items = @ptrCast(column), .length = column.count };
        }
        pub fn publish(self: *Self, slots: []const u64) void {
            if (slots.len == 0) return;

            const first: usize = @intCast(self.input.claim.?.first);

            if (self.pending_names.len != 0) {
                const index = &self.claims.state.names;

                for (self.pending_names[0..slots.len], index.keys[first..][0..slots.len]) |name, *key| key.* = name.text;

                self.claims.claimed += slots.len;
            }

            for (slots, first..) |slot, index| self.buckets[@intCast(slot)] = index + 1;
        }
    };
}

pub const Walk = struct {
    const owner = @import("../../project.zig");
    const Project = owner.Project;
    const entry = @import("generated_project_execute_load");
    pub const StateView = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    pub const Effect = std.meta.Child(StateView);
    const Cursor = std.meta.Child(@typeInfo(@FieldType(Effect, "cursor")).optional.child);

    const Header = union(enum) {
        native: zx.syntax.header.Native,
        indexed: if (owner.ParseCache.indexed_enabled) @TypeOf(@as(*const @import("../../../frontend/module_result.zig").Indexed, undefined).header()) else void,
    };
    project: *Project,
    phase: Phase,
    paths: std.heap.ArenaAllocator,
    base: usize,
    header: Header = undefined,
    cursor: Cursor = undefined,
    store_0: *StateView,
    snapshot: *Effect,
    pub fn active(self: *Walk) *owner.LoadFrame {
        const frames = self.project.load_frames.items;

        return &frames[frames.len - 1];
    }
    pub fn init(project: *Project, phase: Phase, snapshot: *Effect, state: *StateView) Walk {
        snapshot.* = .{ .action = .Push, .row = null, .first = 0, .completed = null, .cursor = null, .parents = &.{} };
        state.* = snapshot;

        return .{
            .project = project,
            .phase = phase,
            .paths = .init(project.arena.child_allocator),
            .base = project.load_frames.items.len,
            .store_0 = state,
            .snapshot = snapshot,
        };
    }
    pub fn run(project: *Project, index: usize, phase: Phase) zx.Error!void {
        var snapshot: Effect = undefined;
        var state: StateView = undefined;
        var walk = init(project, phase, &snapshot, &state);

        defer walk.paths.deinit();

        var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);

        defer arena.deinit();

        const input: std.meta.Child(entry.Input) = .{
            .states = std.mem.sliceAsBytes(project.load_states),
            .row = index,
            .depth = walk.base,
        };

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        entry.executeIn(scratch.allocator(), &input, &walk) catch |err| return owner.executionError(err);
    }
    pub fn commit(self: *Walk, pending: anytype) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const delivery = @import("../execution/delivery/frame.zig");

        self.snapshot.* = effect.*;

        switch (effect.action) {
            .Cycle => return self.project.dependencyCycle(),
            .Depth => return self.project.dependencyDepth(),
            .Push => {
                const row: usize = @intCast(effect.row.?);
                self.project.load_states[row] = .Visiting;
                _ = self.paths.reset(.free_all);

                try self.project.pushFrame(row);

                self.readCursor();
            },
            .Resume => {
                _ = try delivery.run(self, @intCast(effect.row.?), effect.completed);
                self.snapshot.cursor = &self.cursor;
            },
            .Visit => {
                self.cursor.child = try delivery.run(self, @intCast(effect.row.?), null);
                self.snapshot.cursor = &self.cursor;
            },
            .Close => {
                try self.finish();
                if (effect.completed != null) self.readCursor();
            },
        }

        self.store_0.* = self.snapshot;
    }
    fn readCursor(self: *Walk) void {
        const frame = self.active();

        self.project.current_source = frame.index;

        const count: u64 = switch (frame.parsed.result.*) {
            .native => |result| count: {
                const header = result.value.parsed.header();

                self.header = .{ .native = header };

                break :count header.importCount();
            },
            .indexed => |*result| if (owner.ParseCache.indexed_enabled) count: {
                const header = result.header();

                self.header = .{ .indexed = header };

                break :count header.importCount();
            } else unreachable,
        };

        self.cursor = .{
            .row = frame.index,
            .base = self.base,
            .depth = self.project.load_frames.items.len,
            .count = count,
            .child = null,
        };

        self.snapshot.cursor = &self.cursor;
    }

    fn finish(self: *Walk) zx.Error!void {
        const project = self.project;
        const frame = self.active();

        _ = self.paths.reset(.free_all);

        switch (frame.parsed.result.*) {
            .native => |result| try self.finishInput(frame, result.value.parsed),
            .indexed => |*result| if (owner.ParseCache.indexed_enabled) try self.finishInput(frame, result) else unreachable,
        }

        project.load_states[frame.index] = .Done;

        frame.deinitScratch(project.arena.child_allocator);

        _ = project.load_frames.pop();
    }
    fn finishInput(self: *Walk, frame: *owner.LoadFrame, input: anytype) zx.Error!void {
        return switch (self.phase) {
            .signature => self.project.finishSignature(frame, input),
            .body => self.project.finishInput(frame, input),
        };
    }
};

pub fn states(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error![]State {
    const result = try allocator.alloc(State, count);

    @memset(result, .Fresh);

    return result;
}

pub fn admit(state_column: []State, row: usize, depth: usize) Admission {
    return switch (state_column[row]) {
        .Done => .Skip,
        .Visiting => .Cycle,
        .Fresh => accepted: {
            if (depth >= 256) break :accepted .Depth;

            state_column[row] = .Visiting;

            break :accepted .Push;
        },
    };
}

pub fn complete(state_column: []State, row: usize, depth: usize) ?usize {
    state_column[row] = .Done;

    return if (depth > 1) row else null;
}

const Plan = struct {
    action: SourceAction,
    index: ?usize = null,
};

pub fn source(index: *const Index, state_column: []State, request: anytype) Plan {
    if (std.mem.endsWith(u8, request.path, ".rx")) {
        if (request.phase != .signature) return .{ .action = .RejectRx };

        return .{ .action = if (request.function_import and !request.exported) .SkipSignature else .DeferSignature };
    }

    const row = request.row orelse index.get(request.path) orelse return .{ .action = .Missing };

    if (row >= state_column.len) return .{ .action = .Missing };

    return switch (admit(state_column, row, request.depth)) {
        .Push => suspended: {
            request.cursor.* = request.import_row;

            break :suspended .{ .action = .Descend, .index = row };
        },
        .Skip => .{ .action = .Bind, .index = row },
        .Cycle => .{ .action = .Cycle },
        .Depth => .{ .action = .Depth },
    };
}

pub const ImportIndex = struct {
    const source_index = @import("../../source_index.zig");
    const Self = @This();

    const Registry = if (enabled) union(enum) {
        empty,
        spans: []u64,
        names: source_index.Map,
    } else union(enum) {
        empty,
        names: source_index.Map,
    };
    state: Registry = .empty,
    claimed: usize = 0,
    pub fn claim(self: *Self, allocator: std.mem.Allocator, item: anytype) std.mem.Allocator.Error!?zx.ast.Name {
        const count = item.nameCount();

        if (item.exported or count == 0) return null;
        if (self.state == .empty) self.state = .{ .names = try source_index.Map.init(allocator, item.header.importBindingCount()) };

        for (0..count) |offset| {
            const name = item.nameAt(offset);

            if (!self.state.names.claim(self.claimed, name.text)) return name;

            self.claimed += 1;
        }

        return null;
    }
    pub fn buckets(self: *Self, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error![]u64 {
        if (self.state == .empty) self.state = .{ .spans = try @import("../../source_index.zig").Fixed.bucketsFor(allocator, count) };

        return self.state.spans;
    }
    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        if (comptime enabled) {
            if (self.state == .spans) {
                allocator.free(self.state.spans);

                return;
            }
        }

        if (self.state == .names) self.state.names.deinit(allocator);
    }
};
