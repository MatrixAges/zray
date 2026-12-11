const std = @import("std");
const zx = @import("zx");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const AstNative = @import("execution_abi").native.@"zig:ast_rows";

pub fn convertStateValue(allocator: std.mem.Allocator, frame: AstNative.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?AstNative.OwnershipRequest) std.mem.Allocator.Error!AstNative.StateConversion {
    return convertStateValueImpl(allocator, frame, type_id, value_id, mode, bind, ownership) catch |err| return publication.onlyOom("convertStateValue", err);
}

fn convertStateValueImpl(allocator: std.mem.Allocator, frame: AstNative.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?AstNative.OwnershipRequest) Lower.Error!AstNative.StateConversion {
    const self = Lower.borrowFrame(frame.sink);
    const expression: node.ExpressionId = @fromBackingInt(value_id);
    const target: ir.TypeId = @fromBackingInt(type_id orelse self.program.expressions.types[ownership.?.origin.?]);

    return if (mode == .Construct)
        .{ .root = @backingInt(try Emission.construct(self, target, expression)), .parts = &.{}, .last = 0 }

    else
        try Emission.lower(self, allocator, target, expression, mode, bind, ownership);
}

pub const Emission = struct {
    const emitter = zx.facade.Operation(@import("generated_execution_genz_facade"), "StateConversionEmit", "state_conversion_emit");
    const Req = zx.facade.DerefOne(emitter.Input);
    const Call = zx.facade.DerefOptionalField(Req, "conversion");
    const Construct = zx.facade.DerefOptionalField(Req, "construct");
    const Entry = zx.facade.DerefOptionalField(Req, "entry");
    const Source = zx.facade.DerefField(Call, "source");
    const OriginTable = zx.facade.DerefOptionalField(Call, "origin_table");
    const Projection = zx.facade.DerefOptionalField(Call, "projection");
    pub const Types = zx.facade.DerefField(Source, "types");
    pub const Tables = zx.facade.DerefField(Source, "tables");

    const Scratch = struct {
        arena: zx.Arena,
        buffer: [16 << 10]u8 = undefined,
        fn init(backing: std.mem.Allocator) @This() { return .{ .arena = zx.Arena.initSmall(backing) }; }

        fn run(scratch: *@This(), req: Req) Lower.Error!zx.facade.DerefOne(emitter.Output) {
            var buffered = std.heap.BufferFirstAllocator.init(&scratch.buffer, scratch.arena.allocator());

            return emitter.executeCanonical(buffered.allocator(), req) catch |err| return publication.failure(err);
        }
    };
    pub fn construct(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const Prep = zx.facade.DerefField(Construct, "preparation");
        const Borrow = zx.facade.DerefField(Prep, "borrow");
        const Functions = zx.facade.DerefField(Borrow, "functions");
        const program: *const ir.Program = &self.program;
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Borrow, "types"), program.types);
        const functions = zx.columns.borrow(Functions, &program.functions);
        const borrow: Borrow = .{ .types = zx.facade.ref(@FieldType(Borrow, "types"), &types), .functions = zx.facade.ref(@FieldType(Borrow, "functions"), &functions), .expressions = zx.columns.pointer(@FieldType(Borrow, "expressions"), &program.expressions), .stores = zx.columns.pointer(@FieldType(Borrow, "stores"), &program.stores), .contracts = zx.columns.borrow(@FieldType(Borrow, "contracts"), &program.contracts), .output_type = @backingInt(program.output_type), .function_limit = if (self.self_function) |fid| @backingInt(fid) else program.functions.count(), .iteration = self.iteration_value != null or self.loop_fields != null, .borrowed = self.state_plan.borrowed };
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const ast_cols = publication.borrowExpressionColumns(zx.facade.DerefField(Construct, "ast"), self);
        const prep: Prep = .{ .frame = @ptrCast(self), .id = @backingInt(id), .active = self.state_active, .selected = self.state_plan.selected, .element_storage = self.state_plan.element_storage, .borrow = zx.facade.ref(@FieldType(Prep, "borrow"), &borrow), .target = null };
        const c_val: Construct = .{ .writer = zx.columns.pointer(@FieldType(Construct, "writer"), &writer), .ast = zx.facade.ref(@FieldType(Construct, "ast"), &ast_cols), .preparation = zx.facade.ref(@FieldType(Construct, "preparation"), &prep), .value = @backingInt(value) };
        var scratch = Scratch.init(self.workspace);

        defer scratch.arena.deinit();

        return @fromBackingInt((try scratch.run(.{ .conversion = null, .construct = zx.facade.ref(@FieldType(Req, "construct"), &c_val), .entry = null })).construct.?);
    }

    pub fn represent(self: *Lower) Lower.Error!@import("../expression_map.zig").Map(ir.ExprId) {
        const Facts = zx.facade.DerefField(Entry, "facts");
        var types: Types = undefined;
        var tables: Tables = undefined;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const source = borrowSource(self, &writer, &types, &tables);
        const map = &self.cache;
        const facts: Facts = .{ .count = map.count, .current_gen = map.current_gen, .gens = map.gens.items, .values = map.values.items, .types = self.program.expressions.types, .queries = source.queries };
        const e_val: Entry = .{ .source = zx.facade.ref(@FieldType(Entry, "source"), &source), .facts = zx.facade.ref(@FieldType(Entry, "facts"), &facts) };
        var scratch = Scratch.init(self.workspace);

        defer scratch.arena.deinit();

        const res = (try scratch.run(.{ .conversion = null, .construct = null, .entry = zx.facade.ref(@FieldType(Req, "entry"), &e_val) })).entry.?;
        var converted: @import("../expression_map.zig").Map(ir.ExprId) = .empty;

        for (res.slots, res.values) |slot, val| try converted.put(self.allocator, @fromBackingInt(@as(u32, @intCast(slot))), @fromBackingInt(val));

        return converted;
    }
    pub fn lower(self: *Lower, allocator: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: Ast.StateValueMode, bind: bool, ownership: ?AstNative.OwnershipRequest) Lower.Error!Ast.StateConversion {
        var types: Types = undefined;
        var tables: Tables = undefined;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const origin_table: OriginTable = if (mode == .TupleOrigin) publication.borrowExpressionColumns(OriginTable, self) else undefined;

        const projection: Projection = if (mode == .ProjectOwnership) .{
            .ownership = zx.columns.pointer(@FieldType(Projection, "ownership"), ownership.?),
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = zx.facade.ref(@FieldType(Projection, "key"), &self.state_plan.keys[@backingInt(id)]),
            .declaration_base = @intCast(self.task_declarations.count()),
        } else undefined;

        const source = borrowSource(self, &writer, &types, &tables);

        const call: Call = .{
            .source = zx.facade.ref(@FieldType(Call, "source"), &source),
            .type_id = @backingInt(id),
            .mode = std.meta.stringToEnum(@FieldType(Call, "mode"), @tagName(mode)) orelse .Value,
            .bind = bind,
            .value = @backingInt(value),
            .state_active = self.state_active,
            .list_items = mode == .ListItems,
            .origin_table = if (mode == .TupleOrigin) zx.facade.ref(@FieldType(Call, "origin_table"), &origin_table) else null,
            .projection = if (mode == .ProjectOwnership) zx.facade.ref(@FieldType(Call, "projection"), &projection) else null,
        };

        var scratch = Scratch.init(self.expr_scratch.child);

        defer scratch.arena.deinit();

        const published = (try scratch.run(.{ .conversion = zx.facade.ref(@FieldType(Req, "conversion"), &call), .construct = null, .entry = null })).conversion.?;

        return .{ .root = published.root, .parts = try allocator.dupe(u64, published.parts), .last = published.last };
    }
    pub fn borrowSource(self: *Lower, writer: *const Ast.AstWriter, types: *Types, tables: *Tables) Source {
        types.* = ir.TypeTable.borrow(Types, self.program.types);

        tables.* = .{
            .abi_types = @ptrCast(self.abi_types),
            .abi_layouts = @ptrCast(self.abi_layouts),
            .state_types = @ptrCast(self.state_types),
            .state_layouts = @ptrCast(self.state_layouts),
            .views = @ptrCast(self.view_types),
        };

        return .{
            .frame = @ptrCast(self),
            .writer = zx.columns.pointer(@FieldType(Source, "writer"), writer),
            .types = zx.facade.ref(@FieldType(Source, "types"), types),
            .queries = zx.columns.slice(@FieldType(Source, "queries"), self.state_plan.queries),
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .referenced = self.state_plan.borrowed,
            .unboxed = self.state_plan.unboxed,
            .tables = zx.facade.ref(@FieldType(Source, "tables"), tables),
            .shared = self.shared_types,
        };
    }
};
