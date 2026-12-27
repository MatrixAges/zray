const std = @import("std");
const zx = @import("zx");
const Index = @import("../../source_index.zig").Map;
const interface = @import("../../interface.zig");
const Claims = ImportIndex;
pub const State = enum(u8) { Fresh, Visiting, Done };
pub const Phase = enum { body, signature };

pub fn RouteView(comptime Input: type) type {
    return struct {
        const Self = @This();
        const Claim = @typeInfo(@FieldType(Input, "claim")).optional.child;
        const Bucket = @FieldType(Claim, "buckets");
        const NativeClaim = @typeInfo(@FieldType(Claim, "native")).optional.child;
        const TargetInput = @FieldType(Input, "target");
        const Interfaces = @FieldType(TargetInput, "interfaces");
        const Native = @FieldType(Interfaces, "native");
        const Rows = @FieldType(Native, "standard");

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
        pub fn bind(self: *Self, allocator: std.mem.Allocator, claims: *Claims, internal: []const interface.Native, scoped: []const interface.Native, externals: []const interface.External, item: anytype) zx.HostError!void {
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
                .standard = self.standard_rows,
                .scoped = self.local_rows,
                .name = item.path,
                .check_duplicates = true,
            };

            self.interfaces = .{
                .native = self.native,
                .external = self.legacy_rows,
                .function_import = item.kind == .function,
                .binding_count = item.nameCount(),
            };

            self.target = .{
                .path = item.path,
                .intrinsic = @import("../../function_import.zig").Intrinsic.specifier,
                .internal = self.internal_rows,
                .interfaces = self.interfaces,
                .standard_source = @import("../../standard_sources.zig").isSourceStandard(item.path),
            };

            self.input = .{ .target = self.target, .claim = null };

            const count = item.nameCount();

            if (item.exported or count == 0) return;

            if (comptime indexed) {
                const row = item.header.storage.imports[item.index];

                self.buckets = try claims.buckets(allocator, item.header.importBindingCount());
                self.bucket_view = .{ .values = self.buckets };

                self.claim = .{
                    .source = item.header.source,
                    .names = zx.columns.slice(@FieldType(Claim, "names"), item.header.storage.import_names),
                    .native = null,
                    .first = row.first,
                    .count = count,
                    .buckets = self.bucket_view,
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
                self.bucket_view = .{ .values = self.buckets };

                self.claim = .{
                    .source = "",
                    .names = &.{},
                    .native = self.native_claim,
                    .first = claims.claimed,
                    .count = count,
                    .buckets = self.bucket_view,
                    .capacity = self.buckets.len,
                };
            }

            self.input.claim = self.claim;
        }
        fn rows(column: *const zx.memory.TextColumn) Rows {
            return .{ .items = zx.columns.pointer(@FieldType(Rows, "items"), column), .length = column.count };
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
    const entry = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectExecuteLoad", "project_execute_load");

    const Cursor = struct {
        row: u64,
        base: u64,
        depth: u64,
        count: u64,
        child: ?u64,
    };

    const Header = union(enum) {
        native: zx.syntax.header.Native,
        indexed: @TypeOf(@as(*const @import("../../../frontend/module_result.zig").Indexed, undefined).header()),
    };
    project: *Project,
    phase: Phase,
    paths: std.heap.ArenaAllocator,
    base: usize,
    header: Header = undefined,
    cursor: Cursor = undefined,
    pub fn active(self: *Walk) *owner.LoadFrame {
        const frames = self.project.load_frames.items;

        return &frames[frames.len - 1];
    }
    pub fn run(project: *Project, index: usize, phase: Phase) zx.Error!void {
        const delivery = @import("../execution/delivery/frame.zig");
        var walk: Walk = .{ .project = project, .phase = phase, .paths = .init(project.scratch()), .base = project.load_frames.items.len };

        defer walk.paths.deinit();

        var arena = std.heap.ArenaAllocator.init(project.scratch());

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        var first: u64 = 0;
        var completed: ?u64 = null;
        var parents: []const u64 = &.{};
        var admitted = false;
        const LoadInput = entry.ValueInput;
        const Admit = @typeInfo(@FieldType(LoadInput, "admit")).optional.child;
        const CursorInput = @typeInfo(@FieldType(LoadInput, "cursor")).optional.child;

        while (!admitted or walk.cursor.depth > walk.base) {
            const admit_view: ?Admit = if (!admitted) .{ .states = std.mem.sliceAsBytes(project.load_states), .row = index, .depth = walk.base } else null;
            const cursor_view: ?CursorInput = if (admitted) .{ .row = walk.cursor.row, .base = walk.cursor.base, .depth = walk.cursor.depth, .count = walk.cursor.count, .child = walk.cursor.child, .parents = parents, .first = first, .completed = completed } else null;

            const effect = entry.executeCanonical(scratch.allocator(), .{
                .admit = admit_view,
                .cursor = cursor_view,
            }) catch |err| return owner.executionError(err);

            if (admitted) {
                first = effect.first;
                parents = effect.parents;
            }

            switch (effect.action) {
                .Cycle => return project.dependencyCycle(),
                .Depth => return project.dependencyDepth(),
                .Skip => break,
                .Push => {
                    const row: usize = if (!admitted) index else @intCast(effect.row.?);

                    project.load_states[row] = .Visiting;
                    _ = walk.paths.reset(.free_all);

                    try project.pushFrame(row);

                    walk.readCursor();

                    try walk.validateLocalPrefixes();

                    completed = null;
                    admitted = true;
                },
                .Resume => {
                    _ = try delivery.run(&walk, @intCast(effect.row.?), effect.completed);
                    completed = null;
                },
                .Visit => {
                    walk.cursor.child = try delivery.run(&walk, @intCast(effect.row.?), null);
                    completed = null;
                },
                .Close => {
                    try walk.finish();

                    if (effect.completed) |row| {
                        walk.readCursor();

                        completed = row;
                    } else break;
                },
            }
        }
    }
    fn readCursor(self: *Walk) void {
        const frame = self.active();

        self.project.current_source = frame.index;

        const count: u64 = switch (frame.parsed.result.*) {
            .native => |result| blk: {
                self.header = .{ .native = result.value.parsed.header() };

                break :blk self.header.native.importCount();
            },
            .indexed => |*result| blk: {
                self.header = .{ .indexed = result.header() };

                break :blk self.header.indexed.importCount();
            },
        };

        self.cursor = .{ .row = frame.index, .base = self.base, .depth = self.project.load_frames.items.len, .count = count, .child = null };
    }
    fn validateLocalPrefixes(self: *Walk) zx.Error!void {
        const count: usize = switch (self.header) {
            inline else => |header| header.prefixCount(),
        };

        if (count == 0) return;

        const frame = self.active();
        const project = self.project;
        const from = project.units[frame.index].path;
        const scope = frame.packageScope(project.options.package_scopes, from);
        const pkg_prefixes = scope.pathPrefixes(project.options.path_prefixes);
        const scratch = self.paths.allocator();
        const local_prefixes = try scratch.alloc(owner.LocalPrefix, count);
        const spans = try scratch.alloc(zx.Span, count);

        for (0..count) |i| {
            const prefix = switch (self.header) {
                inline else => |header| header.prefixAt(i),
            };

            local_prefixes[i] = .{ .name = prefix.name.text, .target = prefix.path };
            spans[i] = prefix.span;
        }

        try owner.validateLocalPrefixesWithSpans(project.allocator, local_prefixes, spans, pkg_prefixes, project.reporter, .{ .start = 0, .end = 0 });
    }
    fn finish(self: *Walk) zx.Error!void {
        const project = self.project;
        const frame = self.active();

        _ = self.paths.reset(.free_all);

        switch (frame.parsed.result.*) {
            .native => |result| try if (self.phase == .signature) project.finishSignature(frame, result.value.parsed) else project.finishInput(frame, result.value.parsed),
            .indexed => |*result| try if (self.phase == .signature) project.finishSignature(frame, result) else project.finishInput(frame, result),
        }

        project.load_states[frame.index] = .Done;

        frame.deinitScratch(project.scratch());

        _ = project.load_frames.pop();
    }
};

pub fn states(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error![]State {
    const result = try allocator.alloc(State, count);

    @memset(result, .Fresh);

    return result;
}

pub const ImportIndex = struct {
    const source_index = @import("../../source_index.zig");
    const Self = @This();

    state: union(enum) { empty, spans: []u64, names: source_index.Map } = .empty,
    claimed: usize = 0,
    pub fn buckets(self: *Self, allocator: std.mem.Allocator, count: usize) zx.HostError![]u64 {
        if (self.state == .empty) self.state = .{ .spans = try source_index.Fixed.bucketsFor(allocator, count) };

        return self.state.spans;
    }

    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        switch (self.state) {
            .empty => {},
            .spans => |s| allocator.free(s),
            .names => |n| n.deinit(allocator),
        }
    }
};
