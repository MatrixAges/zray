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
const SourceAction = if (enabled) @FieldType(Result(@import("generated_project_load_source")), "action") else enum { Descend, Bind, DeferSignature, SkipSignature, RejectRx, Missing, Cycle, Depth };

fn Result(comptime module: type) type {
    return std.meta.Child(module.Output);
}

pub const DeliveryRoute = if (enabled) @FieldType(Result(@import("generated_project_load_route")), "delivery") else void;

pub const DeliverySelection = struct {
    route: DeliveryRoute,
    target: Target.Route = .Invalid,
    native: ?*const interface.Native = null,
    legacy: ?u64 = null,
    duplicate: ?zx.ast.Name = null,
};

pub fn route(allocator: std.mem.Allocator, claims: *Claims, internal: []const interface.Native, scoped: []const interface.Native, externals: []const interface.External, item: anytype) std.mem.Allocator.Error!DeliverySelection {
    const indexed = @hasField(@TypeOf(item.header), "storage");

    if (comptime !indexed) {
        if (try claims.claim(allocator, item)) |duplicate| return .{ .route = .DuplicateBinding, .duplicate = duplicate };
    }

    const rule = @import("generated_project_load_route");
    const Input = std.meta.Child(rule.Input);
    const Claim = std.meta.Child(@typeInfo(@FieldType(Input, "claim")).optional.child);
    const standard = zx.memory.borrowTextColumn("specifier", @as([]const interface.Native, &interface.standard));
    const local = zx.memory.borrowTextColumn("specifier", scoped);
    const legacy = zx.memory.borrowTextColumn("specifier", externals);
    const names = zx.memory.borrowTextColumn("module", internal);
    var buckets: []u64 = &.{};
    var claim: ?Claim = null;
    var bucket_view: std.meta.Child(@FieldType(Claim, "buckets")) = undefined;

    if (comptime indexed) {
        const row = item.header.storage.imports[item.index];

        if (!row.exported and row.count != 0) {
            buckets = try claims.buckets(allocator, item.header.importBindingCount());
            bucket_view = .{ .values = buckets };

            claim = .{
                .source = item.header.source,
                .names = zx.columns.slice(@FieldType(Claim, "names"), item.header.storage.import_names),
                .first = row.first,
                .count = row.count,
                .buckets = &bucket_view,
                .capacity = buckets.len,
            };
        }
    }

    const input: Input = .{
        .target = &.{
            .path = item.path,
            .intrinsic = @import("../../intrinsic.zig").specifier,
            .internal = &.{ .items = @ptrCast(&names), .length = names.count },
            .interfaces = &.{
                .native = &.{
                    .standard = &.{ .items = @ptrCast(&standard), .length = standard.count },
                    .scoped = &.{ .items = @ptrCast(&local), .length = local.count },
                    .name = item.path,
                    .check_duplicates = true,
                },
                .external = &.{ .items = @ptrCast(&legacy), .length = legacy.count },
                .function_import = item.kind == .function,
                .binding_count = item.nameCount(),
            },
        },
        .claim = if (claim) |*view| view else null,
    };

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (claim) |view| {
        for (result.slots, 0..) |slot, offset| {
            buckets[@intCast(slot)] = view.first + offset + 1;
        }
    }

    if (result.duplicate) |offset| return .{
        .route = result.delivery,
        .duplicate = item.nameAt(@intCast(offset)),
    };

    const selected = if (result.interface) |choice| choice.native else null;

    const native = if (result.internal) |row|
        &internal[@intCast(row)]

    else if (selected) |match| switch (match.source) {
        .Standard => &interface.standard[@intCast(match.index)],
        .Scoped => &scoped[@intCast(match.index)],
    } else null;

    return .{
        .route = result.delivery,
        .target = result.route,
        .native = native,
        .legacy = if (result.interface) |choice| choice.external else null,
    };
}

pub const Walk = struct {
    const owner = @import("../../project.zig");
    const Project = owner.Project;
    const Inputs = @import("../../module_input.zig");
    const entry = @import("generated_project_execute_load");
    const StateView = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    const Effect = std.meta.Child(StateView);
    const Cursor = std.meta.Child(@typeInfo(@FieldType(Effect, "cursor")).optional.child);

    const Header = union(enum) {
        native: zx.syntax.header.Native,
        indexed: if (owner.ParseCache.indexed_enabled) @TypeOf(@as(Inputs.Indexed, undefined).header()) else void,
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
    pub fn run(project: *Project, index: usize, phase: Phase) zx.Error!void {
        const base = project.load_frames.items.len;
        var snapshot: Effect = .{ .action = .Push, .row = null, .first = 0, .completed = null, .cursor = null };
        var store: StateView = &snapshot;

        var walk: Walk = .{
            .project = project,
            .phase = phase,
            .paths = .init(project.arena.child_allocator),
            .base = base,
            .store_0 = &store,
            .snapshot = &snapshot,
        };

        defer walk.paths.deinit();

        var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);

        defer arena.deinit();

        const input: std.meta.Child(entry.Input) = .{
            .states = std.mem.sliceAsBytes(project.load_states),
            .row = index,
            .depth = base,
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

                self.readCursor(null);
            },
            .Resume => {
                _ = try delivery.run(self, @intCast(effect.row.?), effect.completed);
                self.cursor.first = effect.first;
                self.cursor.completed = null;
                self.snapshot.cursor = &self.cursor;
            },
            .Visit => {
                self.cursor.child = try delivery.run(self, @intCast(effect.row.?), null);
                self.cursor.first = effect.first;
                self.snapshot.cursor = &self.cursor;
            },
            .Close => {
                try self.finish();
                if (effect.completed) |row| self.readCursor(row);
            },
        }

        self.store_0.* = self.snapshot;
    }
    fn readCursor(self: *Walk, completed: ?u64) void {
        const frame = self.active();

        self.project.current_source = frame.index;

        const count: u64 = switch (frame.parsed.result.*) {
            .native => |result| count: {
                const input: Inputs.Native = .{ .value = result.value.parsed };
                const header = input.header();

                self.header = .{ .native = header };

                break :count header.importCount();
            },
            .indexed => |*result| if (owner.ParseCache.indexed_enabled) count: {
                const input: Inputs.Indexed = .{ .value = result };
                const header = input.header();

                self.header = .{ .indexed = header };

                break :count header.importCount();
            } else unreachable,
        };

        self.cursor = .{
            .row = frame.index,
            .base = self.base,
            .depth = self.project.load_frames.items.len,
            .count = count,
            .suspended = frame.suspended_import,
            .first = 0,
            .completed = completed,
            .child = null,
        };

        self.snapshot.cursor = &self.cursor;
    }

    fn finish(self: *Walk) zx.Error!void {
        const project = self.project;
        const frame = self.active();

        _ = self.paths.reset(.free_all);

        switch (frame.parsed.result.*) {
            .native => |result| try self.finishInput(frame, Inputs.Native{ .value = result.value.parsed }),
            .indexed => |*result| if (owner.ParseCache.indexed_enabled) try self.finishInput(frame, Inputs.Indexed{ .value = result }) else unreachable,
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

pub const Source = struct {
    path: []const u8,
    phase: Phase,
    function_import: bool,
    exported: bool,
    depth: usize,
    row: ?usize,
    import_row: usize,
    cursor: *u64,
};

const Plan = struct {
    action: SourceAction,
    index: ?usize = null,
};

pub fn source(index: *const Index, state_column: []State, request: Source) Plan {
    if (comptime enabled) {
        const generated = @import("generated_project_load_source");
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const Input = std.meta.Child(generated.Input);

        const input: Input = .{
            .path = request.path,
            .signature = request.phase == .signature,
            .function_import = request.function_import,
            .exported = request.exported,
            .depth = request.depth,
            .row = if (request.row) |row| row else null,
            .import_row = request.import_row,
            .keys = index.keys,
            .buckets = &.{ .values = index.buckets },
            .capacity = index.buckets.len,
            .states = std.mem.sliceAsBytes(state_column),
        };

        const plan = generated.executeIn(scratch.allocator(), &input) catch unreachable;

        if (plan.cursor) |value| request.cursor.* = value;

        return .{ .action = plan.action, .index = if (plan.index) |row| @intCast(row) else null };
    }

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
