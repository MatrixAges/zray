const std = @import("std");
const Ast = std.zig.Ast;

pub fn check(source: []const u8, mode: []const u8) !void {
    const allocator = std.heap.page_allocator;
    const text = try allocator.dupeSentinel(u8, source, 0);

    defer allocator.free(text);

    var tree = try Ast.parse(allocator, text, .{});

    defer tree.deinit(allocator);

    if (tree.errors.len != 0) return error.InvalidGeneratedZig;

    const function = entry(tree) orelse return error.MissingExecute;
    const first = tree.firstToken(function);
    const last = tree.lastToken(function);
    const transfers = std.mem.eql(u8, mode, "map") or std.mem.eql(u8, mode, "filter") or std.mem.eql(u8, mode, "local") or std.mem.eql(u8, mode, "nested") or std.mem.eql(u8, mode, "tuple");
    var copies: usize = 0;
    var transferred = false;

    for (1..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));

        if (tree.firstToken(node) < first or tree.lastToken(node) > last) continue;
        if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@constCast")) transferred = true;

        var buffer: [1]Ast.Node.Index = undefined;
        const call = tree.fullCall(&buffer, node) orelse continue;
        const target = unwrap(tree, call.ast.fn_expr);

        const name = switch (tree.nodeTag(target)) {
            .identifier => tree.tokenSlice(tree.nodeMainToken(target)),
            .field_access => tree.tokenSlice(tree.nodeData(target).node_and_token[1]),
            else => continue,
        };

        if (std.mem.eql(u8, name, "zxRenew")) {
            copies += 1;

            continue;
        }

        if (std.mem.eql(u8, name, "zxReserveExclusive") and call.ast.params.len == 6) {
            const retain_capacity = unwrap(tree, call.ast.params[4]);

            if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(retain_capacity)), "false")) copies += 1;

            continue;
        }

        if (std.mem.eql(u8, name, "zxAllocate") and call.ast.params.len == 6) {
            if (!emptyArray(tree, call.ast.params[2])) copies += 1;

            continue;
        }

        if (tree.nodeTag(target) != .field_access or call.ast.params.len != 2) continue;
        if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeData(target).node_and_token[1]), "dupe")) continue;
        if (!emptyArray(tree, call.ast.params[1]) and !copiesBorrowedList(tree, node)) copies += 1;
    }

    if (transfers) {
        if (copies != 0) return error.UnexpectedOwnedInitialCopy;
        if (!transferred) return error.MissingOwnedInitialTransfer;
    } else if (copies == 0) return error.MissingSharedInitialCopy;
}

fn copiesBorrowedList(tree: Ast, call: Ast.Node.Index) bool {
    for (1..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        const branch = tree.fullIf(node) orelse continue;
        const fallback = branch.ast.else_expr.unwrap() orelse continue;

        if (tree.firstToken(call) < tree.firstToken(fallback) or tree.lastToken(call) > tree.lastToken(fallback)) continue;

        const condition = unwrap(tree, branch.ast.cond_expr);

        if (tree.nodeTag(condition) != .bang_equal) continue;

        const left, const right = tree.nodeData(condition).node_and_node;
        const capacity = unwrap(tree, left);
        const zero = unwrap(tree, right);

        if (tree.nodeTag(capacity) != .field_access or tree.nodeTag(zero) != .number_literal) continue;

        const field = tree.tokenSlice(tree.nodeData(capacity).node_and_token[1]);
        const literal = tree.tokenSlice(tree.nodeMainToken(zero));

        if (std.mem.eql(u8, field, "cap") and std.mem.eql(u8, literal, "0")) return true;
    }

    return false;
}

fn entry(tree: Ast) ?Ast.Node.Index {
    var wrapper: ?Ast.Node.Index = null;

    for (tree.rootDecls()) |node| {
        if (tree.nodeTag(node) != .fn_decl) continue;

        var buffer: [1]Ast.Node.Index = undefined;
        const function = tree.fullFnProto(&buffer, node) orelse continue;
        const name = function.name_token orelse continue;
        const text = tree.tokenSlice(name);

        if (std.mem.eql(u8, text, "executeIn")) return node;
        if (std.mem.eql(u8, text, "execute")) wrapper = node;
    }

    return wrapper;
}

fn emptyArray(tree: Ast, source: Ast.Node.Index) bool {
    const address = unwrap(tree, source);

    if (tree.nodeTag(address) != .address_of) return false;

    const value = unwrap(tree, tree.nodeData(address).node);
    var buffer: [2]Ast.Node.Index = undefined;
    const initial = tree.fullStructInit(&buffer, value) orelse return false;

    if (initial.ast.fields.len != 0) return false;

    const type_node = initial.ast.type_expr.unwrap() orelse return false;
    const array = tree.fullArrayType(unwrap(tree, type_node)) orelse return false;
    const count = unwrap(tree, array.ast.elem_count);
    const token = tree.tokenSlice(tree.nodeMainToken(count));

    if (tree.nodeTag(count) == .identifier) return std.mem.eql(u8, token, "_");
    if (tree.nodeTag(count) != .number_literal) return false;

    return (std.fmt.parseInt(u64, token, 0) catch return false) == 0;
}

fn unwrap(tree: Ast, source: Ast.Node.Index) Ast.Node.Index {
    var node = source;

    while (tree.nodeTag(node) == .grouped_expression) node = tree.nodeData(node).node_and_token[0];

    return node;
}
