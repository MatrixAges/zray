const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const barrel = @import("barrel.zig");

const core_self_hosted_prefixes = [_][]const u8{
    "/packages/cli/",
    "/packages/compiler/",
    "/packages/core/",
    "/packages/genz/",
    "/packages/lint/",
    "/packages/pkgs/",
    "/packages/std/",
};

const atomic_escape_whitelist = [_][]const u8{
    "/packages/genz/src/analysis/uniqueness/function/levels/read.zx",
    "/packages/genz/src/analysis/uniqueness/function/updates/pending/load.zx",
};

const forbidden_memory_prefixes = [_][]const u8{
    "write",
    "copyBytes",
    "fill",
    "selectAllocator",
    "resetArena",
    "releaseArena",
    "rewindScratch",
    "loadAtomic",
    "storeAtomic",
    "fetchAdd",
    "compareExchange",
    "waitU32",
    "wake",
};

const forbidden_memory_suffixes = [_][]const u8{
    "Relaxed",
    "Acquire",
    "Release",
    "Sequential",
};

const forbidden_std_exact = [_][]const u8{
    "mutable_opaque",
    "waitU32",
    "wake",
    "wakeAll",
    "wakeOne",
};

const forbidden_std_prefixes = [_][]const u8{
    "loadAtomic",
    "storeAtomic",
    "fetchAdd",
    "compareExchange",
};

const exempt_wrapper_names = [_][]const u8{
    "index.zx",
    "main.zx",
    "model.zx",
    "const.zx",
    "types.zx",
};

/// Runs filename, barrel/import, micro-wrapper, and language-boundary lint rules for a `.zx`/`.rx` file.
pub fn reportFileChecks(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    source: []const u8,
    stderr: *std.Io.Writer,
) !bool {
    var has_errors = try checkFilename(allocator, path, stderr);
    const norm_path = try normalizeSlashesAlloc(allocator, path);

    if (std.mem.endsWith(u8, norm_path, ".rx")) {
        if (try barrel.reportRxDiagnostics(allocator, path, source, stderr)) {
            has_errors = true;
        }

        return has_errors;
    }

    if (std.mem.endsWith(u8, norm_path, ".d.zx")) {
        if (try checkStdInterfaceBoundary(allocator, io, path, norm_path, source, stderr)) {
            has_errors = true;
        }

        return has_errors;
    }

    if (std.mem.endsWith(u8, norm_path, ".state.zx") or std.mem.endsWith(u8, norm_path, ".listener.zx")) {
        return has_errors;
    }

    if (!std.mem.endsWith(u8, norm_path, ".zx")) {
        return has_errors;
    }

    var parsed = try compiler.parse(allocator, source, path);

    defer parsed.deinit();

    if (try barrel.reportZxImportDiagnostics(allocator, io, path, source, &parsed, stderr)) {
        has_errors = true;
    }

    if (parsed.value != .parsed) return has_errors;

    const ast = parsed.value.parsed.ast;

    if (try checkMicroWrapper(path, norm_path, source, ast, stderr)) {
        has_errors = true;
    }

    if (try checkZxBoundary(allocator, io, path, norm_path, source, ast, stderr)) {
        has_errors = true;
    }

    return has_errors;
}

fn normalizeSlashesAlloc(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const copy = try allocator.dupe(u8, path);

    for (copy) |*ch| {
        if (ch.* == '\\') ch.* = '/';
    }

    return copy;
}

fn hasLabelsDirectory(norm_path: []const u8) bool {
    const dir = std.fs.path.dirname(norm_path) orelse return false;
    var it = std.mem.splitScalar(u8, dir, '/');

    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, "labels")) return true;
    }

    return false;
}

fn isSnakeCaseStem(stem: []const u8) bool {
    if (stem.len == 0) return false;

    for (stem) |ch| {
        const valid = (ch >= 'a' and ch <= 'z') or (ch >= '0' and ch <= '9') or ch == '_';

        if (!valid) return false;
    }

    return true;
}

fn checkFilename(allocator: std.mem.Allocator, path: []const u8, stderr: *std.Io.Writer) !bool {
    const norm = try normalizeSlashesAlloc(allocator, path);
    const base = std.fs.path.basename(norm);

    if (!std.mem.endsWith(u8, base, ".zx") and !std.mem.endsWith(u8, base, ".rx")) {
        return false;
    }

    if (hasLabelsDirectory(norm)) {
        return false;
    }

    const stem = if (std.mem.endsWith(u8, base, ".zx")) zx_stem: {
        const without_ext = base[0 .. base.len - 3];

        if (std.mem.endsWith(u8, without_ext, ".d")) break :zx_stem without_ext[0 .. without_ext.len - 2];
        if (std.mem.endsWith(u8, without_ext, ".state")) break :zx_stem without_ext[0 .. without_ext.len - 6];
        if (std.mem.endsWith(u8, without_ext, ".listener")) break :zx_stem without_ext[0 .. without_ext.len - 9];

        break :zx_stem without_ext;
    } else rx_stem: {
        const without_ext = base[0 .. base.len - 3];

        if (std.mem.endsWith(u8, without_ext, ".store")) break :rx_stem without_ext[0 .. without_ext.len - 6];
        if (std.mem.endsWith(u8, without_ext, ".gateway")) break :rx_stem without_ext[0 .. without_ext.len - 8];
        if (std.mem.endsWith(u8, without_ext, ".entry")) break :rx_stem without_ext[0 .. without_ext.len - 6];

        break :rx_stem without_ext;
    };

    if (isSnakeCaseStem(stem)) return false;

    try stderr.print(
        "error[filename]: {s}:1:1: source filename must use snake_case with a valid suffix (.zx, .d.zx, .state.zx, .listener.zx, .rx, .store.rx, .gateway.rx, .entry.rx)\n",
        .{path},
    );

    return true;
}

fn resolveAbsoluteNormalized(allocator: std.mem.Allocator, io: std.Io, norm_path: []const u8) ![]const u8 {
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const resolved = try std.fs.path.resolve(allocator, &.{ cwd, norm_path });

    return try normalizeSlashesAlloc(allocator, resolved);
}

fn containsPackagePrefix(norm_path: []const u8, abs_path: []const u8, prefix_with_slashes: []const u8) bool {
    const bare = prefix_with_slashes[1..];

    return std.mem.indexOf(u8, abs_path, prefix_with_slashes) != null or
        std.mem.indexOf(u8, norm_path, prefix_with_slashes) != null or
        std.mem.startsWith(u8, norm_path, bare);
}

fn isCoreSelfHostedPath(norm_path: []const u8, abs_path: []const u8) bool {
    for (core_self_hosted_prefixes) |prefix| {
        if (containsPackagePrefix(norm_path, abs_path, prefix)) return true;
    }

    return false;
}

fn isStdPackagePath(norm_path: []const u8, abs_path: []const u8) bool {
    return containsPackagePrefix(norm_path, abs_path, "/packages/std/");
}

fn isForbiddenStdIdentifier(ident: []const u8) bool {
    for (forbidden_std_exact) |name| {
        if (std.mem.eql(u8, ident, name)) return true;
    }

    for (forbidden_std_prefixes) |prefix| {
        if (std.mem.startsWith(u8, ident, prefix)) return true;
    }

    return false;
}

fn isIdentStart(ch: u8) bool {
    return (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or ch == '_';
}

fn isIdentContinue(ch: u8) bool {
    return isIdentStart(ch) or (ch >= '0' and ch <= '9');
}

fn checkStdInterfaceBoundary(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    norm_path: []const u8,
    source: []const u8,
    stderr: *std.Io.Writer,
) !bool {
    const abs_path = try resolveAbsoluteNormalized(allocator, io, norm_path);

    if (!isStdPackagePath(norm_path, abs_path)) return false;

    var has_errors = false;
    var i: usize = 0;

    while (i < source.len) {
        const ch = source[i];

        if (ch == '/' and i + 1 < source.len and source[i + 1] == '/') {
            i += 2;

            while (i < source.len and source[i] != '\n') i += 1;

            continue;
        }

        if (ch == '/' and i + 1 < source.len and source[i + 1] == '*') {
            i += 2;

            while (i + 1 < source.len and !(source[i] == '*' and source[i + 1] == '/')) i += 1;

            i = @min(i + 2, source.len);

            continue;
        }

        if (ch == '"' or ch == '\'' or ch == '`') {
            const quote = ch;

            i += 1;

            while (i < source.len) {
                if (source[i] == '\\' and i + 1 < source.len) {
                    i += 2;

                    continue;
                }

                if (source[i] == quote) {
                    i += 1;

                    break;
                }

                i += 1;
            }

            continue;
        }

        if (isIdentStart(ch)) {
            const start = i;

            i += 1;

            while (i < source.len and isIdentContinue(source[i])) i += 1;

            const ident = source[start..i];

            if (isForbiddenStdIdentifier(ident)) {
                const loc = zx.source.locate(source, start);

                try stderr.print("error[boundary]: {s}:{d}:{d}: packages/std must not expose low-level atomic or opaque primitive '{s}'\n", .{ path, loc.line, loc.column, ident });

                has_errors = true;
            }

            continue;
        }

        i += 1;
    }

    return has_errors;
}

fn checkMicroWrapper(
    path: []const u8,
    norm_path: []const u8,
    source: []const u8,
    ast: zx.ast.Program,
    stderr: *std.Io.Writer,
) !bool {
    const base = std.fs.path.basename(norm_path);

    if (std.mem.endsWith(u8, base, ".state.zx") or std.mem.endsWith(u8, base, ".listener.zx")) return false;

    for (exempt_wrapper_names) |exempt| {
        if (std.mem.eql(u8, base, exempt)) return false;
    }

    if (ast.private_functions.len != 0 or ast.constants.len != 0 or ast.contracts.len != 0 or ast.has_store or ast.generator) {
        return false;
    }

    const body = ast.body orelse return false;

    if (body.statements.len != 1) return false;

    const stmt = body.statements[0];

    const ret_expr = switch (stmt.value) {
        .result => |maybe| maybe orelse return false,
        else => return false,
    };

    const call = switch (ret_expr.value) {
        .call => |c| c,
        else => return false,
    };

    const callee_ident = switch (call.callee.value) {
        .identifier => |id| id,
        else => return false,
    };

    if (call.arguments.len != 1) return false;

    const arg_ident = switch (call.arguments[0].value) {
        .identifier => |id| id,
        else => return false,
    };

    if (!std.mem.eql(u8, arg_ident.text, "in")) return false;

    var is_intra_pkg_import = false;

    for (ast.imports) |imp| {
        if (imp.kind == .type_only) continue;

        const is_local = std.mem.startsWith(u8, imp.path, "./") or
            std.mem.startsWith(u8, imp.path, "../") or
            std.mem.startsWith(u8, imp.path, "@/");

        if (!is_local) continue;

        for (imp.names) |imp_name| {
            if (std.mem.eql(u8, imp_name.text, callee_ident.text)) {
                is_intra_pkg_import = true;

                break;
            }
        }

        if (is_intra_pkg_import) break;
    }

    if (!is_intra_pkg_import) return false;

    const loc = zx.source.locate(source, stmt.span.start);

    try stderr.print(
        "error[micro-wrapper]: {s}:{d}:{d}: pure forwarding wrapper delegates directly to '{s}'; import or call the target directly instead\n",
        .{ path, loc.line, loc.column, callee_ident.text },
    );

    return true;
}

fn isRegularFile(io: std.Io, path: []const u8) bool {
    const info = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch return false;

    return info.kind == .file;
}

fn hasLocalNativeInterface(allocator: std.mem.Allocator, io: std.Io, abs_file: []const u8, mod_name: []const u8) !bool {
    if (mod_name.len == 0) return false;

    const interface_name = try std.fmt.allocPrint(allocator, "{s}.d.zx", .{mod_name});
    var cursor = std.fs.path.dirname(abs_file) orelse return false;

    while (true) {
        const direct = try std.fs.path.join(allocator, &.{ cursor, interface_name });

        if (isRegularFile(io, direct)) return true;

        const src_iface = try std.fs.path.join(allocator, &.{ cursor, "src", interface_name });

        if (isRegularFile(io, src_iface)) return true;

        const manifest = try std.fs.path.join(allocator, &.{ cursor, "pkg.yaml" });

        if (isRegularFile(io, manifest)) return false;

        cursor = std.fs.path.dirname(cursor) orelse break;
    }

    return false;
}

fn isWhitelistedAtomicFile(norm_path: []const u8, abs_path: []const u8) bool {
    for (atomic_escape_whitelist) |allowed| {
        if (std.mem.endsWith(u8, abs_path, allowed) or std.mem.endsWith(u8, norm_path, allowed[1..])) {
            return true;
        }
    }

    return false;
}

fn isForbiddenMemoryMember(member: []const u8) bool {
    for (forbidden_memory_prefixes) |prefix| {
        if (std.mem.startsWith(u8, member, prefix)) return true;
    }

    for (forbidden_memory_suffixes) |suffix| {
        if (std.mem.endsWith(u8, member, suffix)) return true;
    }

    return false;
}

const BoundaryWalkContext = struct {
    path: []const u8,
    source: []const u8,
    stderr: *std.Io.Writer,
    memory_aliases: []const []const u8,
    bytes_aliases: []const []const u8,
    has_errors: bool = false,
    fn matchesAlias(aliases: []const []const u8, name: []const u8) bool {
        for (aliases) |alias| {
            if (std.mem.eql(u8, alias, name)) return true;
        }

        return false;
    }
    fn reportEscape(self: *BoundaryWalkContext, span: zx.Span, target: []const u8, member: []const u8) !void {
        const loc = zx.source.locate(self.source, span.start);

        try self.stderr.print(
            "error[boundary]: {s}:{d}:{d}: forbidden low-level memory/atomic escape '{s}.{s}'\n",
            .{ self.path, loc.line, loc.column, target, member },
        );

        self.has_errors = true;
    }

    fn walkExpr(self: *BoundaryWalkContext, expr: *const zx.ast.Expression) anyerror!void {
        switch (expr.value) {
            .number, .string, .char, .boolean, .null_value, .identifier => {},
            .capture => |inner| try self.walkExpr(inner),
            .propagate => |inner| try self.walkExpr(inner),
            .task => |inner| try self.walkExpr(inner),
            .await_task => |inner| try self.walkExpr(inner),
            .cancel_task => |inner| try self.walkExpr(inner),
            .field => |fld| try self.walkExpr(fld.target),
            .index => |idx| {
                try self.walkExpr(idx.target);
                try self.walkExpr(idx.index);
            },
            .range => |rng| {
                try self.walkExpr(rng.start);
                try self.walkExpr(rng.end);
            },
            .list => |items| {
                for (items) |item| try self.walkExpr(item);
            },
            .call => |call| {
                switch (call.callee.value) {
                    .field => |fld| switch (fld.target.value) {
                        .identifier => |id| {
                            if (matchesAlias(self.memory_aliases, id.text) and isForbiddenMemoryMember(fld.name.text)) {
                                try self.reportEscape(expr.span, id.text, fld.name.text);
                            } else if (matchesAlias(self.bytes_aliases, id.text) and std.mem.startsWith(u8, fld.name.text, "loadAtomic")) {
                                try self.reportEscape(expr.span, id.text, fld.name.text);
                            }
                        },
                        else => {},
                    },
                    else => {},
                }

                try self.walkExpr(call.callee);
                for (call.arguments) |arg| try self.walkExpr(arg);
            },
            .lambda => |lam| try self.walkExpr(lam.body),
            .state_block => |blk| try self.walkBlock(blk),
            .template => |parts| {
                for (parts) |part| switch (part) {
                    .text => {},
                    .expression => |inner| try self.walkExpr(inner),
                };
            },
            .unary => |un| try self.walkExpr(un.operand),
            .binary => |bin| {
                try self.walkExpr(bin.left);
                try self.walkExpr(bin.right);
            },
            .pipeline => |pipe| {
                try self.walkExpr(pipe.input);
                try self.walkExpr(pipe.stage);
            },
            .conditional => |cond| {
                try self.walkExpr(cond.condition);
                try self.walkExpr(cond.yes);
                try self.walkExpr(cond.no);
            },
            .match_expr => |m| {
                if (m.subject) |sub| try self.walkExpr(sub);

                for (m.arms) |arm| {
                    try self.walkExpr(arm.condition);
                    try self.walkExpr(arm.result);
                }

                try self.walkExpr(m.fallback);
            },
            .object => |fields| {
                for (fields) |fld| try self.walkExpr(fld.value);
            },
            .map => |entries| {
                for (entries) |entry| {
                    try self.walkExpr(entry.key);
                    try self.walkExpr(entry.value);
                }
            },
        }
    }

    fn walkStmt(self: *BoundaryWalkContext, stmt: zx.ast.Statement) anyerror!void {
        switch (stmt.value) {
            .evaluate => |expr| try self.walkExpr(expr),
            .state_update => |upd| {
                try self.walkExpr(upd.target);
                try self.walkExpr(upd.value);
            },
            .constant => |c| try self.walkExpr(c.value),
            .destructure => |d| try self.walkExpr(d.value),
            .branch => |br| {
                try self.walkExpr(br.condition);
                try self.walkBlock(br.yes);
                if (br.no) |else_blk| try self.walkBlock(else_blk);
            },
            .switch_stmt => |sw| {
                try self.walkExpr(sw.subject);

                for (sw.cases) |case_item| {
                    if (case_item.value) |val| try self.walkExpr(val);
                    try self.walkBlock(case_item.body);
                }
            },
            .store_set => |ss| {
                try self.walkExpr(ss.target);
                try self.walkExpr(ss.value);
            },
            .result => |maybe| {
                if (maybe) |expr| try self.walkExpr(expr);
            },
            .yield_value => |expr| try self.walkExpr(expr),
            .yield_all => |expr| try self.walkExpr(expr),
        }
    }
    fn walkBlock(self: *BoundaryWalkContext, blk: zx.ast.Block) anyerror!void {
        for (blk.statements) |stmt| {
            try self.walkStmt(stmt);
        }
    }
};

fn checkZxBoundary(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    norm_path: []const u8,
    source: []const u8,
    ast: zx.ast.Program,
    stderr: *std.Io.Writer,
) !bool {
    const abs_path = try resolveAbsoluteNormalized(allocator, io, norm_path);
    const in_core = isCoreSelfHostedPath(norm_path, abs_path);
    var has_errors = false;
    var memory_aliases: std.ArrayList([]const u8) = .empty;
    var bytes_aliases: std.ArrayList([]const u8) = .empty;

    try memory_aliases.append(allocator, "memory");
    try bytes_aliases.append(allocator, "bytes");

    for (ast.imports) |imp| {
        if (std.mem.startsWith(u8, imp.path, "zig:")) {
            const mod_name = imp.path["zig:".len..];
            const allowed = !in_core and try hasLocalNativeInterface(allocator, io, abs_path, mod_name);

            if (!allowed) {
                const loc = zx.source.locate(source, imp.span.start);

                try stderr.print(
                    "error[boundary]: {s}:{d}:{d}: forbidden 'zig:*' import '{s}'; use std:* or pure ZX instead\n",
                    .{ path, loc.line, loc.column, imp.path },
                );

                has_errors = true;
            }
        }

        if (imp.kind != .type_only and (std.mem.eql(u8, imp.path, "std:memory") or std.mem.eql(u8, imp.path, "memory"))) {
            for (imp.names) |id| try memory_aliases.append(allocator, id.text);
        }

        if (imp.kind != .type_only and std.mem.eql(u8, imp.path, "std:bytes")) {
            for (imp.names) |id| try bytes_aliases.append(allocator, id.text);
        }
    }

    if (isWhitelistedAtomicFile(norm_path, abs_path)) {
        return has_errors;
    }

    var walker = BoundaryWalkContext{
        .path = path,
        .source = source,
        .stderr = stderr,
        .memory_aliases = memory_aliases.items,
        .bytes_aliases = bytes_aliases.items,
    };

    for (ast.constants) |c| try walker.walkExpr(c.value);
    for (ast.private_functions) |pf| try walker.walkBlock(pf.body);
    if (ast.body) |body| try walker.walkBlock(body);

    return has_errors or walker.has_errors;
}
