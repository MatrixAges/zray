const std = @import("std");
const zx = @import("zx");
const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ResolveSourceCapabilities", "resolve_source_capabilities");
const Input = Rule.ValueInput;
const DeclRow = @typeInfo(@FieldType(Input, "declarations")).pointer.child;
const SpanRow = @typeInfo(@FieldType(Input, "members")).pointer.child;
const TypeNodeRow = @typeInfo(@FieldType(Input, "type_nodes")).pointer.child;
const TargetRow = @typeInfo(@FieldType(Input, "targets")).pointer.child;
const TypeCandidateRow = @typeInfo(@FieldType(Input, "type_candidates")).pointer.child;
const DiagCode = @FieldType(zx.Diagnostic, "code");

fn hasAny(output: anytype) bool {
    for (output.declarations) |decl| {
        if (decl.capability or decl.hook) return true;
    }

    return false;
}

fn mapDiag(allocator: std.mem.Allocator, diag: anytype) std.mem.Allocator.Error!zx.Diagnostic {
    const code: DiagCode = if (diag.code == .Name) .name else if (diag.code == .Capability) .capability else .contract;

    return .{
        .code = code,
        .span = .{ .start = @intCast(diag.span.start), .end = @intCast(diag.span.end) },
        .message = try allocator.dupe(u8, diag.message),
    };
}

fn runResolve(
    temp: std.mem.Allocator,
    source: []const u8,
    output: anytype,
    targets: []const TargetRow,
    type_lists: anytype,
    type_table: *const zx.ir.TypeStorage,
    check_function_files: bool,
    cap_origin: []const u8,
) std.mem.Allocator.Error!Rule.ValueOutput {
    const decl_rows = try temp.alloc(DeclRow, output.declarations.len);

    for (output.declarations, decl_rows) |decl, *slot| {
        slot.* = .{ .name = .{ .start = @intCast(decl.name.start), .end = @intCast(decl.name.end) }, .capability = decl.capability, .hook = decl.hook, .value = @intCast(decl.value), .first = @intCast(decl.first), .count = @intCast(decl.count) };
    }

    const member_spans = try temp.alloc(SpanRow, output.members.len);

    for (output.members, member_spans) |span, *slot| slot.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };

    const type_node_rows = try temp.alloc(TypeNodeRow, output.types.nodes.len);

    for (output.types.nodes, type_node_rows) |node, *slot| slot.* = .{ .is_named = node.kind == .Named, .name = .{ .start = @intCast(node.name.start), .end = @intCast(node.name.end) } };

    var candidates: std.ArrayList(TypeCandidateRow) = .empty;

    inline for (type_lists) |list| {
        for (list) |item| try candidates.append(temp, .{ .name = item.name, .type_id = @backingInt(item.type_id) });
    }

    return Rule.executeCanonical(temp, .{
        .source = source,
        .declarations = decl_rows,
        .members = member_spans,
        .type_nodes = type_node_rows,
        .targets = targets,
        .type_candidates = candidates.items,
        .type_table = zx.ir.TypeTable.borrow(@FieldType(Input, "type_table"), type_table.view()),
        .check_function_files = check_function_files,
        .cap_origin = cap_origin,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

pub fn publishBindings(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    parsed: anytype,
    binding_lists: anytype,
    type_lists: anytype,
    type_table: *const zx.ir.TypeStorage,
    fn_files: [][]const u8,
    existing_members: anytype,
    cap_origin: []const u8,
) std.mem.Allocator.Error!union(enum) { none, ok: []const std.meta.Elem(@TypeOf(existing_members)), diagnostic: struct { source: []const u8, value: zx.Diagnostic } } {
    const Binding = std.meta.Elem(@TypeOf(existing_members));

    const source, const output = switch (parsed) {
        .native => |r| .{ r.value.parsed.source, r.value.parsed.output },
        .indexed => |*r| .{ r.source, r.output },
    };

    if (!hasAny(output)) return .none;

    var temp_arena = std.heap.ArenaAllocator.init(scratch);

    defer temp_arena.deinit();

    const temp = temp_arena.allocator();
    var targets: std.ArrayList(TargetRow) = .empty;
    var bindings: std.ArrayList(Binding) = .empty;

    inline for (binding_lists) |list| {
        for (list) |imp| {
            const idx: u32 = @intCast(bindings.items.len);

            try bindings.append(temp, imp);
            try targets.append(temp, .{ .name = imp.name, .kind = if (imp.intrinsic != null) .Intrinsic else if (imp.id == null) .NonCallable else .Concrete, .target_index = idx, .fn_id = if (imp.id) |id| @backingInt(id) else 0, .existing_file = if (imp.id) |id| fn_files[@backingInt(id)] else "" });
        }
    }

    const result = try runResolve(temp, source, output, targets.items, type_lists, type_table, true, cap_origin);

    if (result.diagnostic) |diag| return .{ .diagnostic = .{ .source = source, .value = try mapDiag(allocator, diag) } };
    if (!result.has_any) return .none;

    var members: std.ArrayList(Binding) = .empty;

    try members.appendSlice(allocator, existing_members);

    for (result.capability_members) |m| {
        const imp = bindings.items[m.target_index];

        try members.append(allocator, .{ .name = try allocator.dupe(u8, m.name), .id = imp.id, .input_type = imp.input_type, .output_type = imp.output_type, .intrinsic = null });
    }

    for (result.hook_members) |h| {
        try members.append(allocator, .{ .name = try allocator.dupe(u8, h.name), .id = null, .input_type = null, .output_type = @fromBackingInt(h.output_type), .intrinsic = .capabilityHook });
    }

    for (result.file_updates) |u| {
        fn_files[u.fn_id] = try allocator.dupe(u8, u.tagged_file);
    }

    return .{ .ok = members.items };
}

pub fn publishSignatureMembers(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    parsed: anytype,
    target_lists: anytype,
    type_lists: anytype,
    type_table: *const zx.ir.TypeStorage,
    void_type: anytype,
    existing_members: anytype,
) std.mem.Allocator.Error!union(enum) { none, ok: []const std.meta.Elem(@TypeOf(existing_members)), diagnostic: zx.Diagnostic } {
    const Member = std.meta.Elem(@TypeOf(existing_members));
    const Ports = @FieldType(Member, "ports");

    const source, const output = switch (parsed) {
        .native => |r| .{ r.value.parsed.source, r.value.parsed.output },
        .indexed => |*r| .{ r.source, r.output },
    };

    if (!hasAny(output)) return .none;

    var temp_arena = std.heap.ArenaAllocator.init(scratch);

    defer temp_arena.deinit();

    const temp = temp_arena.allocator();
    var targets: std.ArrayList(TargetRow) = .empty;
    var ports_list: std.ArrayList(Ports) = .empty;

    inline for (target_lists) |list| {
        if (comptime @hasField(std.meta.Elem(@TypeOf(list)), "ports")) {
            for (list) |mem| {
                const idx: u32 = @intCast(ports_list.items.len);

                if (mem.kind == .callable) try ports_list.append(temp, mem.ports);
                try targets.append(temp, .{ .name = mem.name, .kind = if (mem.kind != .callable) .NonCallable else .Concrete, .target_index = idx, .fn_id = 0, .existing_file = "" });
            }
        } else {
            for (list) |imp| {
                const idx: u32 = @intCast(ports_list.items.len);
                const concrete = imp.intrinsic == null and imp.input_type != null and imp.output_type != null;

                if (concrete) try ports_list.append(temp, .{ .input_type = imp.input_type.?, .output_type = imp.output_type.? });
                try targets.append(temp, .{ .name = imp.name, .kind = if (imp.intrinsic != null) .Intrinsic else if (!concrete) .NonCallable else .Concrete, .target_index = idx, .fn_id = 0, .existing_file = "" });
            }
        }
    }

    const result = try runResolve(temp, source, output, targets.items, type_lists, type_table, false, "");

    if (result.diagnostic) |diag| return .{ .diagnostic = try mapDiag(allocator, diag) };
    if (!result.has_any) return .none;

    var members: std.ArrayList(Member) = .empty;

    try members.appendSlice(allocator, existing_members);
    for (result.capability_members) |m| try members.append(allocator, .{ .name = try allocator.dupe(u8, m.name), .kind = .callable, .ports = ports_list.items[m.target_index], .has_store = false });
    for (result.hook_members) |h| try members.append(allocator, .{ .name = try allocator.dupe(u8, h.name), .kind = .intrinsic, .ports = .{ .input_type = void_type, .output_type = @fromBackingInt(h.output_type) }, .has_store = false });

    return .{ .ok = members.items };
}
