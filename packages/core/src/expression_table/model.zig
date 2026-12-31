const Layouts = @import("../ir.zig").Layouts;
const std = @import("std");
pub const none_id = std.math.maxInt(u32);

pub const ExpressionKind = if (Layouts != void) Layouts.ExpressionKind else enum {
    Integer,
    NegativeInteger,
    Float,
    String,
    Boolean,
    None,
    Unit,
    Some,
    Capture,
    Task,
    AwaitTask,
    CancelTask,
    Parallel,
    OptionalValue,
    EnumValue,
    ErrorValue,
    Reference,
    StoreGet,
    Field,
    Index,
    Length,
    List,
    Tuple,
    TupleField,
    Template,
    ListOperation,
    Transform,
    Scope,
    Iteration,
    ListUpdate,
    Call,
    Unary,
    Binary,
    Conditional,
    Match,
    Object,
    UnionValue,
    UnionMatch,
    Map,
    SystemOp,
    MutRef,
    MutProject,
    MutWrite,
};

pub const SystemOpKind = if (Layouts != void) Layouts.SystemOpKind else enum {
    SpinLoopHint,
    AtomicInit,
    AtomicLoad,
    AtomicStore,
    AtomicFetchAdd,
    AtomicFetchSub,
    AtomicFetchOr,
    AtomicFetchAnd,
    AtomicFetchXor,
    AtomicCmpXchgWeak,
    AtomicCmpXchgStrong,
    AlignedSliceAlloc,
    AlignedSliceAsSlice,
    PageRegionMap,
    PageRegionCommit,
    PageRegionRelease,
    PageRegionAsAlignedSlice,
    AlignedSliceWrite,
    AlignedSliceCopyFrom,
    AlignedSliceFill,
    PageRegionWrite,
    PageRegionSetByte,
    PageRegionIntoAlignedSlice,
    FixedArrayFilled,
    FixedArrayToArray,
    JsonDecode,
    JsonTryDecode,
    JsonEncode,
    JsonEncodePretty,
};

pub const CollectionKind = if (Layouts != void) Layouts.CollectionKind else enum {
    Push,
    Pop,
    Sort,
    Reverse,
    Splice,
    Concat,
    Slice,
    MapGet,
    MapHas,
    MapSet,
    MapDelete,
    SetAdd,
    SetHas,
    SetDelete,
    Append,
    AppendAssumeCapacity,
    AppendSliceAssumeCapacity,
    AssumeCapacitySlice,
};

pub const TransformKind = if (Layouts != void) Layouts.TransformKind else enum {
    Map,
    Filter,
    Reduce,
    Every,
    Some,
    Sort,
    ParallelMap,
};

pub const UnaryOperator = if (Layouts != void) Layouts.UnaryOperator else enum {
    Negate,
    Not,
    Copy,
    Widen,
    IntToF64,
    IntTryU8,
    IntTryU16,
    IntTryU32,
    Abs,
    IntClz,
    IntCtz,
    IntPopCount,
    IntByteSwap,
    IntIsPowerOfTwo,
    FloatIsFinite,
    FloatIsInfinite,
    FloatFloor,
    FloatCeil,
    FloatRound,
    FloatTrunc,
    FloatSqrt,
    FloatWiden,
    FloatNarrow,
    FloatBits,
    BoolToInt,
    StringBytes,
    StringTrim,
    StringTrimStart,
    StringTrimEnd,
    EnumOrdinal,
    TagName,
    ErrorName,
    WalkLimit,
    BitNot,
    IntBitReverse,
    VecSplat,
    VecReduceMax,
    VecReduceMin,
    VecReduceOr,
    VecReduceAnd,
    VecReduceAdd,
    ArrayWithCapacity,
    IntBitsToFloat,
    BytesToString,
    IntToF32,
    IntTryU64,
    IntTryI32,
    IntTryI64,
    IntTrunc,
    FloatTryInt,
    Throw,
    MapValues,
    MapKeys,
    SetValues,
};

pub const BinaryOperator = if (Layouts != void) Layouts.BinaryOperator else enum {
    Coalesce,
    Add,
    Subtract,
    Multiply,
    Divide,
    Remainder,
    Equal,
    NotEqual,
    Less,
    LessEqual,
    Greater,
    GreaterEqual,
    LogicalAnd,
    LogicalOr,
    BitAnd,
    BitOr,
    BitXor,
    ShiftLeft,
    ShiftRight,
    WrapAdd,
    WrapSub,
    WrapMul,
    SatSub,
    VecEq,
    VecNe,
    VecLt,
    VecLe,
    VecGt,
    VecGe,
    ArrayFilled,
    SameStorage,
};

pub const Table = struct {
    pub fn count(self: Table) usize {
        return self.kinds.len;
    }

    pub fn at(self: Table, index: usize) @import("row.zig").Expression {
        return @import("row.zig").Reader.expression(&self, index);
    }

    pub fn get(self: Table, id: @import("../ir.zig").ExprId) @import("row.zig").Expression {
        return self.at(@backingInt(id));
    }
    /// The function the expression at `index` calls, read without decoding the rest of its row.
    pub fn callee(self: Table, index: usize) ?@import("../ir.zig").FunctionId {
        return if (self.kinds[index] == .Call) @fromBackingInt(self.extra[self.lhs[index]]) else null;
    }
    /// Whether the expression at `index` starts, awaits or cancels tasks.
    pub fn concurrent(self: Table, index: usize) bool {
        return switch (self.kinds[index]) {
            .Task, .AwaitTask, .CancelTask, .Parallel => true,
            else => false,
        };
    }

    pub const validStructure = @import("model.zig").Validation.structure;

    pub fn fromValues(allocator: @import("std").mem.Allocator, values: []const @import("../ir.zig").Expression) @import("std").mem.Allocator.Error!Table {
        var storage: @import("storage.zig") = .{};

        errdefer storage.deinit(allocator);

        for (values) |value| _ = try storage.append(allocator, value);

        return storage.finish(allocator);
    }

    extra: []const u32 = &.{},
    kinds: []const ExpressionKind = &.{},
    lhs: []const u32 = &.{},
    rhs: []const u32 = &.{},
    spans: []const u64 = &.{},
    strings: []const []const u8 = &.{},
    types: []const u32 = &.{},
};

comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.Expressions, Table, true);
}

pub fn convertEnum(comptime Target: type, source: anytype) Target {
    inline for (@typeInfo(@TypeOf(source)).@"enum".field_names) |name| {
        if (source == @field(@TypeOf(source), name)) return @field(Target, pascal(name));
    }

    unreachable;
}

fn pascal(comptime name: []const u8) []const u8 {
    comptime var result: []const u8 = "";
    comptime var uppercase = true;

    inline for (name) |character| {
        if (character == '_') {
            uppercase = true;
        } else {
            result = result ++ .{if (uppercase) std.ascii.toUpper(character) else character};
            uppercase = false;
        }
    }

    return result;
}

pub const Validation = struct {
    pub fn structure(table: Table) bool {
        const rows = table.kinds.len;

        if (rows > none_id or table.extra.len > none_id or table.strings.len > none_id) return false;
        if (rows != table.types.len or rows != table.lhs.len or rows != table.rhs.len) return false;
        if (table.spans.len != 2 * @as(u64, rows)) return false;

        for (table.spans) |offset| {
            if (offset > std.math.maxInt(usize)) return false;
        }

        var extra_cursor: usize = 0;
        var string_cursor: usize = 0;

        for (table.kinds, table.lhs, table.rhs, 0..) |kind, lhs, rhs, index| {
            const count: u64 = rhs;

            const words: u64 = switch (kind) {
                .Integer, .NegativeInteger, .Float, .Field, .TupleField, .Index, .UnionValue => continue,
                .MutWrite => {
                    if (lhs >= index or rhs >= index) return false;

                    continue;
                },
                .None, .Unit, .Boolean, .String, .Some, .Capture, .AwaitTask, .CancelTask, .OptionalValue, .EnumValue, .ErrorValue, .Reference, .StoreGet, .Length => {
                    if (rhs != 0) return false;

                    switch (kind) {
                        .None, .Unit => if (lhs != 0) return false,
                        .Boolean => if (lhs > 1) return false,
                        .String => {
                            if (lhs != string_cursor or string_cursor >= table.strings.len) return false;

                            string_cursor += 1;
                        },
                        else => {},
                    }

                    continue;
                },
                .MutRef => {
                    if (lhs >= index or rhs != 0) return false;

                    continue;
                },
                .Unary => {
                    if (rhs > @backingInt(UnaryOperator.SetValues)) return false;

                    continue;
                },
                .Binary, .Conditional, .ListUpdate => 2,
                .List, .Tuple, .Template => count,
                .Map => 2 * count,
                .Task => 1 + count,
                .Parallel => 2 * count,
                .ListOperation, .SystemOp, .Call => 2 + count,
                .Transform => 4 + count,
                .Scope => 1 + 3 * count,
                .Iteration => 6,
                .Match => 2 + 2 * count,
                .Object => blk: {
                    if (lhs != extra_cursor or extra_cursor == table.extra.len) return false;

                    break :blk 1 + 2 * count + table.extra[extra_cursor];
                },
                .UnionMatch => 2 + 3 * count,
                .MutProject => switch (rhs) {
                    0 => 1,
                    1 => 3,
                    else => return false,
                },
            };

            if (lhs != extra_cursor or words > table.extra.len - extra_cursor) return false;

            const end = extra_cursor + @as(usize, @intCast(words));

            switch (kind) {
                .Binary => if (rhs > @backingInt(BinaryOperator.SameStorage)) return false,
                .ListOperation => if (table.extra[extra_cursor] > @backingInt(CollectionKind.AssumeCapacitySlice)) return false,
                .SystemOp => if (table.extra[extra_cursor] > @backingInt(SystemOpKind.JsonEncodePretty)) return false,
                .Transform => if (table.extra[extra_cursor] > @backingInt(TransformKind.ParallelMap)) return false,
                .Iteration => if (rhs > 1) return false,
                .Scope => for (table.extra[end - rhs .. end]) |borrow| {
                    if (borrow > 1) return false;
                },
                .MutProject => {
                    if (table.extra[extra_cursor] >= index) return false;

                    if (rhs == 1) {
                        const default_value = table.extra[extra_cursor + 2];

                        if (table.extra[extra_cursor + 1] >= index) return false;
                        if (default_value != none_id and default_value >= index) return false;
                    }
                },
                else => {},
            }

            extra_cursor = end;
        }

        return extra_cursor == table.extra.len and string_cursor == table.strings.len;
    }
};
