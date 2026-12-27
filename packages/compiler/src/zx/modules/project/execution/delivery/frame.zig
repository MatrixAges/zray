const std = @import("std");
const zx = @import("zx");
const owner = @import("../../../project.zig");
const Loading = @import("../../load/host.zig");
const Target = @import("../../target/host.zig");
const External = @import("../../../interface.zig").External;
const Binding = @import("../../../binding.zig");
const ModuleRecord = @import("../../../module_record.zig");
const Signature = @import("../../../source_signature.zig").Member;
const entry = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectImportDelivery", "project_import_delivery");
const DeliveryInput = entry.ValueInput;
const RouteView = Loading.RouteView(@typeInfo(@FieldType(DeliveryInput, "route")).optional.child);
const SelectedPackage = @typeInfo(@FieldType(DeliveryInput, "selected_package")).optional.child;
const PackageLibrary = @typeInfo(@FieldType(SelectedPackage, "compiled")).optional.child;
const Self = @This();

const Item = union(enum) {
    native: @TypeOf(owner.import_view.get(@as(zx.syntax.header.Native, undefined), 0)),
    indexed: @TypeOf(owner.import_view.get(@as(*const @import("../../../../frontend/module_result.zig").Indexed, undefined).header(), 0)),
};

walk: *Loading.Walk,
active: *owner.LoadFrame,
item: Item,
scope: Target.Scope = undefined,
route: *RouteView,
native: ?*const owner.NativeInterface = null,
duplicate: ?zx.ast.Name = null,
imported: owner.Imported = undefined,
externals: []const External = &.{},
packages: []const owner.Package = &.{},
package_library: PackageLibrary = undefined,
legacy_namespace: ?[]const u8 = null,

fn itemSpan(self: *const Self) zx.Span {
    return switch (self.item) {
        inline else => |item| item.span,
    };
}

fn reject(self: *Self, issue: anytype) zx.Error!void {
    const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code).?;

    const span: zx.Span = switch (issue.location) {
        .Import => self.itemSpan(),
        .Duplicate => self.duplicate.?.span,
        .Module => .{ .start = 0, .end = 0 },
    };

    const message = try self.walk.project.allocator.dupe(u8, issue.message);

    return self.walk.project.reporter.fail(code, span, message);
}

fn checkVisibility(project: *owner.Project, caller: ?usize, internal: bool, span: zx.Span) zx.Error!void {
    if (!internal) return;
    if (caller) |index| if (project.sources[index].trust == .system) return;

    return project.reporter.fail(.capability, span, owner.FunctionImport.visibility_error);
}

pub fn run(walk: *Loading.Walk, row: usize, completed: ?u64) zx.Error!?u64 {
    const Legacy = @typeInfo(@FieldType(DeliveryInput, "legacy")).optional.child;
    var route: RouteView = undefined;

    var frame: Self = .{
        .route = &route,
        .walk = walk,
        .active = walk.active(),
        .item = switch (walk.header) {
            .native => |header| .{ .native = owner.import_view.get(header, row) },
            .indexed => |header| .{ .indexed = owner.import_view.get(header, row) },
        },
    };

    defer _ = walk.paths.reset(.retain_capacity);
    const project = walk.project;
    var exports: zx.memory.ReadColumn = undefined;
    var legacy: Legacy = undefined;
    const index = project.options.source_index.?;
    var file: Target.FileView(@typeInfo(@FieldType(DeliveryInput, "file")).optional.child) = undefined;

    var effective_path: []const u8 = switch (frame.item) {
        inline else => |item| item.path,
    };

    if (completed == null) {
        const options = &project.options;
        const from = project.units[frame.active.index].path;

        frame.scope = frame.active.packageScope(options.package_scopes, from);
        frame.externals = frame.scope.externals(options.externals);
        frame.packages = frame.scope.dependencies(options.packages);
        const scoped = frame.scope.nativeInterfaces(options.native_interfaces);

        const prefix_count: usize = switch (walk.header) {
            inline else => |header| header.prefixCount(),
        };

        if (prefix_count != 0) {
            const local_prefixes = try walk.paths.allocator().alloc(Target.LocalPrefix, prefix_count);

            for (0..prefix_count) |i| {
                const prefix = switch (walk.header) {
                    inline else => |header| header.prefixAt(i),
                };

                local_prefixes[i] = .{ .name = prefix.name.text, .target = prefix.path };
            }

            effective_path = Target.expandLocalPrefix(walk.paths.allocator(), effective_path, local_prefixes, project.reporter, frame.itemSpan()) catch |err| {
                if (err == error.InvalidSource) {
                    if (project.reporter.diagnostic) |*diag| {
                        diag.message = try project.allocator.dupe(u8, diag.message);
                        diag.message_allocator = null;
                    }
                }

                return err;
            };
        }

        switch (frame.item) {
            inline else => |item| {
                var effective_item = item;
                effective_item.path = effective_path;

                try checkVisibility(project, frame.active.index, std.mem.startsWith(u8, effective_path, "zig:std"), item.span);
                try route.bind(project.scratch(), &frame.active.imported_names, options.internal_modules, scoped, frame.externals, effective_item);

                file.bind(.{ .from = from, .path = effective_path, .root = options.aliasRoot(from, frame.scope.root(options.root_dir)), .table = index, .scope = frame.scope, .path_prefixes = options.path_prefixes, .allow_rx = std.mem.endsWith(u8, from, ".rx"), .check_direction = true });
            },
        }
    }

    const has_legacy = frame.externals.len != 0 and switch (frame.item) {
        inline else => |item| item.kind == .function and item.nameCount() == 1,
    };

    if (has_legacy) {
        exports = zx.memory.borrowReadColumn(?[]const u8, "export_name", frame.externals);

        legacy = switch (frame.item) {
            inline else => |item| .{ .specifiers = route.legacy_rows, .exports = zx.columns.pointer(@FieldType(Legacy, "exports"), @as(*const zx.memory.ReadColumn, &exports)), .specifier = effective_path, .local = item.nameAt(0).text },
        };
    }

    const package_names = zx.memory.borrowTextColumn("specifier", frame.packages);
    const prefix_slice: []const []const u8 = if (frame.scope.scopes.len == 0) project.options.alias_roots else &.{};
    const prefix_names = zx.memory.borrowTextSlice(prefix_slice);
    const PackageRows = @FieldType(DeliveryInput, "packages");
    const Sources = @FieldType(DeliveryInput, "sources");
    const Buckets = @FieldType(Sources, "buckets");
    const packages_view: PackageRows = .{ .items = zx.columns.pointer(@FieldType(PackageRows, "items"), &package_names), .length = package_names.count };
    const prefixes_view: PackageRows = .{ .items = zx.columns.pointer(@FieldType(PackageRows, "items"), &prefix_names), .length = prefix_names.count };
    const buckets_view: Buckets = .{ .values = index.buckets };

    const sources_view: Sources = .{
        .keys = index.keys,
        .buckets = buckets_view,
        .states = zx.columns.storage.view([]const u8, @as([]const Loading.State, project.load_states)),
    };

    var request: DeliveryInput = .{
        .signature = walk.phase == .signature,
        .exported = switch (frame.item) {
            inline else => |item| item.exported,
        },
        .completed = completed,
        .route = if (completed == null) route.input else null,
        .cached = project.semantic_cache != null,
        .legacy = if (has_legacy) legacy else null,
        .file = if (completed == null) file.input else null,
        .packages = packages_view,
        .package_prefixes = prefixes_view,
        .package_root = project.options.root_dir,
        .selected_package = null,
        .depth = walk.cursor.depth,
        .function_import = switch (frame.item) {
            inline else => |item| item.kind == .function,
        },
        .sources = sources_view,
    };

    var buffer: [768]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, walk.paths.allocator());
    var outcome = entry.executeCanonical(scratch.allocator(), request) catch |err| return owner.executionError(err);

    if (outcome.route) |published| {
        frame.route.publish(published.slots);

        if (published.duplicate) |offset| frame.duplicate = switch (frame.item) {
            inline else => |item| item.nameAt(@intCast(offset)),
        };

        const options = &project.options;

        if (published.internal) |internal_row| {
            frame.native = &options.internal_modules[@intCast(internal_row)];
        } else if (published.interface) |choice| if (choice.native) |selected| {
            frame.native = switch (selected.source) {
                .Standard => &@import("../../../interface.zig").standard[@intCast(selected.index)],
                .Scoped => &frame.scope.nativeInterfaces(options.native_interfaces)[@intCast(selected.index)],
            };
        };
    }

    if (frame.native) |native| try checkVisibility(project, frame.active.index, native.internal, frame.itemSpan());

    if (outcome.read_package) |pkg_row| {
        const package = &frame.packages[@intCast(pkg_row)];

        if (package.compiled) |library| frame.package_library = zx.columns.view(PackageLibrary, library);

        const selected: SelectedPackage = .{ .entry = package.entry, .compiled = if (package.compiled != null) frame.package_library else null };

        request.route = null;
        request.selected_package = selected;
        outcome = entry.executeCanonical(scratch.allocator(), request) catch |err| return owner.executionError(err);
    }

    if (outcome.reject) |issue| {
        try frame.reject(issue);

        unreachable;
    }

    if (outcome.legacy) |selected| {
        for (selected.bindings) |item| try bindLegacy(&frame, item.row, item.name, item.namespace);

        if (selected.issue) |issue| {
            try frame.reject(issue);

            unreachable;
        }
    }

    if (outcome.native) {
        const unit = try deliverNative(project, frame.native.?, frame.itemSpan());

        frame.imported = .{ .exports = unit.exports, .members = unit.members };
    }

    if (outcome.load_library) |library| frame.imported = try project.loadCompiled(project.units[frame.active.index].path, zx.columns.view(owner.compiled.Target, library), frame.itemSpan());

    if (outcome.binding) |binding_out| {
        var deferred: [1]Signature = undefined;
        const target = binding_out.target;

        if (target.kind == .Deferred and (std.mem.endsWith(u8, target.path.?, ".state.zx") or std.mem.endsWith(u8, target.path.?, ".listener.zx"))) {
            const resolver = project.options.app_state_resolver orelse {
                return @errorCast(project.reporter.fail(.module, frame.itemSpan(), "State modules can only be imported inside an RX module context"));
            };

            const is_type_only = switch (frame.item) {
                inline else => |item| item.kind == .type_only,
            };

            if (!is_type_only) {
                if (binding_out.exported) {
                    return @errorCast(project.reporter.fail(.module, frame.itemSpan(), "re-exporting a state slice is not supported"));
                }

                return outcome.descend;
            }

            const resolved_state = (try resolver(project.options.app_state_ctx.?, project, target.path.?)) orelse {
                return @errorCast(project.reporter.fail(.module, frame.itemSpan(), "State module is missing from the registered source set"));
            };

            switch (frame.item) {
                inline else => |item| try Binding.deliver(project, frame.active, item, resolved_state, .native, binding_out.signature, binding_out.exported),
            }

            return outcome.descend;
        }

        const imported: owner.Imported = switch (target.kind) {
            .Source => owner.Project.importedSource(&project.units[@intCast(target.row.?)], walk.phase),
            .Deferred => blk: {
                deferred[0] = .{ .name = "", .kind = .deferred, .source = try project.allocator.dupe(u8, target.path.?) };

                break :blk .{ .exports = &.{}, .signatures = &deferred };
            },
            .Compiled, .Native => frame.imported,
            .Intrinsic => .{ .exports = &.{}, .members = &@import("../../../function_import.zig").Intrinsic.exports },
            .External => unreachable,
        };

        const kind: Binding.Target = switch (binding_out.delivery_target.?) {
            .Source => .source,
            .Compiled => .compiled,
            .Native => .native,
        };

        const rows = if (binding_out.exported) &frame.active.export_functions else &frame.active.imports;
        const first = rows.items.len;

        switch (frame.item) {
            inline else => |item| try Binding.deliver(project, frame.active, item, imported, kind, binding_out.signature, binding_out.exported),
        }

        if (target.kind == .Source and rows.items.len > first and project.sources[frame.active.index].trust != .system) {
            const source = project.sources[@intCast(target.row.?)];

            for (source.internal_exports) |name| {
                for (imported.members) |member| {
                    if (member.id == null or !std.mem.eql(u8, member.name, name)) continue;

                    for (rows.items[first..]) |*binding| {
                        if (binding.id != member.id) continue;

                        // A namespace can still be used for its public members.
                        if (binding_out.exported or binding.namespace == null)
                            return project.reporter.fail(.capability, frame.itemSpan(), owner.FunctionImport.visibility_error);

                        binding.is_internal = true;
                    }
                }
            }
        }
    }

    if (outcome.record) |target| {
        const dependency: ModuleRecord.Target.Wire = switch (target.kind) {
            .Source => .{ .source = project.units[@intCast(target.row.?)].path },
            .Compiled => .{ .compiled = zx.columns.view(owner.compiled.Target, target.compiled.?) },
            .Native => .native,
            .External => .external,
            .Intrinsic => .intrinsic,
            .Deferred => unreachable,
        };

        const identity = if (target.kind == .Native) frame.native.?.key() else null;

        switch (frame.item) {
            inline else => |item| try project.rememberImport(frame.active, item, dependency, identity),
        }
    }

    return outcome.descend;
}

fn registerNative(project: *owner.Project, source: []const u8, identity: ?[]const u8, name: []const u8, span: zx.Span) zx.Error!zx.ir.NativeModuleId {
    const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectRegisterNative", "project_register_native");
    const Input = rule.ValueInput;
    const modules_view = zx.columns.columns(@FieldType(Input, "modules"), project.native_modules.view());
    const names_view: @FieldType(Input, "names") = .{ .specifier = source, .identity = identity, .import_name = name };

    const selected = rule.executeCanonical(project.allocator, .{
        .modules = modules_view,
        .names = names_view,
    }) catch |err| return owner.executionError(err);

    if (!selected.valid) return project.reporter.fail(.module, span, "native import names must be nonempty UTF-8 strings");

    const id = selected.id orelse return error.OutOfMemory;

    if (selected.append) |row| try project.native_modules.append(project.allocator, zx.columns.view(zx.ir.NativeModule, row));

    if (selected.verified) |reset| {
        project.verified.functions = @intCast(reset.functions);
        project.verified.native = reset.native;
    }

    return @fromBackingInt(id);
}

fn bindLegacy(frame: *Self, row: u64, name: []const u8, namespace: ?[]const u8) zx.Error!void {
    const project = frame.walk.project;
    const entry_row = &frame.externals[@intCast(row)];
    const span = frame.itemSpan();
    const id = try registerNative(project, entry_row.specifier, entry_row.identity, entry_row.implementation.module, span);
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ExternalInterfaceDelivery", "external_interface_delivery");
    const TypeTail = @import("../../../../analysis/semantic/merging/publication/view.zig");
    const Input = rule.ValueInput;
    const Analysis = @FieldType(Input, "analysis");
    const SignatureRow = @import("../../../artifact.zig").FunctionPublication.Descriptors;
    const implementation = entry_row.implementation;
    const allocator = project.allocator;
    const offsets = TypeTail.offsets(&project.types);

    var types: TypeTail = undefined;

    types.init(.{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets });

    const type_base = zx.ir.TypeTable.borrow(@FieldType(Analysis, "type_base"), project.types.view());
    const nominal_base = @import("../../../nominal_origins.zig").Table.borrow(@FieldType(Analysis, "nominal_base"), project.nominal_origins.items.view());
    const span_view: @FieldType(Analysis, "span") = .{ .start = span.start, .end = span.end };

    const analysis_view: Analysis = .{
        .bytes = entry_row.signature,
        .type_base = type_base,
        .nominal_base = nominal_base,
        .span = span_view,
    };

    const empty_view = SignatureRow.emptyBody(@FieldType(Input, "empty"));

    const impl_view: @FieldType(Input, "implementation") = .{
        .specifier = entry_row.specifier,
        .module = @backingInt(id),
        .member = implementation.member,
        .export_name = entry_row.export_name,
        .allocator_argument = implementation.allocator_argument,
        .io_argument = implementation.io_argument,
        .process_argument = implementation.process_argument,
        .expand_tuple = implementation.expand_tuple,
        .fallible = implementation.fallible,
        .errors = implementation.errors,
        .concurrent = implementation.concurrent,
    };

    const binding_view: @FieldType(Input, "binding") = .{
        .name = name,
        .namespace = namespace,
        .known_namespace = frame.legacy_namespace,
        .function = project.functions.count(),
    };

    const result = rule.executeCanonical(allocator, .{
        .analysis = analysis_view,
        .identity = entry_row.identity,
        .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
        .empty = empty_view,
        .implementation = impl_view,
        .binding = binding_view,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => return project.reporter.fail(.contract, span, try std.fmt.allocPrint(allocator, "internal compiler error: generated external delivery failed with {s}", .{@errorName(err)})),
    };

    const published = result.binding orelse {
        if (result.publication) |plan| try types.commit(plan);

        const issue = result.diagnostic;

        return project.reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable, .{ .start = @intCast(issue.start), .end = @intCast(issue.end) }, issue.message);
    };

    try project.functions.reserve(allocator, 1);
    try frame.active.imports.ensureUnusedCapacity(allocator, 1);
    if (result.publication) |plan| try types.commit(plan);
    try project.functions.publishColumns(allocator, result.prepared.?, null);

    frame.legacy_namespace = published.namespace;

    frame.active.imports.appendAssumeCapacity(.{ .name = published.name, .namespace = published.namespace, .id = @fromBackingInt(published.id), .input_type = @fromBackingInt(published.input_type), .output_type = @fromBackingInt(published.output_type) });
}

fn deliverNative(project: *owner.Project, native: *const owner.NativeInterface, span: zx.Span) zx.Error!owner.NativeUnit {
    if (project.native_units.get(native.key())) |unit| return unit;

    const id = try registerNative(project, native.specifier, native.identity, native.module, span);
    const loaded = if (project.semantic_cache != null) try project.loadCachedNative(native, id, span) else try @import("../../../native.zig").deliver(project, native, id, span);

    project.verified.functions = 0;
    project.verified.native = false;
    const unit: owner.NativeUnit = .{ .exports = loaded.exports, .members = loaded.members };

    try project.native_units.put(project.allocator, project.native_modules.at(@backingInt(id)).key(), unit);

    return unit;
}

fn findNativeBySpec(list: []const owner.NativeInterface, spec: []const u8) ?*const owner.NativeInterface {
    for (list) |*item| if (std.mem.eql(u8, item.specifier, spec)) return item;

    return null;
}

pub fn resolveNativeExports(project: *owner.Project, owner_path: []const u8, spec: []const u8, span: zx.Span) zx.Error!?[]const zx.ir.Export {
    const caller = project.options.source_index.?.get(owner_path);

    try checkVisibility(project, caller, std.mem.startsWith(u8, spec, "zig:std"), span);

    const scope = Target.Scope.init(project.options.package_scopes, owner_path);

    const native = findNativeBySpec(scope.nativeInterfaces(project.options.native_interfaces), spec) orelse
        findNativeBySpec(project.options.internal_modules, spec) orelse
        findNativeBySpec(&@import("../../../interface.zig").standard, spec) orelse return null;

    try checkVisibility(project, caller, native.internal, span);

    return (try deliverNative(project, native, span)).exports;
}
