const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;
pub const PairInput = struct { left: []const u8, right: []const u8 };
pub const HmacInput = struct { key: []const u8, data: []const u8 };
pub const VerifyHmacInput = struct { key: []const u8, data: []const u8, tag: []const u8 };
pub const HkdfInput = struct { key: []const u8, salt: []const u8, info: []const u8, length: u32 };
pub const Pbkdf2Input = struct { password: []const u8, salt: []const u8, iterations: u32, length: u32 };
pub const EncryptInput = struct { key: []const u8, nonce: []const u8, data: []const u8, aad: []const u8 };
pub const DecryptInput = struct { key: []const u8, nonce: []const u8, ciphertext: []const u8, tag: []const u8, aad: []const u8 };
pub const Encrypted = struct { ciphertext: []u8, tag: []u8 };

pub const ScryptInput = struct {
    password: []const u8,
    salt: []const u8,
    cost: u32,
    block_size: u32,
    parallelism: u32,
    length: u32,
    max_memory: u64,
};

const Args = struct {
    op: u8,
    data: []const u8 = &.{},
    parts: []const []const u8 = &.{},
    key: []const u8 = &.{},
    salt: []const u8 = &.{},
    info: []const u8 = &.{},
    nonce: []const u8 = &.{},
    aad: []const u8 = &.{},
    tag: []const u8 = &.{},
    cost: u32 = 0,
    block_size: u32 = 0,
    parallelism: u32 = 0,
    length: u32 = 0,
    max_memory: u64 = 0,
};

fn invoke(arena: *std.heap.ArenaAllocator, io: std.Io, args: Args) !program.Output {
    const input: program.Input = .{
        .op = args.op,
        .data = args.data,
        .parts = args.parts,
        .key = args.key,
        .salt = args.salt,
        .info = args.info,
        .nonce = args.nonce,
        .aad = args.aad,
        .tag = args.tag,
        .cost = args.cost,
        .block_size = args.block_size,
        .parallelism = args.parallelism,
        .length = args.length,
        .max_memory = args.max_memory,
    };

    const raw = if (comptime @hasDecl(program, "requires_io") and program.requires_io)
        try program.execute(arena, input, io)
    else
        try program.execute(arena, input);

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn callData(allocator: Allocator, args: Args) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, std.testing.io, args);

    return allocator.dupe(u8, out.data);
}

fn callBool(args: Args) !bool {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = try invoke(&arena, std.testing.io, args);

    return out.flag;
}

fn callEncrypt(allocator: Allocator, args: Args) !Encrypted {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, std.testing.io, args);
    const ciphertext = try allocator.dupe(u8, out.data);

    errdefer allocator.free(ciphertext);

    const tag = try allocator.dupe(u8, out.tag);

    return .{ .ciphertext = ciphertext, .tag = tag };
}

pub fn sha256(allocator: Allocator, data: []const u8) ![]u8 {
    return callData(allocator, .{ .op = 0, .data = data });
}

pub fn sha256Parts(allocator: Allocator, parts: []const []const u8) ![]u8 {
    return callData(allocator, .{ .op = 1, .parts = parts });
}

pub fn sha512(allocator: Allocator, data: []const u8) ![]u8 {
    return callData(allocator, .{ .op = 2, .data = data });
}

pub fn timingSafeEqual(in: PairInput) !bool {
    return callBool(.{ .op = 3, .key = in.left, .data = in.right });
}

pub fn hmacSha256(allocator: Allocator, in: HmacInput) ![]u8 {
    return callData(allocator, .{ .op = 4, .key = in.key, .data = in.data });
}

pub fn hmacSha512(allocator: Allocator, in: HmacInput) ![]u8 {
    return callData(allocator, .{ .op = 5, .key = in.key, .data = in.data });
}

pub fn verifyHmacSha256(in: VerifyHmacInput) !bool {
    return callBool(.{ .op = 6, .key = in.key, .data = in.data, .tag = in.tag });
}

pub fn verifyHmacSha512(in: VerifyHmacInput) !bool {
    return callBool(.{ .op = 7, .key = in.key, .data = in.data, .tag = in.tag });
}

pub fn hkdfSha256(allocator: Allocator, in: HkdfInput) ![]u8 {
    return callData(allocator, .{ .op = 8, .key = in.key, .salt = in.salt, .info = in.info, .length = in.length });
}

pub fn hkdfSha512(allocator: Allocator, in: HkdfInput) ![]u8 {
    return callData(allocator, .{ .op = 9, .key = in.key, .salt = in.salt, .info = in.info, .length = in.length });
}

pub fn pbkdf2Sha256(allocator: Allocator, in: Pbkdf2Input) ![]u8 {
    return callData(allocator, .{ .op = 10, .key = in.password, .salt = in.salt, .cost = in.iterations, .length = in.length });
}

pub fn pbkdf2Sha512(allocator: Allocator, in: Pbkdf2Input) ![]u8 {
    return callData(allocator, .{ .op = 11, .key = in.password, .salt = in.salt, .cost = in.iterations, .length = in.length });
}

pub fn encryptAes128Gcm(allocator: Allocator, in: EncryptInput) !Encrypted {
    return callEncrypt(allocator, .{ .op = 12, .key = in.key, .nonce = in.nonce, .data = in.data, .aad = in.aad });
}

pub fn decryptAes128Gcm(allocator: Allocator, in: DecryptInput) ![]u8 {
    return callData(allocator, .{ .op = 13, .key = in.key, .nonce = in.nonce, .data = in.ciphertext, .tag = in.tag, .aad = in.aad });
}

pub fn encryptAes256Gcm(allocator: Allocator, in: EncryptInput) !Encrypted {
    return callEncrypt(allocator, .{ .op = 14, .key = in.key, .nonce = in.nonce, .data = in.data, .aad = in.aad });
}

pub fn decryptAes256Gcm(allocator: Allocator, in: DecryptInput) ![]u8 {
    return callData(allocator, .{ .op = 15, .key = in.key, .nonce = in.nonce, .data = in.ciphertext, .tag = in.tag, .aad = in.aad });
}

pub fn encryptChaCha20Poly1305(allocator: Allocator, in: EncryptInput) !Encrypted {
    return callEncrypt(allocator, .{ .op = 16, .key = in.key, .nonce = in.nonce, .data = in.data, .aad = in.aad });
}

pub fn decryptChaCha20Poly1305(allocator: Allocator, in: DecryptInput) ![]u8 {
    return callData(allocator, .{ .op = 17, .key = in.key, .nonce = in.nonce, .data = in.ciphertext, .tag = in.tag, .aad = in.aad });
}

pub fn scrypt(allocator: Allocator, in: ScryptInput) ![]u8 {
    return callData(allocator, .{
        .op = 18,
        .key = in.password,
        .salt = in.salt,
        .cost = in.cost,
        .block_size = in.block_size,
        .parallelism = in.parallelism,
        .length = in.length,
        .max_memory = in.max_memory,
    });
}

pub fn randomUuidV4(allocator: Allocator, io: std.Io) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, io, .{ .op = 19 });

    return allocator.dupe(u8, out.data);
}
