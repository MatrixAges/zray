const h = @import("../../helpers.zig");

test "shifts check constant amounts against the left operand width" {
    inline for (.{
        .{ "u8", "in << 7", "in << 8" },
        .{ "u8", "in >> 7", "in >> 8" },
        .{ "u8", "in << (263).trunc_u8", "in << (264).trunc_u8" },
        .{ "u16", "in << 15", "in << 16" },
        .{ "u32", "1 << 31", "1 << 32" },
        .{ "u64", "1 << 63", "1 << 64" },
        .{ "i32", "in >> 31", "in << 32" },
        .{ "i64", "in >> 63", "in >> 64" },
        .{ "Vec<u32, 4>", "in << 31", "in << 32" },
        .{ "Vec<u32, 4>", "in << [0, 1, 15, 31]", "in << [0, 1, 15, 32]" },
        .{ "Vec<u32, 4>", "in >> Vec.splat(31)", "in >> Vec.splat(32)" },
    }) |case| {
        const prefix = "export type Input = " ++ case[0] ++ "\n" ++
            "export type Output = " ++ case[0] ++ "\n" ++
            "export default function (in: Input): Output { return ";

        try h.analyzeCase(prefix ++ case[1] ++ " }", null);
        try h.analyzeCase(prefix ++ case[2] ++ " }", .type_mismatch);
    }
}

test "literal shifts use the contextual integer width" {
    try h.analyzeCase("export type Input = void\n export type Output = u32\n export default function (in: Input): Output { return 1 << 36 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\n export type Output = u64\n export default function (in: Input): Output { return 1 << 36 }", null);
}

test "shifts accept a runtime amount" {
    try h.analyzeCase("export type Input = u32\n export type Output = u32\n export default function (in: Input): Output { const shift = in\n return in << shift }", null);
}

test "operators reject bool: add" {
    try h.analyzeCase("export type Input = { left: bool\n right: bool }\n export type Output = bool\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject bool: subtract" {
    try h.analyzeCase("export type Input = { left: bool\n right: bool }\n export type Output = bool\n export default function (in: Input): Output { return in.left - in.right }", .type_mismatch);
}

test "operators reject bool: multiply" {
    try h.analyzeCase("export type Input = { left: bool\n right: bool }\n export type Output = bool\n export default function (in: Input): Output { return in.left * in.right }", .type_mismatch);
}

test "operators reject bool: divide" {
    try h.analyzeCase("export type Input = { left: bool\n right: bool }\n export type Output = bool\n export default function (in: Input): Output { return in.left / in.right }", .type_mismatch);
}

test "operators reject bool: remainder" {
    try h.analyzeCase("export type Input = { left: bool\n right: bool }\n export type Output = bool\n export default function (in: Input): Output { return in.left % in.right }", .type_mismatch);
}

test "operators reject string: add" {
    try h.analyzeCase("export type Input = { left: string\n right: string }\n export type Output = string\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject string: subtract" {
    try h.analyzeCase("export type Input = { left: string\n right: string }\n export type Output = string\n export default function (in: Input): Output { return in.left - in.right }", .type_mismatch);
}

test "operators reject string: multiply" {
    try h.analyzeCase("export type Input = { left: string\n right: string }\n export type Output = string\n export default function (in: Input): Output { return in.left * in.right }", .type_mismatch);
}

test "operators reject string: divide" {
    try h.analyzeCase("export type Input = { left: string\n right: string }\n export type Output = string\n export default function (in: Input): Output { return in.left / in.right }", .type_mismatch);
}

test "operators reject string: remainder" {
    try h.analyzeCase("export type Input = { left: string\n right: string }\n export type Output = string\n export default function (in: Input): Output { return in.left % in.right }", .type_mismatch);
}

test "operators reject u64[]: add" {
    try h.analyzeCase("export type Input = { left: u64[]\n right: u64[] }\n export type Output = u64[]\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject u64[]: subtract" {
    try h.analyzeCase("export type Input = { left: u64[]\n right: u64[] }\n export type Output = u64[]\n export default function (in: Input): Output { return in.left - in.right }", .type_mismatch);
}

test "operators reject u64[]: multiply" {
    try h.analyzeCase("export type Input = { left: u64[]\n right: u64[] }\n export type Output = u64[]\n export default function (in: Input): Output { return in.left * in.right }", .type_mismatch);
}

test "operators reject u64[]: divide" {
    try h.analyzeCase("export type Input = { left: u64[]\n right: u64[] }\n export type Output = u64[]\n export default function (in: Input): Output { return in.left / in.right }", .type_mismatch);
}

test "operators reject u64[]: remainder" {
    try h.analyzeCase("export type Input = { left: u64[]\n right: u64[] }\n export type Output = u64[]\n export default function (in: Input): Output { return in.left % in.right }", .type_mismatch);
}

test "operators reject mixed u8 u16: add" {
    try h.analyzeCase("export type Input = { left: u8\n right: u16 }\n export type Output = u8\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators widen mixed u8 u16: less" {
    try h.analyzeCase("export type Input = { left: u8\n right: u16 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", null);
}

test "operators reject mixed u32 u64: add" {
    try h.analyzeCase("export type Input = { left: u32\n right: u64 }\n export type Output = u32\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators widen mixed u32 u64: less" {
    try h.analyzeCase("export type Input = { left: u32\n right: u64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", null);
}

test "operators reject mixed i32 i64: add" {
    try h.analyzeCase("export type Input = { left: i32\n right: i64 }\n export type Output = i32\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators widen mixed i32 i64: less" {
    try h.analyzeCase("export type Input = { left: i32\n right: i64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", null);
}

test "operators reject mixed u32 i32: less" {
    try h.analyzeCase("export type Input = { left: u32\n right: i32 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}

test "operators reject mixed i32 u64: less" {
    try h.analyzeCase("export type Input = { left: i32\n right: u64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}

test "operators reject mixed i32 u32: less" {
    try h.analyzeCase("export type Input = { left: i32\n right: u32 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}

test "operators reject mixed i64 u64: add" {
    try h.analyzeCase("export type Input = { left: i64\n right: u64 }\n export type Output = i64\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject mixed i64 u64: less" {
    try h.analyzeCase("export type Input = { left: i64\n right: u64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}

test "operators reject mixed f32 f64: add" {
    try h.analyzeCase("export type Input = { left: f32\n right: f64 }\n export type Output = f32\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject mixed f32 f64: less" {
    try h.analyzeCase("export type Input = { left: f32\n right: f64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}

test "operators reject mixed u64 f64: add" {
    try h.analyzeCase("export type Input = { left: u64\n right: f64 }\n export type Output = u64\n export default function (in: Input): Output { return in.left + in.right }", .type_mismatch);
}

test "operators reject mixed u64 f64: less" {
    try h.analyzeCase("export type Input = { left: u64\n right: f64 }\n export type Output = bool\n export default function (in: Input): Output { return in.left < in.right }", .type_mismatch);
}
