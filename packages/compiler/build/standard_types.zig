const main = @import("main");
const execution = @import("execution");
const io = @import("io");

// Standard implementations share the types of the generated calls that use them.
pub const native = struct {
    pub const @"std:simd" = if (@hasDecl(main.native, "std:simd")) main.native.@"std:simd" else if (@hasDecl(execution.native, "std:simd")) execution.native.@"std:simd" else if (@hasDecl(io.native, "std:simd")) io.native.@"std:simd" else struct {};
    pub const @"std:sys/io" = if (@hasDecl(io.native, "std:sys/io")) io.native.@"std:sys/io" else if (@hasDecl(execution.native, "std:sys/io")) execution.native.@"std:sys/io" else if (@hasDecl(main.native, "std:sys/io")) main.native.@"std:sys/io" else struct {};
    pub const @"std:sys/http" = if (@hasDecl(main.native, "std:sys/http")) main.native.@"std:sys/http" else struct {};
    pub const @"std:sys/process" = if (@hasDecl(io.native, "std:sys/process")) io.native.@"std:sys/process" else struct {};
    pub const @"std:sys/crypto" = if (@hasDecl(main.native, "std:sys/crypto")) main.native.@"std:sys/crypto" else if (@hasDecl(execution.native, "std:sys/crypto")) execution.native.@"std:sys/crypto" else if (@hasDecl(io.native, "std:sys/crypto")) io.native.@"std:sys/crypto" else struct {};
    pub const @"std:sys/context" = if (@hasDecl(io.native, "std:sys/context")) io.native.@"std:sys/context" else if (@hasDecl(main.native, "std:sys/context")) main.native.@"std:sys/context" else struct {};
};

pub const layouts = main.layouts;
