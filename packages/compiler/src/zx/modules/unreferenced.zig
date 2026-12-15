const std = @import("std");
const dsl = @import("dsl");
const zx = @import("zx");
const project = @import("project.zig");

pub const ExportKind = enum {
    constant,
    @"type",
    enumeration,
    function,
    pub fn label(self: ExportKind) []const u8 {
        return switch (self) {
            .constant => "constant",
            .@"type" => "type",
            .enumeration => "enum",
            .function => "function",
        };
    }
};

pub const DeclaredExport = struct {
    path: []const u8,
    kind: ExportKind,
    name: []const u8,
    line: usize,
    col: usize,
    self_used: bool,
};

pub const FindingKind = enum {
    unreferenced_file,
    unreferenced_export,
};

pub const Finding = struct {
    kind: FindingKind,
    export_kind: ?ExportKind = null,
    path: []const u8,
    name: []const u8 = "",
    line: usize = 1,
    col: usize = 1,
};

pub const Report = struct {
    arena: std.heap.ArenaAllocator,
    findings: []const Finding,
    pub fn deinit(self: *Report) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn formatFinding(writer: *std.Io.Writer, finding: Finding) !void {
    if (finding.kind == .unreferenced_file) {
        try writer.print(
            "{s}:1:1: warning[unreferenced-file]: module is not reachable from any entry\n",
            .{finding.path},
        );
    } else {
        try writer.print(
            "{s}:{d}:{d}: warning[unreferenced-export]: exported {s} '{s}' is not referenced\n",
            .{ finding.path, finding.line, finding.col, finding.export_kind.?.label(), finding.name },
        );
    }
}

const TokenKind = enum { identifier, symbol };

const Token = struct {
    kind: TokenKind,
    text: []const u8,
    line: usize,
    col: usize,
    brace_depth: usize,
};

fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

fn isIdentPart(c: u8) bool {
    return isIdentStart(c) or (c >= '0' and c <= '9');
}

fn tokenizeZx(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error![]const Token {
    var tokens: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    var line: usize = 1;
    var col: usize = 1;
    var brace_depth: usize = 0;

    while (i < source.len) {
        const c = source[i];

        if (c == '\n') {
            line += 1;
            col = 1;
            i += 1;

            continue;
        }

        if (c == ' ' or c == '\t' or c == '\r') {
            col += 1;
            i += 1;

            continue;
        }

        if (c == '/' and i + 1 < source.len and source[i + 1] == '/') {
            i += 2;
            col += 2;

            while (i < source.len and source[i] != '\n') {
                i += 1;
                col += 1;
            }

            continue;
        }

        if (c == '/' and i + 1 < source.len and source[i + 1] == '*') {
            i += 2;
            col += 2;

            while (i < source.len) {
                if (source[i] == '*' and i + 1 < source.len and source[i + 1] == '/') {
                    i += 2;
                    col += 2;

                    break;
                }

                if (source[i] == '\n') {
                    line += 1;
                    col = 1;
                } else {
                    col += 1;
                }

                i += 1;
            }

            continue;
        }

        if (c == '"' or c == '\'' or c == '`') {
            const quote = c;

            i += 1;
            col += 1;

            while (i < source.len) {
                const ch = source[i];

                if (ch == '\\' and i + 1 < source.len) {
                    if (source[i + 1] == '\n') {
                        line += 1;
                        col = 1;
                    } else {
                        col += 2;
                    }

                    i += 2;

                    continue;
                }

                if (ch == '\n') {
                    line += 1;
                    col = 1;
                } else {
                    col += 1;
                }

                i += 1;

                if (ch == quote) break;
            }

            continue;
        }

        if (isIdentStart(c)) {
            const start = i;
            const start_col = col;

            while (i < source.len and isIdentPart(source[i])) {
                i += 1;
                col += 1;
            }

            try tokens.append(allocator, .{
                .kind = .identifier,
                .text = source[start..i],
                .line = line,
                .col = start_col,
                .brace_depth = brace_depth,
            });

            continue;
        }

        if (c >= '0' and c <= '9') {
            while (i < source.len and (isIdentPart(source[i]) or source[i] == '.')) {
                i += 1;
                col += 1;
            }

            continue;
        }

        if (c == '{') {
            brace_depth += 1;
        } else if (c == '}' and brace_depth > 0) {
            brace_depth -= 1;
        }

        try tokens.append(allocator, .{
            .kind = .symbol,
            .text = source[i .. i + 1],
            .line = line,
            .col = col,
            .brace_depth = brace_depth,
        });

        i += 1;
        col += 1;
    }

    return tokens.toOwnedSlice(allocator);
}

pub fn scanZxExports(allocator: std.mem.Allocator, scratch: std.mem.Allocator, path: []const u8, source: []const u8) std.mem.Allocator.Error![]const DeclaredExport {
    var temp = std.heap.ArenaAllocator.init(scratch);

    defer temp.deinit();

    const ta = temp.allocator();
    const tokens = try tokenizeZx(ta, source);
    var counts: std.StringHashMapUnmanaged(usize) = .empty;
    var has_default = false;

    for (tokens, 0..) |tok, idx| {
        if (tok.kind == .identifier) {
            const gop = try counts.getOrPut(ta, tok.text);

            if (!gop.found_existing) gop.value_ptr.* = 0;

            gop.value_ptr.* += 1;
        }

        if (tok.brace_depth == 0 and tok.kind == .identifier and std.mem.eql(u8, tok.text, "export")) {
            if (idx + 1 < tokens.len and tokens[idx + 1].kind == .identifier and std.mem.eql(u8, tokens[idx + 1].text, "default")) {
                has_default = true;
            }
        }
    }

    var results: std.ArrayList(DeclaredExport) = .empty;

    for (tokens, 0..) |tok, idx| {
        if (tok.brace_depth != 0 or tok.kind != .identifier or !std.mem.eql(u8, tok.text, "export")) continue;
        if (idx + 2 >= tokens.len) continue;

        const kind_tok = tokens[idx + 1];
        const name_tok = tokens[idx + 2];

        if (kind_tok.kind != .identifier or name_tok.kind != .identifier) continue;

        const kind: ExportKind = if (std.mem.eql(u8, kind_tok.text, "const"))
            .constant

        else if (std.mem.eql(u8, kind_tok.text, "type"))
            .@"type"
        else if (std.mem.eql(u8, kind_tok.text, "enum"))
            .enumeration
        else if (std.mem.eql(u8, kind_tok.text, "function"))
            .function
        else
            continue;

        if (has_default and kind == .@"type" and (std.mem.eql(u8, name_tok.text, "Input") or std.mem.eql(u8, name_tok.text, "Output"))) {
            continue;
        }

        const total = counts.get(name_tok.text) orelse 0;

        try results.append(allocator, .{
            .path = path,
            .kind = kind,
            .name = try allocator.dupe(u8, name_tok.text),
            .line = name_tok.line,
            .col = name_tok.col,
            .self_used = total > 1,
        });
    }

    return results.toOwnedSlice(allocator);
}

pub const Collector = struct {
    arena: std.heap.ArenaAllocator,
    all_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    reachable_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    entry_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    wildcard_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    referenced_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    exports: std.ArrayList(DeclaredExport) = .empty,
    exports_index: std.StringHashMapUnmanaged(usize) = .empty,
    pub const ReferencePair = struct { path: []const u8, name: []const u8 };

    pub fn init(backing: std.mem.Allocator) Collector {
        return .{ .arena = std.heap.ArenaAllocator.init(backing) };
    }

    pub fn deinit(self: *Collector) void {
        self.arena.deinit();

        self.* = undefined;
    }

    fn alloc(self: *Collector) std.mem.Allocator {
        return self.arena.allocator();
    }
    fn addPath(self: *Collector, map: *std.StringArrayHashMapUnmanaged(void), path: []const u8) std.mem.Allocator.Error![]const u8 {
        const gop = try map.getOrPut(self.alloc(), path);

        if (!gop.found_existing) {
            gop.key_ptr.* = try self.alloc().dupe(u8, path);
        }

        return gop.key_ptr.*;
    }
    pub fn markAll(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.all_set, path);
    }
    pub fn markReachable(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.reachable_set, path);
    }
    pub fn markEntry(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.entry_set, path);
    }
    pub fn markWildcard(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.wildcard_set, path);
    }
    pub fn markReference(self: *Collector, path: []const u8, name: []const u8) std.mem.Allocator.Error!void {
        if (path.len == 0 or name.len == 0) return;

        const key = try std.fmt.allocPrint(self.alloc(), "{s}\x00{s}", .{ path, name });

        _ = try self.referenced_set.getOrPut(self.alloc(), key);
    }
    fn hasReference(self: *const Collector, path: []const u8, name: []const u8) bool {
        var stack_buf: [512]u8 = undefined;

        if (path.len + 1 + name.len <= stack_buf.len) {
            @memcpy(stack_buf[0..path.len], path);

            stack_buf[path.len] = 0;

            @memcpy(stack_buf[path.len + 1 ..][0..name.len], name);

            return self.referenced_set.contains(stack_buf[0 .. path.len + 1 + name.len]);
        }

        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const key = std.fmt.allocPrint(arena.allocator(), "{s}\x00{s}", .{ path, name }) catch return false;

        return self.referenced_set.contains(key);
    }
    pub fn recordExportDecl(self: *Collector, decl: DeclaredExport) std.mem.Allocator.Error!void {
        const owned_path = try self.alloc().dupe(u8, decl.path);
        const key = try std.fmt.allocPrint(self.alloc(), "{s}\x00{s}\x00{d}\x00{d}", .{ owned_path, decl.name, decl.line, decl.col });
        const gop = try self.exports_index.getOrPut(self.alloc(), key);

        if (gop.found_existing) {
            if (decl.self_used) self.exports.items[gop.value_ptr.*].self_used = true;

            return;
        }

        gop.value_ptr.* = self.exports.items.len;

        try self.exports.append(self.alloc(), .{
            .path = owned_path,
            .kind = decl.kind,
            .name = try self.alloc().dupe(u8, decl.name),
            .line = decl.line,
            .col = decl.col,
            .self_used = decl.self_used,
        });
    }

    pub fn recordExports(self: *Collector, path: []const u8, source: []const u8) std.mem.Allocator.Error!void {
        const owned_path = try self.addPath(&self.reachable_set, path);
        const found = try scanZxExports(self.alloc(), self.arena.child_allocator, owned_path, source);

        for (found) |decl| try self.recordExportDecl(decl);
    }
    pub fn recordRxGraph(self: *Collector, deps: anytype, sources: []const project.Source, rx_modules: anytype, stores: anytype, prefetched: anytype, exports_list: anytype) std.mem.Allocator.Error!void {
        _ = stores;
        _ = exports_list;

        const paths = deps.modules.items(.path);
        const edge_lists = deps.modules.items(.dependencies);

        for (paths) |p| try self.markAll(p);
        if (deps.entry < paths.len) try self.markEntry(paths[deps.entry]);

        for (deps.additional_roots) |root_row| {
            if (root_row < paths.len) try self.markEntry(paths[root_row]);
        }

        for (deps.order) |row| {
            if (row >= paths.len) continue;

            const owner_path = paths[row];

            try self.markReachable(owner_path);

            if (row < deps.sources.zx_count) {
                const src_text = sources[row].original orelse sources[row].source;

                try self.recordExports(owner_path, src_text);

                if (prefetched.get(row)) |version| {
                    switch (version.result.*) {
                        .native => |*native| try self.recordZxHeader(native.value.parsed.header(), sources[row].source, edge_lists[row], paths),
                        .indexed => |*indexed| try self.recordZxHeader(indexed.header(), sources[row].source, edge_lists[row], paths),
                    }
                }
            } else if (row < deps.sources.rx_end) {
                const mod_row = row - deps.sources.zx_count;

                if (mod_row < rx_modules.len) {
                    try self.recordRxModule(rx_modules[mod_row].node, edge_lists[row], paths);
                }
            }
        }
    }
    fn recordZxHeader(self: *Collector, header: anytype, source_text: []const u8, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        const count = header.importCount();

        for (0..count) |i| {
            const imp = project.import_view.get(header, i);
            var target_path: ?[]const u8 = null;

            for (edges) |edge| {
                if (edge.target == .source and edge.location.offset == imp.span.start) {
                    const target_row = edge.target.source;

                    if (target_row < paths.len) target_path = paths[target_row];

                    break;
                }
            }

            const target = target_path orelse continue;

            if (imp.wildcard) {
                try self.markWildcard(target);

                continue;
            }

            const is_braced = imp.span.end <= source_text.len and imp.span.start < imp.span.end and
                std.mem.indexOfScalar(u8, source_text[imp.span.start..imp.span.end], '{') != null;

            if (imp.kind == .function and !is_braced and !imp.exported) {
                continue;
            }

            const name_count = imp.nameCount();

            for (0..name_count) |k| {
                const orig = header.importSourceAt(i, k).text;

                try self.markReference(target, orig);
            }
        }
    }

    fn recordRxModule(self: *Collector, root_node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        var aliases: std.StringHashMapUnmanaged([]const u8) = .empty;

        try self.collectRxAliases(&aliases, ta, root_node, edges, paths);
        try self.scanRxNode(&aliases, root_node, edges, paths);
    }
    fn findSourceEdge(edges: anytype, paths: []const []const u8, offset: usize) ?struct { path: []const u8, named: bool } {
        for (edges) |edge| {
            if (edge.target == .source and edge.location.offset == offset) {
                const idx = edge.target.source;

                if (idx < paths.len) return .{ .path = paths[idx], .named = edge.named };
            }
        }

        return null;
    }

    fn findAttr(node: dsl.ast.Node, name: []const u8) ?dsl.ast.Attribute {
        for (node.attributes) |attr| {
            if (std.mem.eql(u8, attr.name, name)) return attr;
        }

        return null;
    }
    fn collectRxAliases(self: *Collector, aliases: *std.StringHashMapUnmanaged([]const u8), ta: std.mem.Allocator, node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        if (std.mem.eql(u8, node.name, "Type")) {
            if (findAttr(node, "from")) |from_attr| {
                if (findAttr(node, "as")) |as_attr| {
                    if (findSourceEdge(edges, paths, from_attr.value_location.offset)) |found| {
                        try aliases.put(ta, as_attr.value, found.path);
                    }
                }
            }
        }

        for (node.children) |child| {
            try self.collectRxAliases(aliases, ta, child, edges, paths);
        }
    }
    fn scanRxNode(self: *Collector, aliases: *const std.StringHashMapUnmanaged([]const u8), node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        if (std.mem.eql(u8, node.name, "Call")) {
            if (findAttr(node, "fn")) |fn_attr| {
                if (findSourceEdge(edges, paths, fn_attr.value_location.offset)) |found| {
                    if (found.named) {
                        if (std.mem.lastIndexOfScalar(u8, fn_attr.value, '.')) |dot| {
                            try self.markReference(found.path, fn_attr.value[dot + 1 ..]);
                        }
                    }
                }
            }
        }

        for (node.attributes) |attr| {
            if (attr.kind == .expression) {
                try self.scanRxExpressionAliases(aliases, attr.value);
            }
        }

        for (node.children) |child| {
            try self.scanRxNode(aliases, child, edges, paths);
        }
    }
    fn scanRxExpressionAliases(self: *Collector, aliases: *const std.StringHashMapUnmanaged([]const u8), expr: []const u8) std.mem.Allocator.Error!void {
        var i: usize = 0;

        while (i < expr.len) {
            const c = expr[i];

            if (c == '"' or c == '\'' or c == '`') {
                const quote = c;

                i += 1;

                while (i < expr.len) {
                    if (expr[i] == '\\' and i + 1 < expr.len) {
                        i += 2;

                        continue;
                    }

                    const ch = expr[i];

                    i += 1;

                    if (ch == quote) break;
                }

                continue;
            }

            if (isIdentStart(c)) {
                const start = i;

                while (i < expr.len and isIdentPart(expr[i])) i += 1;

                const ident = expr[start..i];
                var j = i;

                while (j < expr.len and (expr[j] == ' ' or expr[j] == '\t' or expr[j] == '\n' or expr[j] == '\r')) j += 1;

                if (j < expr.len and expr[j] == '.') {
                    j += 1;

                    while (j < expr.len and (expr[j] == ' ' or expr[j] == '\t' or expr[j] == '\n' or expr[j] == '\r')) j += 1;

                    if (j < expr.len and isIdentStart(expr[j])) {
                        const m_start = j;

                        while (j < expr.len and isIdentPart(expr[j])) j += 1;

                        const member = expr[m_start..j];

                        if (aliases.get(ident)) |target_path| {
                            try self.markReference(target_path, member);
                        }
                    }
                }

                continue;
            }

            i += 1;
        }
    }
    pub fn buildReport(self: *const Collector, backing: std.mem.Allocator, extra_all_files: []const []const u8) std.mem.Allocator.Error!Report {
        var arena = std.heap.ArenaAllocator.init(backing);

        errdefer arena.deinit();

        const ra = arena.allocator();
        var findings: std.ArrayList(Finding) = .empty;
        var seen_files: std.StringHashMapUnmanaged(void) = .empty;

        for (self.all_set.keys()) |path| {
            if (std.mem.endsWith(u8, path, ".d.zx")) continue;
            if ((try seen_files.getOrPut(ra, path)).found_existing) continue;

            if (!self.reachable_set.contains(path)) {
                try findings.append(ra, .{
                    .kind = .unreferenced_file,
                    .path = try ra.dupe(u8, path),
                });
            }
        }

        for (extra_all_files) |path| {
            if (std.mem.endsWith(u8, path, ".d.zx")) continue;
            if ((try seen_files.getOrPut(ra, path)).found_existing) continue;

            if (!self.reachable_set.contains(path)) {
                try findings.append(ra, .{
                    .kind = .unreferenced_file,
                    .path = try ra.dupe(u8, path),
                });
            }
        }

        for (self.exports.items) |decl| {
            if (self.entry_set.contains(decl.path)) continue;
            if (self.wildcard_set.contains(decl.path)) continue;
            if (decl.self_used) continue;
            if (self.hasReference(decl.path, decl.name)) continue;

            try findings.append(ra, .{
                .kind = .unreferenced_export,
                .export_kind = decl.kind,
                .path = try ra.dupe(u8, decl.path),
                .name = try ra.dupe(u8, decl.name),
                .line = decl.line,
                .col = decl.col,
            });
        }

        const owned = try findings.toOwnedSlice(ra);

        std.mem.sort(Finding, owned, {}, struct {
            fn lessThan(_: void, a: Finding, b: Finding) bool {
                const path_ord = std.mem.order(u8, a.path, b.path);

                if (path_ord != .eq) return path_ord == .lt;
                if (a.line != b.line) return a.line < b.line;
                if (a.col != b.col) return a.col < b.col;

                return std.mem.order(u8, a.name, b.name) == .lt;
            }
        }.lessThan);

        return .{ .arena = arena, .findings = owned };
    }
    pub fn writeJson(self: *const Collector, io: std.Io, out_path: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        var refs: std.ArrayList(ReferencePair) = .empty;

        for (self.referenced_set.keys()) |key| {
            if (std.mem.indexOfScalar(u8, key, 0)) |sep| {
                try refs.append(ta, .{ .path = key[0..sep], .name = key[sep + 1 ..] });
            }
        }

        const ExportRow = struct {
            path: []const u8,
            kind: []const u8,
            name: []const u8,
            line: usize,
            col: usize,
            self_used: bool,
        };

        var export_rows = try ta.alloc(ExportRow, self.exports.items.len);

        for (self.exports.items, 0..) |decl, idx| {
            export_rows[idx] = .{
                .path = decl.path,
                .kind = decl.kind.label(),
                .name = decl.name,
                .line = decl.line,
                .col = decl.col,
                .self_used = decl.self_used,
            };
        }

        const Payload = struct {
            all_files: []const []const u8,
            reachable_files: []const []const u8,
            entry_files: []const []const u8,
            wildcards: []const []const u8,
            referenced: []const ReferencePair,
            exports: []const ExportRow,
        };

        const data = try std.json.Stringify.valueAlloc(ta, Payload{
            .all_files = self.all_set.keys(),
            .reachable_files = self.reachable_set.keys(),
            .entry_files = self.entry_set.keys(),
            .wildcards = self.wildcard_set.keys(),
            .referenced = refs.items,
            .exports = export_rows,
        }, .{});

        if (std.fs.path.dirname(out_path)) |dir| {
            if (dir.len != 0) try std.Io.Dir.cwd().createDirPath(io, dir);
        }

        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = data });
    }
    pub fn recordZxProject(self: *Collector, analyzed: anytype, sources: []const project.Source, entry_path: []const u8) std.mem.Allocator.Error!void {
        try self.markEntry(entry_path);

        for (analyzed.modules) |mod| {
            try self.markAll(mod.path);
            try self.markReachable(mod.path);

            var mod_source: ?[]const u8 = null;

            for (sources) |src| {
                if (std.mem.eql(u8, src.path, mod.path)) {
                    mod_source = src.original orelse src.source;

                    break;
                }
            }

            if (mod_source) |text| {
                try self.recordExports(mod.path, text);
            }

            for (mod.imports) |imp| {
                if (imp.target.kind != .source) continue;

                if (imp.wildcard) {
                    try self.markWildcard(imp.target.path);

                    continue;
                }

                const is_braced = if (mod_source) |text|
                    imp.span.end <= text.len and imp.span.start < imp.span.end and
                        std.mem.indexOfScalar(u8, text[imp.span.start..imp.span.end], '{') != null

                else
                    imp.names.len > 1 or imp.exported;

                if (imp.kind == .function and !is_braced and !imp.exported) continue;

                const names = if (imp.source_names.len != 0) imp.source_names else imp.names;

                for (names) |orig| {
                    try self.markReference(imp.target.path, orig);
                }
            }
        }
    }
    pub fn mergeFrom(self: *Collector, other: *const Collector, member_root: []const u8, base_root: []const u8) std.mem.Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();

        for (other.all_set.keys()) |path| {
            try self.markAll(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.reachable_set.keys()) |path| {
            try self.markReachable(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.entry_set.keys()) |path| {
            try self.markEntry(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.wildcard_set.keys()) |path| {
            try self.markWildcard(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.referenced_set.keys()) |key| {
            if (std.mem.indexOfScalar(u8, key, 0)) |sep| {
                const norm_path = try normalizeWorkspacePath(ta, key[0..sep], member_root, base_root);

                try self.markReference(norm_path, key[sep + 1 ..]);
            }
        }

        for (other.exports.items) |decl| {
            const norm_path = try normalizeWorkspacePath(ta, decl.path, member_root, base_root);

            try self.recordExportDecl(.{
                .path = norm_path,
                .kind = decl.kind,
                .name = decl.name,
                .line = decl.line,
                .col = decl.col,
                .self_used = decl.self_used,
            });
        }
    }
    pub fn mergeJson(self: *Collector, json_bytes: []const u8, scope: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        const parsed = try std.json.parseFromSlice(std.json.Value, ta, json_bytes, .{});

        if (parsed.value != .object) return error.InvalidUnreferencedReport;

        const obj = parsed.value.object;

        if (obj.get("all_files") == null and obj.get("unreferenced_files") != null) {
            try self.mergeSummaryObject(ta, obj, scope);

            return;
        }

        try self.mergeStringArrayField(ta, obj, "all_files", scope, markAll);
        try self.mergeStringArrayField(ta, obj, "reachable_files", scope, markReachable);
        try self.mergeStringArrayField(ta, obj, "entry_files", scope, markEntry);
        try self.mergeStringArrayField(ta, obj, "wildcards", scope, markWildcard);

        if (obj.get("referenced")) |refs_val| {
            if (refs_val == .array) {
                for (refs_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";
                    const name = jsonString(item.object.get("name")) orelse "";

                    if (raw_path.len == 0 or name.len == 0) continue;
                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);

                    try self.markReference(path, name);
                }
            }
        }

        if (obj.get("exports")) |exports_val| {
            if (exports_val == .array) {
                for (exports_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";

                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);
                    const name = jsonString(item.object.get("name")) orelse continue;
                    const kind_str = jsonString(item.object.get("kind")) orelse "constant";
                    const line = jsonUsize(item.object.get("line")) orelse 1;
                    const col = jsonUsize(item.object.get("col")) orelse 1;
                    const self_used = jsonBool(item.object.get("self_used")) orelse false;

                    try self.recordExportDecl(.{
                        .path = path,
                        .kind = parseExportKind(kind_str),
                        .name = name,
                        .line = line,
                        .col = col,
                        .self_used = self_used,
                    });
                }
            }
        }
    }
    fn mergeSummaryObject(self: *Collector, ta: std.mem.Allocator, obj: std.json.ObjectMap, scope: []const u8) !void {
        try self.mergeStringArrayField(ta, obj, "unreferenced_files", scope, markAll);

        if (obj.get("unreferenced_exports")) |exports_val| {
            if (exports_val == .array) {
                for (exports_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";

                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);
                    const name = jsonString(item.object.get("name")) orelse continue;
                    const kind_str = jsonString(item.object.get("kind")) orelse "constant";
                    const line = jsonUsize(item.object.get("line")) orelse 1;
                    const col = jsonUsize(item.object.get("col")) orelse 1;

                    try self.recordExportDecl(.{
                        .path = path,
                        .kind = parseExportKind(kind_str),
                        .name = name,
                        .line = line,
                        .col = col,
                        .self_used = false,
                    });
                }
            }
        }
    }
    fn mergeStringArrayField(self: *Collector, ta: std.mem.Allocator, obj: std.json.ObjectMap, field_name: []const u8, scope: []const u8, add_fn: *const fn (*Collector, []const u8) std.mem.Allocator.Error!void) !void {
        const arr_val = obj.get(field_name) orelse return;

        if (arr_val != .array) return;

        for (arr_val.array.items) |item| {
            const raw_path = jsonString(item) orelse continue;

            if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

            const path = try remapPackagePath(ta, raw_path, scope);

            try add_fn(self, path);
        }
    }
};

fn jsonString(maybe: ?std.json.Value) ?[]const u8 {
    const val = maybe orelse return null;

    return if (val == .string) val.string else null;
}

fn jsonUsize(maybe: ?std.json.Value) ?usize {
    const val = maybe orelse return null;

    return switch (val) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

fn jsonBool(maybe: ?std.json.Value) ?bool {
    const val = maybe orelse return null;

    return if (val == .bool) val.bool else null;
}

fn parseExportKind(label: []const u8) ExportKind {
    if (std.mem.eql(u8, label, "type")) return .@"type";
    if (std.mem.eql(u8, label, "enum")) return .enumeration;
    if (std.mem.eql(u8, label, "function")) return .function;

    return .constant;
}

pub fn isTestFixturePath(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "fixtures/") or std.mem.startsWith(u8, path, "probe/");
}

pub fn remapPackagePath(allocator: std.mem.Allocator, path: []const u8, scope: []const u8) std.mem.Allocator.Error![]const u8 {
    if (path.len == 0 or scope.len == 0 or std.mem.eql(u8, scope, "compiler") or std.mem.eql(u8, scope, "test")) {
        return path;
    }

    const Mapping = struct { from: []const u8, to: []const u8 };

    const mappings = [_]Mapping{
        .{ .from = "compiler_rules/inputs/", .to = "inputs/" },
        .{ .from = "compiler_rules/source_abi/", .to = "backends/zig/source_abi/" },
        .{ .from = "compiler_rules/", .to = "zx/modules/" },
        .{ .from = "compiler_path/", .to = "zx/modules/path/" },
        .{ .from = "lint_rules/", .to = "lint/" },
        .{ .from = "package_rules/", .to = "pkgs/" },
    };

    for (mappings) |m| {
        if (std.mem.startsWith(u8, path, m.from)) {
            return std.fmt.allocPrint(allocator, "{s}{s}", .{ m.to, path[m.from.len..] });
        }
    }

    const shared_prefixes = [_][]const u8{ "core/", "genz/", "memory/", "genz_rows/" };

    for (shared_prefixes) |prefix| {
        if (std.mem.startsWith(u8, path, prefix)) return path;
    }

    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ scope, path });
}

pub fn normalizeWorkspacePath(allocator: std.mem.Allocator, path: []const u8, member_root: []const u8, base_root: []const u8) std.mem.Allocator.Error![]const u8 {
    const resolved = if (std.fs.path.isAbsolute(path))
        try allocator.dupe(u8, path)
    else
        try std.fs.path.resolve(allocator, &.{ member_root, path });

    std.mem.replaceScalar(u8, resolved, '\\', '/');

    const base_copy = try allocator.dupe(u8, base_root);

    std.mem.replaceScalar(u8, base_copy, '\\', '/');

    const trimmed_base = std.mem.trimEnd(u8, base_copy, "/");

    if (trimmed_base.len != 0 and std.mem.startsWith(u8, resolved, trimmed_base)) {
        if (resolved.len == trimmed_base.len) return "";
        if (resolved[trimmed_base.len] == '/') return resolved[trimmed_base.len + 1 ..];
    }

    return resolved;
}

pub fn formatMergedJson(allocator: std.mem.Allocator, manifest_count: usize, collector: *const Collector, report: *const Report) ![]u8 {
    var files: std.ArrayList([]const u8) = .empty;

    const ExportRow = struct {
        path: []const u8,
        kind: []const u8,
        name: []const u8,
        line: usize,
        col: usize,
        self_used: bool,
    };

    var export_rows: std.ArrayList(ExportRow) = .empty;

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_file) {
            try files.append(allocator, finding.path);
        } else {
            try export_rows.append(allocator, .{
                .path = finding.path,
                .kind = finding.export_kind.?.label(),
                .name = finding.name,
                .line = finding.line,
                .col = finding.col,
                .self_used = false,
            });
        }
    }

    const MergedPayload = struct {
        manifests: usize,
        all_files_count: usize,
        reachable_files_count: usize,
        exports_count: usize,
        unreferenced_files: []const []const u8,
        unreferenced_exports: []const ExportRow,
    };

    return std.json.Stringify.valueAlloc(allocator, MergedPayload{
        .manifests = manifest_count,
        .all_files_count = collector.all_set.count(),
        .reachable_files_count = collector.reachable_set.count(),
        .exports_count = collector.exports.items.len,
        .unreferenced_files = files.items,
        .unreferenced_exports = export_rows.items,
    }, .{ .whitespace = .indent_2 });
}

pub fn writeSummary(writer: *std.Io.Writer, manifest_count: usize, collector: *const Collector, report: *const Report) !void {
    var file_count: usize = 0;
    var export_count: usize = 0;

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_file) {
            file_count += 1;
        } else {
            export_count += 1;
        }
    }

    try writer.print(
        "UNREFERENCED_SUMMARY: manifests={d} files={d} exports={d} reachable={d}/{d}\n",
        .{ manifest_count, file_count, export_count, collector.reachable_set.count(), collector.all_set.count() },
    );
}

pub fn emitMergedReport(io: std.Io, allocator: std.mem.Allocator, manifest_count: usize, collector: *const Collector, report: *const Report, json_mode: bool, out_json_path: []const u8, stdout: *std.Io.Writer) !void {
    if (out_json_path.len != 0 or json_mode) {
        const json_text = try formatMergedJson(allocator, manifest_count, collector, report);

        if (out_json_path.len != 0) {
            if (std.fs.path.dirname(out_json_path)) |dir| {
                if (dir.len != 0) try std.Io.Dir.cwd().createDirPath(io, dir);
            }

            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_json_path, .data = json_text });
        }

        if (json_mode) {
            try stdout.writeAll(json_text);
            try stdout.writeByte('\n');

            return;
        }
    }

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_file) try formatFinding(stdout, finding);
    }

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_export) try formatFinding(stdout, finding);
    }

    try writeSummary(stdout, manifest_count, collector, report);
}

pub fn runReportsCli(io: std.Io, allocator: std.mem.Allocator, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    var reports: std.ArrayList([]const u8) = .empty;
    var json_mode = false;
    var out_json: []const u8 = "";
    var fail_on_findings = false;
    var i: usize = 0;

    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "--reports")) {
            i += 1;

            while (i < args.len and !std.mem.startsWith(u8, args[i], "--")) : (i += 1) {
                try reports.append(allocator, args[i]);
            }

            i -= 1;
        } else if (std.mem.eql(u8, arg, "--json")) {
            json_mode = true;
        } else if (std.mem.eql(u8, arg, "--out-json")) {
            i += 1;

            if (i >= args.len) {
                try stderr.writeAll("[report_unreferenced] ERROR: --out-json requires a path\n");

                return false;
            }

            out_json = args[i];
        } else if (std.mem.eql(u8, arg, "--fail-on-findings")) {
            fail_on_findings = true;
        } else {
            try stderr.print("[report_unreferenced] ERROR: unknown option '{s}'\n", .{arg});

            return false;
        }
    }

    if (reports.items.len == 0) {
        try stderr.writeAll("[report_unreferenced] ERROR: specify --reports <file...>\n");

        return false;
    }

    var collector = Collector.init(allocator);

    defer collector.deinit();

    for (reports.items) |spec| {
        var scope: []const u8 = "compiler";
        var path: []const u8 = spec;

        if (std.mem.indexOfScalar(u8, spec, '=')) |eq| {
            const candidate_scope = spec[0..eq];

            if (std.mem.indexOfAny(u8, candidate_scope, "/\\.") == null and candidate_scope.len != 0) {
                scope = candidate_scope;
                path = spec[eq + 1 ..];
            }
        }

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);

        try collector.mergeJson(bytes, scope);
    }

    var report = try collector.buildReport(allocator, &.{});

    defer report.deinit();

    try emitMergedReport(io, allocator, reports.items.len, &collector, &report, json_mode, out_json, stdout);

    return !fail_on_findings or report.findings.len == 0;
}

pub fn analyzeZxProject(allocator: std.mem.Allocator, analyzed: anytype, sources: []const project.Source, entry_path: []const u8, all_project_files: []const []const u8) std.mem.Allocator.Error!Report {
    var collector = Collector.init(allocator);

    defer collector.deinit();

    try collector.recordZxProject(analyzed, sources, entry_path);

    return collector.buildReport(allocator, all_project_files);
}
