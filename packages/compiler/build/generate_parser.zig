const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const manifest = @import("generation_manifest.zig");
const Resident = @import("resident/state.zig");
const Files = @import("resident/files.zig");
const fingerprint = compiler.input_fingerprint;
const publication = compiler.input_generation;
const generation = @import("shared_generation.zig");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const kind = compiler.resident_protocol.command(args);

    return switch (kind) {
        .Missing => error.MissingCommand,
        .Unknown => error.UnknownCommand,
        .Incomplete => error.OutputCountMismatch,
        .StandardAbi => @import("generate_types.zig").generate(init, args[2]),
        .Manifest, .Partitioned => @import("resident/service.zig").run(init, .{
            .manifest = args[2],
            .output = args[3],
            .cache = args[4],
            .partitions = if (kind == .Partitioned) try std.fmt.parseInt(u32, args[6], 10) else 0,
        }),
        .Serve, .Warm => @import("resident/service.zig").serve(init, args[2], if (kind == .Warm) .{
            .manifest = args[3],
            .output = args[4],
            .cache = args[2],
            .partitions = try std.fmt.parseInt(u32, args[5], 10),
            .write = false,
        } else null),
    };
}

/// One generation: the manifest naming the entries and source roots, the output tree, the cache directory and the
/// partition count. Without `write` it only analyzes, leaving the output as it is.
pub const Request = compiler.resident_protocol.Request;

/// Runs `request` and returns its summary line, or nothing when the output is already current.
pub fn generate(io: std.Io, allocator: std.mem.Allocator, resident: *Resident, request: Request) ![]const u8 {
    const manifest_source = try std.Io.Dir.cwd().readFileAlloc(io, request.manifest, allocator, .unlimited);
    const project = try std.json.parseFromSliceLeaky(manifest.Project, allocator, manifest_source, .{});

    if (project.entries.len == 0) return error.EmptyEntrySet;

    const context: GenerationIO = .{
        .allocator = allocator,
        .owned = resident.inputAllocator(allocator),
        .resident = resident,
        .request = request,
        .project = project,
    };

    const stamp_path = if (request.write) try std.fs.path.join(allocator, &.{ request.output, publication.stamp_name }) else "";
    const workflow = @import("generated_generation_request");
    const StepInput = std.meta.Child(workflow.Input);
    const Input = std.meta.Child(@FieldType(StepInput, "input"));
    const columns = @import("zx").memory.borrowReadFields(.{ .specifiers = "specifier", .entries = "entry" }, project.packages);
    const packages = columns.bind(std.meta.Child(@FieldType(Input, "packages")));
    var arena = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const now = compiler.input_snapshot.timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);
    const epochs = @import("zx").memory.borrowReadFields(.{ .fingerprints = "fingerprint" }, resident.epochs.items);
    const history = epochs.bind(std.meta.Child(@FieldType(Input, "history")));

    const input: Input = .{
        .packages = &packages,
        .history = &history,
        .write = request.write,
        .stamp_path = stamp_path,
        .roots = try generationRoots(std.meta.Elem(@FieldType(Input, "roots")), scratch, project.roots),
        .interfaces = try generationInterfaces(std.meta.Elem(@FieldType(Input, "interfaces")), scratch, project.interfaces),
        .generator = &resident.digest,
        .manifest = manifest_source,
        .partitions = request.partitions,
        .cache = request.cache,
        .cwd = if (request.write) try std.process.currentPathAlloc(io, scratch) else "",
        .now = &.{ .high = now.high, .low = now.low },
    };

    const CatalogStage = std.meta.Child(@typeInfo(@FieldType(StepInput, "catalog")).optional.child);
    const PlanStage = std.meta.Child(@typeInfo(@FieldType(StepInput, "plan")).optional.child);
    const ExternalReadField = @FieldType(PlanStage, "external_read");
    const ReadResult = if (comptime @typeInfo(ExternalReadField) == .pointer) std.meta.Child(ExternalReadField) else ExternalReadField;
    const Batch = std.meta.Elem(@FieldType(CatalogStage, "batches"));

    const stage1 = try workflow.executeIn(scratch, &.{
        .input = &input,
        .catalog = null,
        .plan = null,
        .finalize = null,
    }, io);

    if (stage1.phase == .Done) return try allocator.dupe(u8, stage1.text.?);

    const observed = stage1.observed.?;
    const root_reads = stage1.root_reads.?;
    const batches = try scratch.alloc(Batch, root_reads.len);

    for (root_reads, batches) |read_req, *batch| {
        const loaded = try readRequestFiles(ReadResult, &context, scratch, io, read_req);

        batch.* = loaded.documents;
    }

    const stage2 = try workflow.executeIn(scratch, &.{
        .input = &input,
        .catalog = &.{ .observed = observed, .batches = batches },
        .plan = null,
        .finalize = null,
    }, io);

    const ext_read = try readRequestFiles(ReadResult, &context, scratch, io, stage2.interface_read.?);

    const stage3 = try workflow.executeIn(scratch, &.{
        .input = &input,
        .catalog = null,
        .plan = &.{
            .observed = observed,
            .batches = batches,
            .catalog = stage2.catalog.?,
            .rows = stage2.interface_rows.?,
            .external_read = if (comptime @typeInfo(ExternalReadField) == .pointer) &ext_read else ext_read,
        },
        .finalize = null,
    }, io);

    const summary = switch (stage3.phase) {
        .Done => return try allocator.dupe(u8, stage3.text.?),
        .CompileFail => {
            _ = try prepareInputs(&context, stage3.preparation.?);

            return @errorFromInt(stage3.failure.?);
        },
        .Restore => try generation.restore(context.target(io), resident.analysisAt(@intCast(stage3.cached.?)), project.entries.len),
        .Compile => blk: {
            const prepared = try prepareInputs(&context, stage3.preparation.?);
            const emission = stage3.emission.?;

            break :blk try context.emit(
                io,
                try materializeDigests(context.owned, emission.fingerprints),
                prepared.packages,
                try materializeInterfaces(&context, emission.registered),
                prepared.sources,
                prepared.modules,
            );
        },
        else => unreachable,
    };

    if (observed.enabled or observed.snapshot != null) {
        _ = try workflow.executeIn(scratch, &.{
            .input = &input,
            .catalog = null,
            .plan = null,
            .finalize = &.{
                .observed = observed,
                .batches = batches,
                .external = stage3.external.?,
                .digest = stage3.digest.?,
            },
        }, io);
    }

    return summary;
}

const PreparedInputs = struct {
    sources: []const compiler.project.Source,
    modules: generation.PartitionedModules,
    packages: []const compiler.project.Package,
};

const RegisteredInterfaces = struct {
    bindings: []const compiler.project.NativeInterface,
    external: usize,
};

const Digests = struct {
    frame: fingerprint.Frame,
    modules: []const analysis.project.ModuleDigest,
    output: fingerprint.Digest,
};

/// Borrowed platform services and manifest inputs for one invocation.
const GenerationIO = struct {
    allocator: std.mem.Allocator,
    owned: std.mem.Allocator,
    resident: *Resident,
    request: Request,
    project: manifest.Project,
    fn target(self: *const GenerationIO, io: std.Io) generation.Target {
        return .{
            .io = io,
            .allocator = self.allocator,
            .resident = self.resident,
            .output = if (self.request.write) self.request.output else null,
            .cache_path = self.request.cache,
            .partitions = self.request.partitions,
        };
    }
    fn retainPackages(self: *const GenerationIO, rows: anytype) ![]const compiler.project.Package {
        const packages = try self.owned.alloc(compiler.project.Package, rows.len);

        for (rows, packages) |row, *slot| {
            slot.* = .{
                .specifier = try self.resident.retainText(self.owned, row.specifier),
                .entry = try self.resident.retainText(self.owned, row.entry),
            };
        }

        return packages;
    }
    fn emit(
        self: *const GenerationIO,
        io: std.Io,
        digests: Digests,
        packages: []const compiler.project.Package,
        interfaces: RegisteredInterfaces,
        sources: []const compiler.project.Source,
        modules: generation.PartitionedModules,
    ) ![]const u8 {
        return generation.run(self.target(io), self.owned, self.project.entries, .{
            .modules = modules,
            .sources = sources,
            .interfaces = interfaces.bindings[0..interfaces.external],
            .internal_modules = interfaces.bindings[interfaces.external..],
            .packages = packages,
            .frame = digests.frame.content,
            .shape = digests.frame.shape,
            .rx_digests = digests.modules,
            .fingerprint = digests.output,
        });
    }
};

fn generationRoots(comptime Row: type, allocator: std.mem.Allocator, project: []const manifest.Root) ![]const Row {
    const rows = try allocator.alloc(std.meta.Child(Row), project.len);
    const result = try allocator.alloc(Row, project.len);

    for (project, rows, result) |root, *row, *value| {
        row.* = .{ .path = root.path, .prefix = root.prefix };
        value.* = row;
    }

    return result;
}

fn generationInterfaces(comptime Row: type, allocator: std.mem.Allocator, project: []const manifest.Interface) ![]const Row {
    const rows = try allocator.alloc(std.meta.Child(Row), project.len);
    const result = try allocator.alloc(Row, project.len);

    for (project, rows, result) |decl, *row, *value| {
        row.* = .{
            .specifier = decl.specifier,
            .path = decl.path,
            .module = decl.module,
            .resolve_members = decl.resolve_members orelse false,
        };

        value.* = row;
    }

    return result;
}

fn readRequestFiles(comptime ReadResult: type, context: *const GenerationIO, allocator: std.mem.Allocator, io: std.Io, input: anytype) !ReadResult {
    const directory = if (input.root) |root| try std.Io.Dir.cwd().openDir(io, root, .{}) else std.Io.Dir.cwd();

    defer if (input.root != null) directory.close(io);

    const Document = std.meta.Elem(@FieldType(ReadResult, "documents"));
    const Version = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(Document), "version")).optional.child);
    const fields = try allocator.alloc(std.meta.Child(Document), input.files.len);
    const documents = try allocator.alloc(Document, input.files.len);
    const digests = try allocator.alloc(fingerprint.Digest, if (input.root != null) input.files.len else 0);
    const versions = try allocator.alloc(Version, if (context.request.write) input.files.len else 0);
    const files = &context.resident.files;
    var failure: ?u16 = null;

    for (input.files, fields, documents, 0..) |item, *field, *document, row| {
        const key = if (input.root != null) item.path else try std.fs.path.resolve(allocator, &.{item.path});

        const read = files.readObserved(io, directory, item.relative, key, item.retain, listedMetadata(item)) catch |err| read: {
            if (!input.optional) return err;
            if (failure == null) failure = @intFromError(err);

            break :read null;
        };

        const source = if (read) |value| value.text else "";
        const path = if (read) |value| value.key else key;

        const digest: []const u8 = if (input.root != null) digest: {
            digests[row] = files.digest(key, source);

            break :digest &digests[row];
        } else &.{};

        const version = if (context.request.write and read != null) observedVersion(read.?.version, &versions[row]) else null;

        field.* = .{ .path = path, .source = source, .digest = digest, .version = version };
        document.* = field;
    }

    return .{ .documents = documents, .failure = failure };
}

fn listedMetadata(value: anytype) ?Files.Metadata {
    const modified = value.mtime_ns orelse return null;
    const changed = value.ctime_ns orelse return null;

    return .{
        .inode = value.inode orelse return null,
        .size = value.size orelse return null,
        .mtime = nanoseconds(modified),
        .ctime = nanoseconds(changed),
    };
}

fn nanoseconds(time: anytype) i96 {
    return (@as(i96, @as(i32, @bitCast(time.high ^ (1 << 31)))) << 64) | time.low;
}

fn observedVersion(version: Files.Version, output: anytype) *const std.meta.Child(@TypeOf(output)) {
    const timestamp = compiler.input_snapshot.timestamp;
    const modified = timestamp(version.metadata.mtime);
    const changed = timestamp(version.metadata.ctime);
    const read = timestamp(version.read);

    output.* = .{
        .inode = version.metadata.inode,
        .size = version.metadata.size,
        .mtime_low = modified.low,
        .ctime_low = changed.low,
        .read_low = read.low,
        .mtime_high = modified.high,
        .ctime_high = changed.high,
        .read_high = read.high,
    };

    return output;
}

fn prepareInputs(host: *const GenerationIO, plan: anytype) !PreparedInputs {
    const catalog = plan.catalog;
    const templates = try host.owned.alloc(compiler.project.Resource, catalog.templates.len);
    const sources = try host.owned.alloc(compiler.project.Source, catalog.sources.len);

    for (templates, catalog.templates) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source };
    for (sources, catalog.sources) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source, .templates = templates };

    for (plan.template_rows) |row| {
        const source = &sources[@intCast(row)];
        var reporter: @import("zx").Reporter = .{};

        source.* = compiler.project.resources.expand(host.owned, source.*, .{ .entry = "" }, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            std.debug.print("{s}: {s}\n", .{ source.path, reporter.diagnostic.?.message });

            return error.InvalidTemplateResource;
        };
    }

    const packages = try host.retainPackages(catalog.packages);
    const input = try host.owned.alloc(@import("rx").TextSource, catalog.modules.len);

    for (input, catalog.modules) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source, .packages = packages };

    const digest = plan.package_digest[0..@sizeOf(fingerprint.Digest)].*;
    const modules = try host.resident.modules.prepare(host.owned, input, digest);

    return .{
        .sources = sources,
        .modules = try generation.PartitionedModules.publish(host.owned, modules, plan.store_rows),
        .packages = packages,
    };
}

fn materializeInterfaces(host: *const GenerationIO, typed: anytype) !RegisteredInterfaces {
    const bindings = try host.owned.alloc(compiler.project.NativeInterface, typed.bindings.len);

    for (bindings, typed.bindings, 0..) |*slot, binding, row| {
        slot.* = .{
            .specifier = if (row < typed.external) try host.resident.retainText(host.owned, binding.name) else try host.owned.dupe(u8, binding.name),
            .path = try host.resident.retainText(host.owned, binding.path),
            .source = binding.source,
            .namespace = if (binding.resolve_members) &.{compiler.native_lookup.marker} else &.{},
            .module = try host.resident.retainText(host.owned, binding.module),
        };
    }

    return .{ .bindings = bindings, .external = @intCast(typed.external) };
}

fn materializeDigests(allocator: std.mem.Allocator, typed: anytype) !Digests {
    const modules = try allocator.alloc(analysis.project.ModuleDigest, typed.digests.len);
    const width = @sizeOf(fingerprint.Digest);

    for (modules, typed.digests) |*module, row| module.* = .{ .path = row.path, .digest = row.digest[0..width].* };

    return .{
        .frame = .{ .content = typed.content[0..width].*, .shape = typed.shape[0..width].* },
        .modules = modules,
        .output = typed.digest[0..width].*,
    };
}
