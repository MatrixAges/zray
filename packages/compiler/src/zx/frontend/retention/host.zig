const std = @import("std");
const zx = @import("zx");

pub fn retain(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype) std.mem.Allocator.Error!struct { arena: zx.Arena, output: @TypeOf(syntax) } {
    const Input = std.meta.Child(rule.Input);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    const shape = comptime RetentionLayout.of(Layout, std.meta.Child(@TypeOf(syntax)));
    const input: Input = .{ .syntax = syntax, .layout = &shape };
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    const capacity = rule.executeIn(empty.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    var arena = try zx.Arena.initCapacity(allocator, @intCast(capacity));

    errdefer arena.deinit();

    const output = try retainSyntax(arena.allocator(), syntax);

    std.debug.assert(arena.queryCapacity() == capacity);

    return .{ .arena = arena, .output = output };
}

/// Scratch backing for generated parser runs. Releasing the arena returns its memory to the heap.
pub const scratch_backing = std.heap.smp_allocator;
const Error = std.mem.Allocator.Error;

fn retainSyntax(allocator: std.mem.Allocator, input: anytype) Error!@TypeOf(input) {
    std.debug.assert(input.diagnostic == null);

    const Syntax = std.meta.Child(@TypeOf(input));
    const output = try allocator.create(Syntax);

    output.* = input.*;

    try retainTables(allocator, output);
    try retainIndices(allocator, output, .{ "tokens", "comments" });

    if (@hasField(Syntax, "constants")) {
        if (input.function_name) |name| output.function_name = try cloneOne(allocator, name);

        try retainIndices(allocator, output, .{
            "imports", "import_names", "import_sources", "declarations", "members", "contracts",
        });

        output.constants = try retainConstants(allocator, input.constants);
    }

    return output;
}

fn retainTables(allocator: std.mem.Allocator, syntax: anytype) Error!void {
    inline for (.{ "types", "expressions", "blocks" }) |name| {
        const source = @field(syntax.*, name);
        const Table = std.meta.Child(@TypeOf(source));
        const target = try allocator.create(Table);

        target.* = source.*;

        try retainIndices(allocator, target, @typeInfo(Table).@"struct".field_names);

        @field(syntax.*, name) = target;
    }

    syntax.type_order = try retainRowSlice(allocator, syntax.type_order);
}

fn retainIndices(allocator: std.mem.Allocator, target: anytype, comptime fields: anytype) Error!void {
    inline for (fields) |name| {
        @field(target.*, name) = try retainRowSlice(allocator, @field(target.*, name));
    }
}

fn retainConstants(allocator: std.mem.Allocator, source: anytype) Error!@TypeOf(source) {
    if (source.len == 0) return &.{};

    const Element = std.meta.Child(@TypeOf(source));
    const Constant = std.meta.Child(Element);
    const pointers = try allocator.alloc(Element, source.len);
    const storage = try allocator.alloc(Constant, source.len);

    for (source, pointers, storage) |item, *pointer, *constant| {
        constant.* = item.*;
        constant.name = try cloneOne(allocator, item.name);
        constant.span = try cloneOne(allocator, item.span);

        try retainTables(allocator, constant);

        pointer.* = constant;
    }

    return pointers;
}

fn retainRowSlice(allocator: std.mem.Allocator, list: anytype) Error!@TypeOf(list) {
    if (list.len == 0) return &.{};

    const Element = std.meta.Child(@TypeOf(list));

    if (comptime @typeInfo(Element) != .pointer) return allocator.dupe(Element, list);

    const Row = std.meta.Child(Element);
    const pointers = try allocator.alloc(Element, list.len);
    const storage = try allocator.alloc(Row, list.len);

    for (list, pointers, storage) |source, *pointer, *row| {
        row.* = source.*;
        pointer.* = row;
    }

    inline for (@typeInfo(Row).@"struct".field_names) |field_name| {
        const Field = @FieldType(Row, field_name);

        comptime assertFlatOrSinglePointer(Field);

        if (comptime @typeInfo(Field) == .pointer) {
            const Sub = std.meta.Child(Field);

            comptime assertPlainValue(Sub);

            const nested = try allocator.alloc(Sub, list.len);

            for (storage, nested) |*row, *copy| {
                copy.* = @field(row.*, field_name).*;

                @field(row.*, field_name) = copy;
            }
        }
    }

    return pointers;
}

fn cloneOne(allocator: std.mem.Allocator, pointer: anytype) Error!@TypeOf(pointer) {
    const copy = try allocator.create(std.meta.Child(@TypeOf(pointer)));

    copy.* = pointer.*;

    return copy;
}

fn assertFlatOrSinglePointer(comptime Field: type) void {
    switch (@typeInfo(Field)) {
        .pointer => |info| {
            if (info.size != .one) @compileError("retained row field cannot be a slice or many-pointer");
        },
        .optional => |info| {
            if (@typeInfo(info.child) == .pointer) @compileError("retained row field cannot be an optional pointer");
        },
        else => {},
    }
}

fn assertPlainValue(comptime Value: type) void {
    inline for (@typeInfo(Value).@"struct".field_names) |field_name| {
        switch (@typeInfo(@FieldType(Value, field_name))) {
            .pointer, .optional => @compileError("retained sub-row cannot contain pointers or optionals"),
            else => {},
        }
    }
}

const RetentionLayout = struct {
    fn of(comptime Layout: type, comptime Syntax: type) Layout {
        @setEvalBranchQuota(20_000);

        var result: Layout = undefined;

        inline for (@typeInfo(Layout).@"struct".field_names) |name| {
            @field(result, name) = if (comptime std.mem.eql(u8, name, "base"))
                allocation(Syntax) + if (@hasField(Syntax, "function_name"))
                    allocation(std.meta.Child(std.meta.Child(@FieldType(Syntax, "function_name"))))

                else
                    0

            else if (comptime std.mem.eql(u8, name, "tables"))
                &tables(std.meta.Child(@FieldType(Layout, name)), Syntax)
            else if (comptime std.mem.eql(u8, name, "constants"))
                &constantIndex(std.meta.Child(@FieldType(Layout, name)), @FieldType(Syntax, name))
            else
                &index(std.meta.Child(@FieldType(Layout, name)), @FieldType(Syntax, name));
        }

        return result;
    }
    fn tables(comptime Layout: type, comptime Syntax: type) Layout {
        var result: Layout = undefined;
        var base: u64 = 0;

        result.order = &index(std.meta.Child(@FieldType(Layout, "order")), @FieldType(Syntax, "type_order"));

        inline for (.{ "types", "expressions", "blocks" }) |name| {
            const Table = std.meta.Child(@FieldType(Syntax, name));

            @field(result, name) = &columns(std.meta.Child(@FieldType(Layout, name)), Table);

            base += allocation(Table);
        }

        result.base = base;

        return result;
    }
    fn columns(comptime Layout: type, comptime Table: type) Layout {
        var result: Layout = undefined;

        inline for (@typeInfo(Layout).@"struct".field_names) |name| {
            const Item = std.meta.Child(@FieldType(Layout, name));
            const Slice = @FieldType(Table, name);

            @field(result, name) = &index(Item, Slice);
        }

        return result;
    }
    fn constantIndex(comptime Layout: type, comptime Slice: type) Layout {
        const Element = std.meta.Child(Slice);
        const Constant = std.meta.Child(Element);
        const Span = std.meta.Child(@FieldType(Constant, "span"));

        return .{
            .stride = @sizeOf(Element) + @sizeOf(Constant) + 2 * allocation(Span),
            .padding = (@alignOf(Element) - 1) + (@alignOf(Constant) - 1),
        };
    }
    fn index(comptime Layout: type, comptime Slice: type) Layout {
        const Element = std.meta.Child(Slice);
        var stride: u64 = @sizeOf(Element);
        var padding: u64 = @alignOf(Element) - 1;

        if (comptime @typeInfo(Element) == .pointer) {
            const Row = std.meta.Child(Element);

            stride += @sizeOf(Row);
            padding += @alignOf(Row) - 1;

            inline for (@typeInfo(Row).@"struct".field_names) |field_name| {
                const Field = @FieldType(Row, field_name);

                if (comptime @typeInfo(Field) == .pointer) {
                    const Sub = std.meta.Child(Field);
                    stride += @sizeOf(Sub);
                    padding += @alignOf(Sub) - 1;
                }
            }
        }

        return .{ .stride = stride, .padding = padding };
    }

    fn allocation(comptime Value: type) u64 {
        return @sizeOf(Value) + @alignOf(Value) - 1;
    }
};
