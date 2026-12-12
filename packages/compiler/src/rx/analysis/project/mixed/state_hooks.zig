const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Zx = @import("zx.zig");
const State = @import("state.zig");
const Source = frontend.project.artifact.source_link;
const AppState = @import("../../app_state.zig");
const ParseOutput = @FieldType(@FieldType(frontend.project.ParseCache.ModuleResult, "indexed"), "output");
const ExprKind = @FieldType(std.meta.Elem(@FieldType(@FieldType(ParseOutput, "expressions"), "nodes")), "kind");
const StatementKind = @FieldType(std.meta.Elem(@FieldType(@FieldType(ParseOutput, "blocks"), "statements")), "kind");
const PatternKind = @FieldType(std.meta.Elem(@FieldType(@FieldType(ParseOutput, "blocks"), "names")), "kind");

const UsedSlice = struct {
    slice: *const AppState.Slice,
    has_read: bool = false,
    has_write: bool = false,
    first_write_span: ?zx.Span = null,
};

const Hook = struct {
    used_idx: usize,
    field_path: []const []const u8,
    value_name: ?[]const u8,
    setter_name: ?[]const u8,
    stmt_idx: usize,
    span: zx.Span,
};

const SetterCall = struct {
    hook_idx: usize,
    arg_node: usize,
    span: zx.Span,
};

pub fn compile(
    state: *State,
    cache: *frontend.project.ParseCache,
    index: usize,
    prepared: Zx.Prepared,
    destination: State.Finished.Destination,
) State.Error!void {
    state.owner = index;
    const temp = state.scratch.allocator();
    var scratch = zx.Arena.init(temp);

    defer scratch.deinit();

    const output: ParseOutput = switch (prepared.parsed.*) {
        .native => |native| native.value.parsed.output,
        .indexed => |indexed| indexed.output,
    };

    const src = prepared.source;

    var analyzer = Analyzer{
        .state = state,
        .temp = temp,
        .index = index,
        .src = src,
        .out = &output,
        .prepared = &prepared,
    };

    try analyzer.run();

    const lowered_src = try analyzer.emit();
    var lowered_parsed = try frontend.parseModule(temp, lowered_src, state.graph.modules.items(.path)[index]);

    defer lowered_parsed.deinit();

    if (lowered_parsed.diagnostic()) |issue| {
        return Zx.diagnostic(state, lowered_src, issue);
    }

    var active_count: usize = 0;

    for (analyzer.used.items) |u| {
        if (u.has_read or u.has_write) active_count += 1;
    }

    const store_bindings = try temp.alloc(std.meta.Child(@FieldType(frontend.Context, "stores")), active_count);
    var slot: usize = 0;

    for (analyzer.used.items, 0..) |u, u_idx| {
        if (!u.has_read and !u.has_write) continue;

        store_bindings[slot] = .{
            .handle = try std.fmt.allocPrint(temp, "$__state_{d}", .{u_idx}),
            .path = u.slice.identity,
            .type_id = u.slice.state_type,
            .readable = u.has_read,
            .writable = u.has_write,
        };

        slot += 1;
    }

    var filtered_prepared = prepared;
    filtered_prepared.source = lowered_src;
    filtered_prepared.parsed = &lowered_parsed;
    filtered_prepared.checked = true;
    filtered_prepared.bindings.functions = try filterUseStateBindings(temp, prepared.bindings.functions);

    const outcome = try Zx.analyze(state, temp, temp, &scratch, true, filtered_prepared, store_bindings);

    if (outcome == .diagnostic) {
        return Zx.diagnostic(state, lowered_src, outcome.diagnostic);
    }

    try Zx.link(state, outcome.analyzed, destination);

    Zx.releaseSyntax(state, cache, index);
}

fn filterUseStateBindings(alloc: std.mem.Allocator, bindings: []const frontend.project.FunctionImport) ![]const frontend.project.FunctionImport {
    var keep: usize = 0;

    for (bindings) |b| {
        if (b.intrinsic != .useState) keep += 1;
    }

    if (keep == bindings.len) return bindings;

    const out = try alloc.alloc(frontend.project.FunctionImport, keep);
    var pos: usize = 0;

    for (bindings) |b| {
        if (b.intrinsic != .useState) {
            out[pos] = b;
            pos += 1;
        }
    }

    return out;
}

fn appendFmt(out: *std.ArrayList(u8), alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, fmt, args));
}

const Analyzer = struct {
    state: *State,
    temp: std.mem.Allocator,
    index: usize,
    src: []const u8,
    out: *const ParseOutput,
    prepared: *const Zx.Prepared,
    used: std.ArrayList(UsedSlice) = .empty,
    hooks: std.ArrayList(Hook) = .empty,
    setter_stmts: std.AutoHashMapUnmanaged(usize, SetterCall) = .{},
    write_used_idx: ?usize = null,
    shadows: std.ArrayList([]const u8) = .empty,
    fn sliceSpan(self: *const Analyzer, sp: anytype) []const u8 {
        return self.src[@intCast(sp.start)..@intCast(sp.end)];
    }
    fn toSpan(sp: anytype) zx.Span {
        return .{ .start = @intCast(sp.start), .end = @intCast(sp.end) };
    }
    fn fail(self: *const Analyzer, sp: anytype, code: []const u8, message: []const u8) State.Error {
        const loc = zx.source.locate(self.src, @intCast(sp.start));

        return self.state.reject(.{ .offset = @intCast(sp.start), .line = loc.line, .column = loc.column }, code, message);
    }
    fn isShadowed(self: *const Analyzer, name: []const u8) bool {
        for (self.shadows.items) |item| {
            if (std.mem.eql(u8, item, name)) return true;
        }

        return false;
    }
    fn isUseState(self: *const Analyzer, name: []const u8) bool {
        if (self.isShadowed(name)) return false;

        for (self.prepared.bindings.use_state_names) |alias| {
            if (std.mem.eql(u8, alias, name)) return true;
        }

        return false;
    }
    fn findStateImport(self: *const Analyzer, name: []const u8) ?usize {
        if (self.isShadowed(name)) return null;

        for (self.prepared.bindings.state_imports, 0..) |imp, idx| {
            if (std.mem.eql(u8, imp.local_name, name)) return idx;
        }

        return null;
    }
    fn findHookBySetter(self: *const Analyzer, name: []const u8) ?usize {
        if (self.isShadowed(name)) return null;

        for (self.hooks.items, 0..) |h, idx| {
            if (h.setter_name) |sn| {
                if (std.mem.eql(u8, sn, name)) return idx;
            }
        }

        return null;
    }
    fn isHookStmt(self: *const Analyzer, stmt_idx: usize) bool {
        for (self.hooks.items) |h| {
            if (h.stmt_idx == stmt_idx) return true;
        }

        return false;
    }
    fn getOrAddUsedSlice(self: *Analyzer, import_idx: usize) !usize {
        const sl = self.prepared.bindings.state_imports[import_idx].slice;

        for (self.used.items, 0..) |u, u_idx| {
            if (std.mem.eql(u8, u.slice.identity, sl.identity)) return u_idx;
        }

        const new_idx = self.used.items.len;

        try self.used.append(self.temp, .{ .slice = sl });

        return new_idx;
    }
    fn run(self: *Analyzer) State.Error!void {
        if (self.out.body) |body_idx| {
            try self.extractTopLevelHooks(@intCast(body_idx));
            try self.walkBlock(@intCast(body_idx), true, false);
        }

        for (self.out.private_functions) |pf| {
            const mark = self.shadows.items.len;

            defer self.shadows.shrinkRetainingCapacity(mark);

            const first: usize = @intCast(pf.first_parameter);
            const count: usize = @intCast(pf.parameter_count);

            for (0..count) |k| {
                const p = self.out.private_parameters[first + k];

                try self.shadows.append(self.temp, self.sliceSpan(p.name));
            }

            try self.walkBlock(@intCast(pf.body), false, true);
        }

        var write_count: usize = 0;
        var first_write: ?usize = null;
        var second_span: ?zx.Span = null;

        for (self.used.items, 0..) |u, u_idx| {
            if (u.has_write) {
                write_count += 1;

                if (first_write == null) {
                    first_write = u_idx;
                } else if (second_span == null) {
                    second_span = u.first_write_span;
                }
            }
        }

        if (write_count >= 2) {
            const sp = second_span orelse zx.Span{ .start = 0, .end = 0 };

            return self.fail(sp, "contract", "multi-slice atomic writes will be supported in S1");
        }

        self.write_used_idx = first_write;
    }
    fn extractTopLevelHooks(self: *Analyzer, body_idx: usize) State.Error!void {
        const blk = self.out.blocks.blocks[body_idx];
        const mark = self.shadows.items.len;

        defer self.shadows.shrinkRetainingCapacity(mark);

        for (0..@intCast(blk.count)) |k| {
            const stmt_idx: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + k)]);
            const stmt = self.out.blocks.statements[stmt_idx];

            if (stmt.kind == .Constant) {
                try self.shadows.append(self.temp, self.sliceSpan(stmt.name));

                continue;
            }

            if (stmt.kind != .Destructure) continue;

            const init_node_idx: usize = @intCast(stmt.first);
            const init_node = self.out.expressions.nodes[init_node_idx];

            if (init_node.kind != .Call) {
                try self.pushDestructureShadows(stmt);

                continue;
            }

            const callee = self.out.expressions.nodes[@intCast(init_node.first)];

            if (callee.kind != .Identifier or !self.isUseState(self.sliceSpan(callee.span))) {
                try self.pushDestructureShadows(stmt);

                continue;
            }

            if (init_node.count != 1) {
                return self.fail(init_node.span, "contract", "useState expects one state slice or slice field argument");
            }

            const slots = try self.extractHookDestructure(stmt);
            const arg_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(init_node.head)]);
            const target = try self.parseSliceTarget(arg_idx);
            const u_idx = try self.getOrAddUsedSlice(target.import_idx);

            if (slots.val_name != null) self.used.items[u_idx].has_read = true;
            if (slots.val_name) |vn| try self.shadows.append(self.temp, vn);
            if (slots.setter_name) |sn| try self.shadows.append(self.temp, sn);

            try self.hooks.append(self.temp, .{
                .used_idx = u_idx,
                .field_path = target.field_path,
                .value_name = slots.val_name,
                .setter_name = slots.setter_name,
                .stmt_idx = stmt_idx,
                .span = toSpan(stmt.span),
            });
        }
    }

    const DestructureSlots = struct { val_name: ?[]const u8, setter_name: ?[]const u8 };

    fn extractHookDestructure(self: *const Analyzer, stmt: anytype) State.Error!DestructureSlots {
        var names: [2]?[]const u8 = .{ null, null };
        var count: usize = 0;

        if (stmt.second != 0) {
            const pat = self.out.blocks.names[@intCast(stmt.second - 1)];

            if (pat.kind != .Sequence) {
                return self.fail(stmt.span, "contract", "useState result must be destructured as const [value, setValue] = useState(slice)");
            }

            count = @intCast(pat.count);

            if (count == 0 or count > 2) {
                return self.fail(stmt.span, "contract", "useState destructuring accepts 1 or 2 bindings: [value] or [value, setValue]");
            }

            for (0..count) |i| {
                const child = self.out.blocks.names[@intCast(self.out.blocks.extra_data[@intCast(pat.head + i)])];

                if (child.kind == .Hole) {
                    names[i] = null;
                } else if (child.kind == .Name) {
                    const txt = self.sliceSpan(child.span);

                    names[i] = if (std.mem.eql(u8, txt, "_")) null else txt;
                } else {
                    return self.fail(child.span, "contract", "useState destructuring bindings must be simple identifiers or _");
                }
            }
        } else {
            count = @intCast(stmt.count);

            if (count == 0 or count > 2) {
                return self.fail(stmt.span, "contract", "useState destructuring accepts 1 or 2 bindings: [value] or [value, setValue]");
            }

            for (0..count) |i| {
                const child = self.out.blocks.names[@intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)])];
                const txt = self.sliceSpan(child.span);

                names[i] = if (std.mem.eql(u8, txt, "_")) null else txt;
            }
        }

        if (names[0] != null and names[1] != null and std.mem.eql(u8, names[0].?, names[1].?)) {
            return self.fail(stmt.span, "name", "duplicate binding in useState destructuring");
        }

        return .{ .val_name = names[0], .setter_name = names[1] };
    }

    const SliceTarget = struct { import_idx: usize, field_path: []const []const u8 };

    fn parseSliceTarget(self: *const Analyzer, expr_idx: usize) State.Error!SliceTarget {
        var fields: std.ArrayList([]const u8) = .empty;
        var cur = expr_idx;

        while (true) {
            const node = self.out.expressions.nodes[cur];

            if (node.kind == .Identifier) {
                const import_idx = self.findStateImport(self.sliceSpan(node.span)) orelse {
                    return self.fail(node.span, "contract", "useState target must be an imported state slice or slice field");
                };

                std.mem.reverse([]const u8, fields.items);

                return .{ .import_idx = import_idx, .field_path = fields.items };
            }

            if (node.kind == .Field) {
                try fields.append(self.temp, self.sliceSpan(node.name));

                cur = @intCast(node.first);

                continue;
            }

            return self.fail(node.span, "contract", "useState target must be an imported state slice or slice field");
        }
    }
    fn pushDestructureShadows(self: *Analyzer, stmt: anytype) !void {
        if (stmt.second != 0) {
            try self.pushPatternShadows(@intCast(stmt.second - 1));
        } else {
            for (0..@intCast(stmt.count)) |i| {
                const n = self.out.blocks.names[@intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)])];
                const txt = self.sliceSpan(n.span);

                if (!std.mem.eql(u8, txt, "_")) try self.shadows.append(self.temp, txt);
            }
        }
    }
    fn pushPatternShadows(self: *Analyzer, pat_idx: usize) !void {
        const pat = self.out.blocks.names[pat_idx];
        const pat_kind = pat.kind;

        switch (pat_kind) {
            .Hole => {},
            .Name => {
                const txt = self.sliceSpan(pat.span);

                if (!std.mem.eql(u8, txt, "_")) try self.shadows.append(self.temp, txt);
            },
            .Sequence, .Object => {
                for (0..@intCast(pat.count)) |i| {
                    const child_idx: usize = @intCast(self.out.blocks.extra_data[@intCast(pat.head + i)]);

                    try self.pushPatternShadows(child_idx);
                }
            },
        }
    }
    fn walkBlock(self: *Analyzer, blk_idx: usize, is_default_top: bool, in_lambda: bool) State.Error!void {
        const blk = self.out.blocks.blocks[blk_idx];
        const mark = self.shadows.items.len;

        defer self.shadows.shrinkRetainingCapacity(mark);

        for (0..@intCast(blk.count)) |k| {
            const stmt_idx: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + k)]);
            const stmt = self.out.blocks.statements[stmt_idx];

            if (is_default_top and self.isHookStmt(stmt_idx)) {
                for (self.hooks.items) |h| {
                    if (h.stmt_idx == stmt_idx) {
                        if (h.value_name) |vn| try self.shadows.append(self.temp, vn);

                        break;
                    }
                }

                continue;
            }

            const stmt_kind = stmt.kind;

            switch (stmt_kind) {
                .Constant => {
                    if (stmt.first != 0 or stmt.annotation != 0) {
                        try self.walkExpr(@intCast(stmt.first), in_lambda);
                    }

                    try self.shadows.append(self.temp, self.sliceSpan(stmt.name));
                },
                .Destructure => {
                    try self.walkExpr(@intCast(stmt.first), in_lambda);
                    try self.pushDestructureShadows(stmt);
                },
                .Result => {
                    if (stmt.first != 0) try self.walkExpr(@intCast(stmt.first - 1), in_lambda);
                },
                .StoreSet => {
                    try self.walkExpr(@intCast(stmt.first), in_lambda);
                },
                .StateUpdate => {
                    try self.walkExpr(@intCast(stmt.first), in_lambda);
                    try self.walkExpr(@intCast(stmt.second), in_lambda);
                },
                .Yield, .YieldAll => {
                    if (stmt.first != 0) try self.walkExpr(@intCast(stmt.first - 1), in_lambda);
                },
                .Evaluate => {
                    const expr_idx: usize = @intCast(stmt.first);
                    const node = self.out.expressions.nodes[expr_idx];

                    if (node.kind == .Call) {
                        const callee = self.out.expressions.nodes[@intCast(node.first)];

                        if (callee.kind == .Identifier) {
                            const cname = self.sliceSpan(callee.span);

                            if (self.isUseState(cname)) {
                                return self.fail(node.span, "contract", "useState result must be destructured as const [value, setValue] = useState(slice)");
                            }

                            if (self.findHookBySetter(cname)) |hook_idx| {
                                if (in_lambda) {
                                    return self.fail(node.span, "capability", "State setters cannot be called inside a lambda");
                                }

                                if (node.count != 1) {
                                    return self.fail(node.span, "contract", "State setter requires exactly one argument");
                                }

                                const arg_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(node.head)]);

                                try self.walkExpr(arg_idx, in_lambda);

                                const hook = self.hooks.items[hook_idx];
                                const u = &self.used.items[hook.used_idx];

                                u.has_write = true;

                                if (u.first_write_span == null) u.first_write_span = toSpan(node.span);

                                if (hook.field_path.len > 0 or self.out.expressions.nodes[arg_idx].kind == .Lambda or !is_default_top) {
                                    u.has_read = true;
                                }

                                try self.setter_stmts.put(self.temp, stmt_idx, .{
                                    .hook_idx = hook_idx,
                                    .arg_node = arg_idx,
                                    .span = toSpan(node.span),
                                });

                                continue;
                            }
                        }
                    }

                    try self.walkExpr(expr_idx, in_lambda);
                },
                .Branch => {
                    try self.walkExpr(@intCast(stmt.first), in_lambda);
                    try self.walkBlock(@intCast(stmt.second), false, in_lambda);
                    if (stmt.third != 0) try self.walkBlock(@intCast(stmt.third - 1), false, in_lambda);
                },
                .Switch => {
                    try self.walkExpr(@intCast(stmt.first), in_lambda);

                    for (0..@intCast(stmt.count)) |c_pos| {
                        const case_idx: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + c_pos)]);
                        const c = self.out.blocks.cases[case_idx];

                        if (c.value != 0) {
                            try self.walkExpr(@intCast(c.value - 1), in_lambda);
                        }

                        try self.walkBlock(@intCast(c.body), false, in_lambda);
                    }
                },
            }
        }
    }
    fn walkExpr(self: *Analyzer, expr_idx: usize, in_lambda: bool) State.Error!void {
        const node = self.out.expressions.nodes[expr_idx];
        const node_kind = node.kind;

        switch (node_kind) {
            .Number, .String, .Char, .ByteString, .Boolean, .Null => {},
            .Identifier => {
                const name = self.sliceSpan(node.span);

                if (self.isUseState(name)) {
                    return self.fail(node.span, "contract", "useState must be called directly at the top level of the function");
                }

                if (self.findHookBySetter(name) != null) {
                    return self.fail(node.span, "contract", "State setter cannot be used as a value or escaped");
                }

                if (self.findStateImport(name) != null) {
                    return self.fail(node.span, "contract", "State slice cannot be used directly as a value; read or update it via useState");
                }
            },
            .Field, .Unary, .Capture, .Propagate, .Async, .Await, .Cancel => {
                try self.walkExpr(@intCast(node.first), in_lambda);
            },
            .Index, .Range, .Binary, .Pipeline => {
                try self.walkExpr(@intCast(node.first), in_lambda);
                try self.walkExpr(@intCast(node.second), in_lambda);
            },
            .Conditional => {
                try self.walkExpr(@intCast(node.first), in_lambda);
                try self.walkExpr(@intCast(node.second), in_lambda);
                try self.walkExpr(@intCast(node.third), in_lambda);
            },
            .List => {
                for (0..@intCast(node.count)) |i| {
                    try self.walkExpr(@intCast(self.out.expressions.extra_data[@intCast(node.head + i)]), in_lambda);
                }
            },
            .Map => {
                for (0..@intCast(node.count)) |i| {
                    const base: usize = @intCast(node.head + i * 2);

                    try self.walkExpr(@intCast(self.out.expressions.extra_data[base]), in_lambda);
                    try self.walkExpr(@intCast(self.out.expressions.extra_data[base + 1]), in_lambda);
                }
            },
            .Object => {
                for (0..@intCast(node.count)) |i| {
                    const f_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(node.head + i)]);

                    try self.walkExpr(@intCast(self.out.expressions.fields[f_idx].value), in_lambda);
                }
            },
            .Template => {
                for (0..@intCast(node.count)) |i| {
                    const p_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(node.head + i)]);
                    const p = self.out.expressions.parts[p_idx];

                    if (p.expression) try self.walkExpr(@intCast(p.value), in_lambda);
                }
            },
            .Match => {
                if (node.first != 0) try self.walkExpr(@intCast(node.first - 1), in_lambda);

                for (0..@intCast(node.count)) |i| {
                    const a_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(node.head + i)]);
                    const a = self.out.expressions.arms[a_idx];

                    try self.walkExpr(@intCast(a.condition), in_lambda);
                    try self.walkExpr(@intCast(a.result), in_lambda);
                }

                if (node.second != 0) try self.walkExpr(@intCast(node.second - 1), in_lambda);
            },
            .StateBlock => {
                try self.walkBlock(@intCast(node.first), false, in_lambda);
            },
            .Lambda => {
                const mark = self.shadows.items.len;

                defer self.shadows.shrinkRetainingCapacity(mark);

                for (0..@intCast(node.count)) |i| {
                    const p_idx: usize = @intCast(self.out.expressions.extra_data[@intCast(node.head + i)]);

                    try self.shadows.append(self.temp, self.sliceSpan(self.out.expressions.parameters[p_idx].name));
                }

                try self.walkExpr(@intCast(node.first), true);
            },
            .Call => {
                const callee = self.out.expressions.nodes[@intCast(node.first)];

                if (callee.kind == .Identifier) {
                    const cname = self.sliceSpan(callee.span);

                    if (self.isUseState(cname)) {
                        return self.fail(node.span, "contract", "useState must be called at the top level of the function");
                    }

                    if (self.findHookBySetter(cname) != null) {
                        if (in_lambda) {
                            return self.fail(node.span, "capability", "State setters cannot be called inside a lambda");
                        }

                        return self.fail(node.span, "contract", "State setter cannot be used as a value or escaped");
                    }
                } else {
                    try self.walkExpr(@intCast(node.first), in_lambda);
                }

                for (0..@intCast(node.count)) |i| {
                    try self.walkExpr(@intCast(self.out.expressions.extra_data[@intCast(node.head + i)]), in_lambda);
                }
            },
        }
    }

    fn shouldOmitImport(self: *const Analyzer, import_row: usize) bool {
        const imp = self.out.imports[import_row];

        if (imp.kind == .TypeOnly) return false;

        const raw_path = self.sliceSpan(imp.path);

        const path_text = if (raw_path.len >= 2 and raw_path[0] == '"' and raw_path[raw_path.len - 1] == '"')
            raw_path[1 .. raw_path.len - 1]
        else
            raw_path;

        if (std.mem.eql(u8, path_text, "std:state")) return true;

        const edges = self.state.graph.modules.items(.dependencies)[self.index];

        if (import_row < edges.len) {
            const edge = edges[import_row];

            if (edge.target == .source and edge.target.source >= self.state.graph.sources.rx_end) return true;
        }

        return std.mem.endsWith(u8, path_text, ".state");
    }
    fn emit(self: *Analyzer) State.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const body_idx_opt = self.out.body;
        const prefix_end: usize = if (body_idx_opt) |bi| @intCast(self.out.blocks.blocks[@intCast(bi)].span.start + 1) else self.src.len;
        var cursor: usize = 0;

        for (0..self.out.imports.len) |i| {
            if (!self.shouldOmitImport(i)) continue;

            const sp = self.out.imports[i].span;
            const start: usize = @intCast(sp.start);
            var end: usize = @intCast(sp.end);

            if (start < cursor or start > prefix_end) continue;
            if (end < prefix_end and self.src[end] == '\r') end += 1;
            if (end < prefix_end and self.src[end] == '\n') end += 1;
            try out.appendSlice(self.temp, self.src[cursor..start]);

            cursor = end;
        }

        if (cursor < prefix_end) {
            try out.appendSlice(self.temp, self.src[cursor..prefix_end]);
        }

        if (body_idx_opt) |bi| {
            const blk = self.out.blocks.blocks[@intCast(bi)];

            try out.appendSlice(self.temp, "\n");

            for (self.used.items, 0..) |u, u_idx| {
                if (!u.has_read) continue;
                try appendFmt(&out, self.temp, "    const __snap_{d} = $__state_{d}.value\n", .{ u_idx, u_idx });
            }

            var ver: usize = 0;

            var cur_expr: ?[]const u8 = if (self.write_used_idx) |w|
                (if (self.used.items[w].has_read) try std.fmt.allocPrint(self.temp, "__snap_{d}", .{w}) else null)

            else
                null;

            try self.emitBlockStatements(&out, @intCast(bi), true, null, &cur_expr, &ver, false);

            const body_end: usize = @intCast(blk.span.end);

            if (body_end > 0 and self.src[body_end - 1] == '}') {
                try out.appendSlice(self.temp, "}\n");
            }

            if (body_end < self.src.len) {
                try out.appendSlice(self.temp, self.src[body_end..]);
            }
        }

        return out.items;
    }
    fn hookAtStmt(self: *const Analyzer, stmt_idx: usize) ?Hook {
        for (self.hooks.items) |h| {
            if (h.stmt_idx == stmt_idx) return h;
        }

        return null;
    }
    fn emitDottedField(out: *std.ArrayList(u8), alloc: std.mem.Allocator, path: []const []const u8) !void {
        for (path) |f| {
            try out.append(alloc, '.');
            try out.appendSlice(alloc, f);
        }
    }
    fn blockHasSetter(self: *const Analyzer, blk_idx: usize) bool {
        const blk = self.out.blocks.blocks[blk_idx];

        for (0..@intCast(blk.count)) |k| {
            const si: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + k)]);

            if (self.stmtHasSetter(si)) return true;
        }

        return false;
    }
    fn stmtHasSetter(self: *const Analyzer, stmt_idx: usize) bool {
        if (self.setter_stmts.contains(stmt_idx)) return true;

        const stmt = self.out.blocks.statements[stmt_idx];
        const stmt_kind = stmt.kind;

        return switch (stmt_kind) {
            .Branch => self.blockHasSetter(@intCast(stmt.second)) or (stmt.third != 0 and self.blockHasSetter(@intCast(stmt.third - 1))),
            .Switch => blk: {
                for (0..@intCast(stmt.count)) |i| {
                    const ci: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)]);

                    if (self.blockHasSetter(@intCast(self.out.blocks.cases[ci].body))) break :blk true;
                }

                break :blk false;
            },
            else => false,
        };
    }
    fn blockHasReturn(self: *const Analyzer, blk_idx: usize) bool {
        const blk = self.out.blocks.blocks[blk_idx];

        for (0..@intCast(blk.count)) |k| {
            const si: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + k)]);

            if (self.stmtHasReturn(si)) return true;
        }

        return false;
    }
    fn stmtHasReturn(self: *const Analyzer, stmt_idx: usize) bool {
        const stmt = self.out.blocks.statements[stmt_idx];
        const stmt_kind = stmt.kind;

        return switch (stmt_kind) {
            .Result => true,
            .Branch => self.blockHasReturn(@intCast(stmt.second)) or (stmt.third != 0 and self.blockHasReturn(@intCast(stmt.third - 1))),
            .Switch => blk: {
                for (0..@intCast(stmt.count)) |i| {
                    const ci: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)]);

                    if (self.blockHasReturn(@intCast(self.out.blocks.cases[ci].body))) break :blk true;
                }

                break :blk false;
            },
            else => false,
        };
    }

    fn blockEndsWithReturn(self: *const Analyzer, blk_idx: usize) bool {
        const blk = self.out.blocks.blocks[blk_idx];

        if (blk.count == 0) return false;

        const last_si: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + blk.count - 1)]);

        return self.stmtAllPathsReturn(last_si);
    }
    fn stmtAllPathsReturn(self: *const Analyzer, stmt_idx: usize) bool {
        const stmt = self.out.blocks.statements[stmt_idx];
        const stmt_kind = stmt.kind;

        return switch (stmt_kind) {
            .Result => true,
            .Branch => blk: {
                if (stmt.third == 0) break :blk false;

                break :blk self.blockEndsWithReturn(@intCast(stmt.second)) and self.blockEndsWithReturn(@intCast(stmt.third - 1));
            },
            .Switch => blk: {
                var has_default = false;

                for (0..@intCast(stmt.count)) |i| {
                    const ci: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)]);
                    const c = self.out.blocks.cases[ci];

                    if (c.value == 0) has_default = true;
                    if (!self.blockEndsWithReturn(@intCast(c.body))) break :blk false;
                }

                break :blk has_default;
            },
            else => false,
        };
    }
    fn stmtAllWritingBranchesReturn(self: *const Analyzer, stmt_idx: usize) bool {
        const stmt = self.out.blocks.statements[stmt_idx];
        const stmt_kind = stmt.kind;

        return switch (stmt_kind) {
            .Branch => blk: {
                if (self.blockHasSetter(@intCast(stmt.second)) and !self.blockEndsWithReturn(@intCast(stmt.second))) break :blk false;
                if (stmt.third != 0 and self.blockHasSetter(@intCast(stmt.third - 1)) and !self.blockEndsWithReturn(@intCast(stmt.third - 1))) break :blk false;

                break :blk true;
            },
            .Switch => blk: {
                for (0..@intCast(stmt.count)) |i| {
                    const ci: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)]);
                    const body: usize = @intCast(self.out.blocks.cases[ci].body);

                    if (self.blockHasSetter(body) and !self.blockEndsWithReturn(body)) break :blk false;
                }

                break :blk true;
            },
            else => false,
        };
    }
    fn nextIsUnconditionalSetter(self: *const Analyzer, blk_idx: usize, pos: usize) bool {
        const blk = self.out.blocks.blocks[blk_idx];
        var next_pos = pos + 1;

        while (next_pos < @as(usize, @intCast(blk.count))) : (next_pos += 1) {
            const next_si: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + next_pos)]);

            if (self.setter_stmts.contains(next_si)) return true;

            const next_stmt = self.out.blocks.statements[next_si];

            if (next_stmt.kind == .Result or next_stmt.kind == .Branch or next_stmt.kind == .Switch) return false;
        }

        return false;
    }
    fn blockHasSetterAfter(self: *const Analyzer, blk_idx: usize, pos: usize) bool {
        const blk = self.out.blocks.blocks[blk_idx];
        var i = pos + 1;

        while (i < @as(usize, @intCast(blk.count))) : (i += 1) {
            const si: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + i)]);

            if (self.stmtHasSetter(si)) return true;
        }

        return false;
    }
    fn emitBlockStatements(
        self: *const Analyzer,
        out: *std.ArrayList(u8),
        blk_idx: usize,
        top_level: bool,
        draft_param: ?[]const u8,
        cur_expr: *?[]const u8,
        ver: *usize,
        has_later_write_after: bool,
    ) State.Error!void {
        const blk = self.out.blocks.blocks[blk_idx];

        for (0..@intCast(blk.count)) |pos| {
            const stmt_idx: usize = @intCast(self.out.blocks.extra_data[@intCast(blk.head + pos)]);

            if (top_level) {
                if (self.hookAtStmt(stmt_idx)) |hook| {
                    if (hook.value_name) |vn| {
                        try appendFmt(out, self.temp, "    const {s} = __snap_{d}", .{ vn, hook.used_idx });
                        try emitDottedField(out, self.temp, hook.field_path);
                        try out.appendSlice(self.temp, "\n");
                    }

                    continue;
                }
            }

            if (self.setter_stmts.get(stmt_idx)) |call| {
                const hook = self.hooks.items[call.hook_idx];
                const arg_node = self.out.expressions.nodes[call.arg_node];
                const arg_src = self.sliceSpan(arg_node.span);
                const is_lambda = arg_node.kind == .Lambda;

                if (draft_param) |dp| {
                    try out.appendSlice(self.temp, "    ");
                    try out.appendSlice(self.temp, dp);
                    try emitDottedField(out, self.temp, hook.field_path);
                    try out.appendSlice(self.temp, " = ");

                    if (is_lambda) {
                        try out.appendSlice(self.temp, "__zx_draft(");
                        try out.appendSlice(self.temp, dp);
                        try emitDottedField(out, self.temp, hook.field_path);
                        try out.appendSlice(self.temp, ", ");
                        try out.appendSlice(self.temp, arg_src);
                        try out.appendSlice(self.temp, ")\n");
                    } else {
                        try out.appendSlice(self.temp, "(");
                        try out.appendSlice(self.temp, arg_src);
                        try out.appendSlice(self.temp, ")\n");
                    }

                    continue;
                }

                const v = ver.*;
                ver.* += 1;
                const write_u = self.write_used_idx.?;

                try appendFmt(out, self.temp, "    const __cur_{d} = ", .{v});

                if (hook.field_path.len == 0) {
                    if (is_lambda) {
                        const base = cur_expr.*.?;

                        try appendFmt(out, self.temp, "__zx_draft({s}, {s})\n", .{ base, arg_src });
                    } else {
                        try appendFmt(out, self.temp, "({s})\n", .{arg_src});
                    }
                } else {
                    const base = cur_expr.*.?;
                    const lv = ver.*;
                    ver.* += 1;

                    try appendFmt(out, self.temp, "__zx_draft({s}, __ld_{d} => {{ __ld_{d}", .{ base, lv, lv });
                    try emitDottedField(out, self.temp, hook.field_path);

                    if (is_lambda) {
                        try appendFmt(out, self.temp, " = __zx_draft(__ld_{d}", .{lv});
                        try emitDottedField(out, self.temp, hook.field_path);
                        try appendFmt(out, self.temp, ", {s}) }})\n", .{arg_src});
                    } else {
                        try appendFmt(out, self.temp, " = ({s}) }})\n", .{arg_src});
                    }
                }

                const cur_name = try std.fmt.allocPrint(self.temp, "__cur_{d}", .{v});

                cur_expr.* = cur_name;

                if (!self.nextIsUnconditionalSetter(blk_idx, pos)) {
                    try appendFmt(out, self.temp, "    $__state_{d}.value = copy({s})\n", .{ write_u, cur_name });
                }

                continue;
            }

            if (self.stmtHasSetter(stmt_idx)) {
                const later = has_later_write_after or self.blockHasSetterAfter(blk_idx, pos);

                if (draft_param != null or !later or self.stmtAllWritingBranchesReturn(stmt_idx)) {
                    try self.emitBranchOrSwitch(out, stmt_idx, draft_param, cur_expr, ver, later);

                    continue;
                }

                if (self.stmtHasReturn(stmt_idx)) {
                    return self.fail(self.out.blocks.statements[stmt_idx].span, "contract", "conditional state update with partial early return before a subsequent setter is not supported");
                }

                const v = ver.*;
                ver.* += 1;
                const write_u = self.write_used_idx.?;
                const base = cur_expr.*.?;
                const dp = try std.fmt.allocPrint(self.temp, "__d_{d}", .{v});

                try appendFmt(out, self.temp, "    const __cur_{d} = __zx_draft({s}, {s} => {{\n", .{ v, base, dp });

                var dummy_cur: ?[]const u8 = null;

                try self.emitBranchOrSwitch(out, stmt_idx, dp, &dummy_cur, ver, false);
                try out.appendSlice(self.temp, "    })\n");

                const cur_name = try std.fmt.allocPrint(self.temp, "__cur_{d}", .{v});
                cur_expr.* = cur_name;

                if (!self.nextIsUnconditionalSetter(blk_idx, pos)) {
                    try appendFmt(out, self.temp, "    $__state_{d}.value = copy({s})\n", .{ write_u, cur_name });
                }

                continue;
            }

            try out.appendSlice(self.temp, "    ");
            try out.appendSlice(self.temp, self.sliceSpan(self.out.blocks.statements[stmt_idx].span));
            try out.appendSlice(self.temp, "\n");
        }
    }
    fn emitBranchOrSwitch(
        self: *const Analyzer,
        out: *std.ArrayList(u8),
        stmt_idx: usize,
        draft_param: ?[]const u8,
        cur_expr: *?[]const u8,
        ver: *usize,
        has_later_write: bool,
    ) State.Error!void {
        const stmt = self.out.blocks.statements[stmt_idx];

        if (stmt.kind == .Branch) {
            const cond_node = self.out.expressions.nodes[@intCast(stmt.first)];

            try appendFmt(out, self.temp, "    if ({s}) {{\n", .{self.sliceSpan(cond_node.span)});

            var then_cur = cur_expr.*;

            try self.emitBlockStatements(out, @intCast(stmt.second), false, draft_param, &then_cur, ver, has_later_write);

            if (stmt.third != 0) {
                const else_idx: usize = @intCast(stmt.third - 1);
                const else_blk = self.out.blocks.blocks[else_idx];

                const is_else_if = else_blk.count == 1 and
                    self.src[@intCast(else_blk.span.start)] != '{' and
                    self.out.blocks.statements[@intCast(self.out.blocks.extra_data[@intCast(else_blk.head)])].kind == .Branch;

                if (is_else_if) {
                    try out.appendSlice(self.temp, "    } else\n");

                    var else_cur = cur_expr.*;
                    const nested_si: usize = @intCast(self.out.blocks.extra_data[@intCast(else_blk.head)]);

                    try self.emitBranchOrSwitch(out, nested_si, draft_param, &else_cur, ver, has_later_write);
                } else {
                    try out.appendSlice(self.temp, "    } else {\n");

                    var else_cur = cur_expr.*;

                    try self.emitBlockStatements(out, else_idx, false, draft_param, &else_cur, ver, has_later_write);
                    try out.appendSlice(self.temp, "    }\n");
                }
            } else {
                try out.appendSlice(self.temp, "    }\n");
            }

            return;
        }

        const subj_node = self.out.expressions.nodes[@intCast(stmt.first)];

        try appendFmt(out, self.temp, "    switch ({s}) {{\n", .{self.sliceSpan(subj_node.span)});

        for (0..@intCast(stmt.count)) |i| {
            const ci: usize = @intCast(self.out.blocks.extra_data[@intCast(stmt.head + i)]);
            const c = self.out.blocks.cases[ci];

            if (c.value != 0) {
                const pat_node = self.out.expressions.nodes[@intCast(c.value - 1)];

                try appendFmt(out, self.temp, "    case {s}:\n", .{self.sliceSpan(pat_node.span)});
            } else {
                try out.appendSlice(self.temp, "    default:\n");
            }

            var case_cur = cur_expr.*;

            try self.emitBlockStatements(out, @intCast(c.body), false, draft_param, &case_cur, ver, has_later_write);
        }

        try out.appendSlice(self.temp, "    }\n");
    }
};
