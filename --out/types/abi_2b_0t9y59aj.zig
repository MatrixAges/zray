const zxc_shard_00 = (@import("../types_ref/b_32.zig")).shard;
const zxc_shard_01 = (@import("../types_ref/b_28.zig")).shard;
const zxc_shard_02 = (@import("../types_ref/b_12.zig")).shard;
const zxc_shard_03 = (@import("../types_ref/b_14.zig")).shard;
const zxc_shard_04 = (@import("../types_ref/b_03.zig")).shard;
const zxc_shard_05 = (@import("../types_ref/b_11.zig")).shard;
const zxc_shard_06 = (@import("../types_ref/b_31.zig")).shard;
const zxc_shard_07 = (@import("../types_ref/b_08.zig")).shard;
const zxc_shard_08 = (@import("../types_ref/b_07.zig")).shard;
const zxc_shard_09 = (@import("../types_ref/b_30.zig")).shard;
const zxc_shard_0a = (@import("../types_ref/b_04.zig")).shard;
const zxc_shard_0b = (@import("../types_ref/b_3c.zig")).shard;
const typ_16a3g5a3 = (zxc_shard_00).typ_16a3g5a3;
const typ_1rh2iwvp = ((@import("../types_ref/b_10.zig")).shard).typ_1rh2iwvp;
const typ_24u3gj53 = (zxc_shard_01).typ_24u3gj53;
const typ_298yfmhf = ((@import("../types_ref/b_1e.zig")).shard).typ_298yfmhf;
const typ_2gqefy7h = (zxc_shard_02).typ_2gqefy7h;
const typ_3meufxta = ((@import("../types_ref/b_3b.zig")).shard).typ_3meufxta;
const typ_3qfrfkue = ((@import("../types_ref/b_1a.zig")).shard).typ_3qfrfkue;
const typ_3rupacec = (zxc_shard_01).typ_3rupacec;
const typ_3vt72u04 = (zxc_shard_03).typ_3vt72u04;
const typ_3z7knyom = ((@import("../types_ref/b_15.zig")).shard).typ_3z7knyom;
const typ_47g5jkuw = ((@import("../types_ref/b_01.zig")).shard).typ_47g5jkuw;
const typ_4vwixkjo = ((@import("../types_ref/b_24.zig")).shard).typ_4vwixkjo;
const typ_685yrmwq = (zxc_shard_04).typ_685yrmwq;
const typ_7fhcko7c = (zxc_shard_05).typ_7fhcko7c;
const typ_9x1y3h98 = ((@import("../types_ref/b_3e.zig")).shard).typ_9x1y3h98;
const typ_a5wlidi8 = (zxc_shard_06).typ_a5wlidi8;
const typ_aupoe6qz = (zxc_shard_05).typ_aupoe6qz;
const typ_b4qdl5jz = (zxc_shard_04).typ_b4qdl5jz;
const typ_bxxh4fvi = (zxc_shard_07).typ_bxxh4fvi;
const typ_ew27ngz3 = ((@import("../types_ref/b_27.zig")).shard).typ_ew27ngz3;
const typ_f0bnkbq6 = (zxc_shard_01).typ_f0bnkbq6;
const typ_fp7bhxdo = (zxc_shard_05).typ_fp7bhxdo;
const typ_grfewd6y = (zxc_shard_03).typ_grfewd6y;
const typ_h0wbowdq = ((@import("../types_ref/b_0c.zig")).shard).typ_h0wbowdq;
const typ_h4dvf8be = (zxc_shard_08).typ_h4dvf8be;
const typ_h61elymz = ((@import("../types_ref/b_26.zig")).shard).typ_h61elymz;
const typ_hlkgwn8w = ((@import("../types_ref/b_29.zig")).shard).typ_hlkgwn8w;
const typ_n91w0tcs = (zxc_shard_02).typ_n91w0tcs;
const typ_ojs0gzot = (zxc_shard_00).typ_ojs0gzot;
const typ_p4njautx = ((@import("../types_ref/b_2c.zig")).shard).typ_p4njautx;
const typ_pnhwlz85 = (zxc_shard_01).typ_pnhwlz85;
const typ_pvcdxwdc = (zxc_shard_07).typ_pvcdxwdc;
const typ_sodhbn34 = (zxc_shard_09).typ_sodhbn34;
const typ_ucoffxms = ((@import("../types_ref/b_3f.zig")).shard).typ_ucoffxms;
const typ_vgtgdlnm = (zxc_shard_08).typ_vgtgdlnm;
const typ_w057op17 = ((@import("../types_ref/b_13.zig")).shard).typ_w057op17;
const typ_wjexgsmo = (zxc_shard_09).typ_wjexgsmo;
const typ_xp8ip1ay = (zxc_shard_0a).typ_xp8ip1ay;
const typ_xv7rwkc6 = (zxc_shard_0a).typ_xv7rwkc6;
const typ_xvhjb5zr = ((@import("../types_ref/b_16.zig")).shard).typ_xvhjb5zr;
const typ_ys2gd2bw = (zxc_shard_0b).typ_ys2gd2bw;
const typ_zdswjo9a = ((@import("../types_ref/b_34.zig")).shard).typ_zdswjo9a;
const typ_zpn24xx4 = (zxc_shard_06).typ_zpn24xx4;
const typ_zpqb8wq6 = (zxc_shard_0b).typ_zpqb8wq6;
const typ_zrkqdro9 = (zxc_shard_08).typ_zrkqdro9;
const zx = ((@import("../types_ref/b_2f.zig")).shard).zx;

pub const native = struct {
    pub const @"std:sys/process" = struct {
        pub const TerminationKind = typ_298yfmhf;
        pub const EnvironmentEntry = typ_3meufxta;
        pub const Options = typ_2gqefy7h;
        pub const ByteArguments = typ_f0bnkbq6;
        pub const InputOptions = typ_3qfrfkue;
        pub const Result = typ_h4dvf8be;
        pub const BatchFailure = typ_ys2gd2bw;
        pub const SysProcess = typ_16a3g5a3;
        pub const __zx_cap_SysProcess__argv = struct {
            pub const Input = void;
            pub const Output = []const []const u8;
            pub const InputValue = void;
            pub const OutputValue = []const []const u8;
        };
        pub const __zx_cap_SysProcess__getEnv = struct {
            pub const Input = []const u8;
            pub const Output = ?[]const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = ?[]const u8;
        };
        pub const __zx_cap_SysProcess__cwd = struct {
            pub const Input = void;
            pub const Output = []const u8;
            pub const InputValue = void;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysProcess__cpuCount = struct {
            pub const Input = void;
            pub const Output = u32;
            pub const InputValue = void;
            pub const OutputValue = u32;
        };
        pub const __zx_cap_SysProcess__execStatus = struct {
            pub const Input = typ_xp8ip1ay;
            pub const Output = i32;
            pub const InputValue = typ_xp8ip1ay;
            pub const OutputValue = i32;
        };
        pub const __zx_cap_SysProcess__execStdout = struct {
            pub const Input = typ_4vwixkjo;
            pub const Output = []const u8;
            pub const InputValue = typ_4vwixkjo;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysProcess__spawnBatchSync = struct {
            pub const Input = []const []const []const u8;
            pub const Output = []const ?typ_ys2gd2bw;
            pub const InputValue = []const []const []const u8;
            pub const OutputValue = []const ?typ_ys2gd2bw;
        };
        pub const __zx_cap_SysProcess__spawnSync = struct {
            pub const Input = typ_2gqefy7h;
            pub const Output = typ_h4dvf8be;
            pub const InputValue = typ_2gqefy7h;
            pub const OutputValue = typ_h4dvf8be;
        };
        pub const __zx_cap_SysProcess__spawnSyncBytes = struct {
            pub const Input = typ_f0bnkbq6;
            pub const Output = typ_h4dvf8be;
            pub const InputValue = typ_f0bnkbq6;
            pub const OutputValue = typ_h4dvf8be;
        };
        pub const __zx_cap_SysProcess__spawnSyncWithInput = struct {
            pub const Input = typ_3qfrfkue;
            pub const Output = typ_h4dvf8be;
            pub const InputValue = typ_3qfrfkue;
            pub const OutputValue = typ_h4dvf8be;
        };
    };
    pub const @"std:sys/context" = struct {
        pub const Header = typ_pnhwlz85;
        pub const SysRequest = typ_24u3gj53;
        pub const SysSignal = typ_ucoffxms;
        pub const SysDeadline = typ_h61elymz;
        pub const __zx_cap_SysRequest__requestMethod = struct {
            pub const Input = void;
            pub const Output = []const u8;
            pub const InputValue = void;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysRequest__requestPath = struct {
            pub const Input = void;
            pub const Output = []const u8;
            pub const InputValue = void;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysRequest__requestQuery = struct {
            pub const Input = void;
            pub const Output = []const u8;
            pub const InputValue = void;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysRequest__requestHeaders = struct {
            pub const Input = void;
            pub const Output = []const typ_pnhwlz85;
            pub const InputValue = void;
            pub const OutputValue = []const typ_pnhwlz85;
        };
        pub const __zx_cap_SysRequest__requestHeader = struct {
            pub const Input = []const u8;
            pub const Output = ?[]const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = ?[]const u8;
        };
        pub const __zx_cap_SysSignal__signalIsAborted = struct {
            pub const Input = void;
            pub const Output = bool;
            pub const InputValue = void;
            pub const OutputValue = bool;
        };
        pub const __zx_cap_SysSignal__signalCheck = struct {
            pub const Input = void;
            pub const Output = void;
            pub const InputValue = void;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysDeadline__deadlineRemainingMs = struct {
            pub const Input = void;
            pub const Output = ?u64;
            pub const InputValue = void;
            pub const OutputValue = ?u64;
        };
        pub const __zx_cap_SysDeadline__deadlineIsExpired = struct {
            pub const Input = void;
            pub const Output = bool;
            pub const InputValue = void;
            pub const OutputValue = bool;
        };
        pub const __zx_cap_SysDeadline__deadlineNs = struct {
            pub const Input = void;
            pub const Output = ?u64;
            pub const InputValue = void;
            pub const OutputValue = ?u64;
        };
        pub const __zx_cap_SysDeadline__deadlineCheck = struct {
            pub const Input = void;
            pub const Output = void;
            pub const InputValue = void;
            pub const OutputValue = void;
        };
    };
    pub const @"std:sys/io" = struct {
        pub const Kind = typ_h0wbowdq;
        pub const Stat = typ_ew27ngz3;
        pub const TimestampNs = typ_w057op17;
        pub const DirectoryEntry = typ_sodhbn34;
        pub const SysIo = typ_zpqb8wq6;
        pub const __zx_cap_SysIo__readFile = struct {
            pub const Input = typ_a5wlidi8;
            pub const Output = []const u8;
            pub const InputValue = typ_a5wlidi8;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__readFilePrefix = struct {
            pub const Input = typ_a5wlidi8;
            pub const Output = ?[]const u8;
            pub const InputValue = typ_a5wlidi8;
            pub const OutputValue = ?[]const u8;
        };
        pub const __zx_cap_SysIo__readFileOptional = struct {
            pub const Input = []const u8;
            pub const Output = ?[]const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = ?[]const u8;
        };
        pub const __zx_cap_SysIo__writeFile = struct {
            pub const Input = typ_1rh2iwvp;
            pub const Output = void;
            pub const InputValue = typ_1rh2iwvp;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__writeFileAtomic = struct {
            pub const Input = typ_grfewd6y;
            pub const Output = void;
            pub const InputValue = typ_grfewd6y;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__truncate = struct {
            pub const Input = typ_685yrmwq;
            pub const Output = void;
            pub const InputValue = typ_685yrmwq;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__readRange = struct {
            pub const Input = typ_xv7rwkc6;
            pub const Output = []const u8;
            pub const InputValue = typ_xv7rwkc6;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__mkdir = struct {
            pub const Input = typ_vgtgdlnm;
            pub const Output = void;
            pub const InputValue = typ_vgtgdlnm;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__readdir = struct {
            pub const Input = []const u8;
            pub const Output = []const []const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = []const []const u8;
        };
        pub const __zx_cap_SysIo__readdirMetadata = struct {
            pub const Input = []const u8;
            pub const Output = []const typ_sodhbn34;
            pub const InputValue = []const u8;
            pub const OutputValue = []const typ_sodhbn34;
        };
        pub const __zx_cap_SysIo__readdirMetadataBytes = struct {
            pub const Input = []const u8;
            pub const Output = []const typ_sodhbn34;
            pub const InputValue = []const u8;
            pub const OutputValue = []const typ_sodhbn34;
        };
        pub const __zx_cap_SysIo__mkdtemp = struct {
            pub const Input = []const u8;
            pub const Output = []const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__rmdir = struct {
            pub const Input = []const u8;
            pub const Output = void;
            pub const InputValue = []const u8;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__stat = struct {
            pub const Input = []const u8;
            pub const Output = typ_ew27ngz3;
            pub const InputValue = []const u8;
            pub const OutputValue = typ_ew27ngz3;
        };
        pub const __zx_cap_SysIo__statBytes = struct {
            pub const Input = []const u8;
            pub const Output = typ_ew27ngz3;
            pub const InputValue = []const u8;
            pub const OutputValue = typ_ew27ngz3;
        };
        pub const __zx_cap_SysIo__lstat = struct {
            pub const Input = []const u8;
            pub const Output = typ_ew27ngz3;
            pub const InputValue = []const u8;
            pub const OutputValue = typ_ew27ngz3;
        };
        pub const __zx_cap_SysIo__unlink = struct {
            pub const Input = []const u8;
            pub const Output = void;
            pub const InputValue = []const u8;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__remove = struct {
            pub const Input = typ_vgtgdlnm;
            pub const Output = void;
            pub const InputValue = typ_vgtgdlnm;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__rename = struct {
            pub const Input = typ_fp7bhxdo;
            pub const Output = void;
            pub const InputValue = typ_fp7bhxdo;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__copyFile = struct {
            pub const Input = typ_zrkqdro9;
            pub const Output = void;
            pub const InputValue = typ_zrkqdro9;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__exists = struct {
            pub const Input = []const u8;
            pub const Output = bool;
            pub const InputValue = []const u8;
            pub const OutputValue = bool;
        };
        pub const __zx_cap_SysIo__realpath = struct {
            pub const Input = []const u8;
            pub const Output = []const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__readlink = struct {
            pub const Input = []const u8;
            pub const Output = []const u8;
            pub const InputValue = []const u8;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__chmod = struct {
            pub const Input = typ_gtyeos5q;
            pub const Output = void;
            pub const InputValue = typ_gtyeos5q;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__monotonicNs = struct {
            pub const Input = void;
            pub const Output = u64;
            pub const InputValue = void;
            pub const OutputValue = u64;
        };
        pub const __zx_cap_SysIo__nowUnixNs = struct {
            pub const Input = void;
            pub const Output = i64;
            pub const InputValue = void;
            pub const OutputValue = i64;
        };
        pub const __zx_cap_SysIo__sleepMs = struct {
            pub const Input = u64;
            pub const Output = void;
            pub const InputValue = u64;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__readStdin = struct {
            pub const Input = u64;
            pub const Output = []const u8;
            pub const InputValue = u64;
            pub const OutputValue = []const u8;
        };
        pub const __zx_cap_SysIo__writeStdout = struct {
            pub const Input = []const u8;
            pub const Output = void;
            pub const InputValue = []const u8;
            pub const OutputValue = void;
        };
        pub const __zx_cap_SysIo__writeStderr = struct {
            pub const Input = []const u8;
            pub const Output = void;
            pub const InputValue = []const u8;
            pub const OutputValue = void;
        };
    };
    pub const @"std:simd" = struct {
        pub const Vec16x3 = typ_wjexgsmo;
        pub const Vec8x3 = typ_7fhcko7c;
        pub const Vec16x4 = typ_aupoe6qz;
        pub const Vec24 = typ_3vt72u04;
        pub const loadVec16 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const loadVec16Padded = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const loadVec32 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(32, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(32, u8);
        };
        pub const loadVec32Padded = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(32, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(32, u8);
        };
        pub const loadVec64 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(64, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(64, u8);
        };
        pub const loadVec64Padded = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(64, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(64, u8);
        };
        pub const tableLookup16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const tableLookup16Or = struct {
            pub const Input = typ_n91w0tcs;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_n91w0tcs;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const pairAdd16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const shufflePrev16 = struct {
            pub const Input = typ_bxxh4fvi;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_bxxh4fvi;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const movemask16 = struct {
            pub const Input = (zx).Vec(16, u8);
            pub const Output = u16;
            pub const InputValue = (zx).Vec(16, u8);
            pub const OutputValue = u16;
        };
        pub const boolMask16 = struct {
            pub const Input = (zx).Vec(16, bool);
            pub const Output = u16;
            pub const InputValue = (zx).Vec(16, bool);
            pub const OutputValue = u16;
        };
        pub const boolMaskBulk64 = struct {
            pub const Input = typ_b4qdl5jz;
            pub const Output = u64;
            pub const InputValue = typ_b4qdl5jz;
            pub const OutputValue = u64;
        };
        pub const movemaskBulk64 = struct {
            pub const Input = typ_zdswjo9a;
            pub const Output = u64;
            pub const InputValue = typ_zdswjo9a;
            pub const OutputValue = u64;
        };
        pub const prefixXor64 = struct {
            pub const Input = u64;
            pub const Output = u64;
            pub const InputValue = u64;
            pub const OutputValue = u64;
        };
        pub const bytePopCount64 = struct {
            pub const Input = u64;
            pub const Output = u64;
            pub const InputValue = u64;
            pub const OutputValue = u64;
        };
        pub const low8 = struct {
            pub const Input = (zx).Vec(16, u8);
            pub const Output = (zx).Vec(8, u8);
            pub const InputValue = (zx).Vec(16, u8);
            pub const OutputValue = (zx).Vec(8, u8);
        };
        pub const loadVec8U16 = struct {
            pub const Input = typ_9x1y3h98;
            pub const Output = (zx).Vec(8, u16);
            pub const InputValue = typ_9x1y3h98;
            pub const OutputValue = (zx).Vec(8, u16);
        };
        pub const loadVec4U32 = struct {
            pub const Input = typ_xvhjb5zr;
            pub const Output = (zx).Vec(4, u32);
            pub const InputValue = typ_xvhjb5zr;
            pub const OutputValue = (zx).Vec(4, u32);
        };
        pub const loadVec2U64 = struct {
            pub const Input = typ_47g5jkuw;
            pub const Output = (zx).Vec(2, u64);
            pub const InputValue = typ_47g5jkuw;
            pub const OutputValue = (zx).Vec(2, u64);
        };
        pub const loadVec4U64 = struct {
            pub const Input = typ_47g5jkuw;
            pub const Output = (zx).Vec(4, u64);
            pub const InputValue = typ_47g5jkuw;
            pub const OutputValue = (zx).Vec(4, u64);
        };
        pub const popCountU64x4 = struct {
            pub const Input = (zx).Vec(4, u64);
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = (zx).Vec(4, u64);
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const signedLteq16 = struct {
            pub const Input = typ_p4njautx;
            pub const Output = (zx).Vec(16, bool);
            pub const InputValue = typ_p4njautx;
            pub const OutputValue = (zx).Vec(16, bool);
        };
        pub const widenU8ToU16Vec16 = struct {
            pub const Input = (zx).Vec(16, u8);
            pub const Output = (zx).Vec(16, u16);
            pub const InputValue = (zx).Vec(16, u8);
            pub const OutputValue = (zx).Vec(16, u16);
        };
        pub const widenU8ToU16Vec8 = struct {
            pub const Input = (zx).Vec(8, u8);
            pub const Output = (zx).Vec(8, u16);
            pub const InputValue = (zx).Vec(8, u8);
            pub const OutputValue = (zx).Vec(8, u16);
        };
        pub const widenU8ToU32Vec16 = struct {
            pub const Input = (zx).Vec(16, u8);
            pub const Output = (zx).Vec(16, u32);
            pub const InputValue = (zx).Vec(16, u8);
            pub const OutputValue = (zx).Vec(16, u32);
        };
        pub const truncateU16ToU8Vec8 = struct {
            pub const Input = (zx).Vec(8, u16);
            pub const Output = (zx).Vec(8, u8);
            pub const InputValue = (zx).Vec(8, u16);
            pub const OutputValue = (zx).Vec(8, u8);
        };
        pub const truncateU32ToU8Vec4 = struct {
            pub const Input = (zx).Vec(4, u32);
            pub const Output = (zx).Vec(4, u8);
            pub const InputValue = (zx).Vec(4, u32);
            pub const OutputValue = (zx).Vec(4, u8);
        };
        pub const zipLo16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const zipHi16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const unzipEven16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const unzipOdd16 = struct {
            pub const Input = typ_ojs0gzot;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_ojs0gzot;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const tableLookup64 = struct {
            pub const Input = typ_hlkgwn8w;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_hlkgwn8w;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const tableLookup128 = struct {
            pub const Input = typ_zpn24xx4;
            pub const Output = (zx).Vec(16, u8);
            pub const InputValue = typ_zpn24xx4;
            pub const OutputValue = (zx).Vec(16, u8);
        };
        pub const loadDeinterleave3 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = typ_wjexgsmo;
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = typ_wjexgsmo;
        };
        pub const loadDeinterleave3Low8 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = typ_7fhcko7c;
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = typ_7fhcko7c;
        };
        pub const loadDeinterleave4 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = typ_aupoe6qz;
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = typ_aupoe6qz;
        };
        pub const interleave3 = struct {
            pub const Input = typ_n91w0tcs;
            pub const Output = typ_wjexgsmo;
            pub const InputValue = typ_n91w0tcs;
            pub const OutputValue = typ_wjexgsmo;
        };
        pub const interleave4 = struct {
            pub const Input = typ_zdswjo9a;
            pub const Output = typ_aupoe6qz;
            pub const InputValue = typ_zdswjo9a;
            pub const OutputValue = typ_aupoe6qz;
        };
        pub const interleave3Low8 = struct {
            pub const Input = typ_3z7knyom;
            pub const Output = typ_3vt72u04;
            pub const InputValue = typ_3z7knyom;
            pub const OutputValue = typ_3vt72u04;
        };
        pub const u64x4ToBytesLe = struct {
            pub const Input = (zx).Vec(4, u64);
            pub const Output = (zx).Vec(32, u8);
            pub const InputValue = (zx).Vec(4, u64);
            pub const OutputValue = (zx).Vec(32, u8);
        };
        pub const widenU16ToU32Vec16 = struct {
            pub const Input = (zx).Vec(16, u16);
            pub const Output = (zx).Vec(16, u32);
            pub const InputValue = (zx).Vec(16, u16);
            pub const OutputValue = (zx).Vec(16, u32);
        };
        pub const u32ToBytesLe = struct {
            pub const Input = u32;
            pub const Output = (zx).Vec(4, u8);
            pub const InputValue = u32;
            pub const OutputValue = (zx).Vec(4, u8);
        };
        pub const u64ToBytesLe = struct {
            pub const Input = u64;
            pub const Output = (zx).Vec(8, u8);
            pub const InputValue = u64;
            pub const OutputValue = (zx).Vec(8, u8);
        };
        pub const loadVec8 = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(8, u8);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(8, u8);
        };
        pub const loadVec2U64FromBytes = struct {
            pub const Input = typ_0bxbifoc;
            pub const Output = (zx).Vec(2, u64);
            pub const InputValue = typ_0bxbifoc;
            pub const OutputValue = (zx).Vec(2, u64);
        };
        pub const hasHardwareClmul = struct {
            pub const Input = void;
            pub const Output = bool;
            pub const InputValue = void;
            pub const OutputValue = bool;
        };
        pub const hasHardwareCrc32 = struct {
            pub const Input = void;
            pub const Output = bool;
            pub const InputValue = void;
            pub const OutputValue = bool;
        };
        pub const clmulLoLo = struct {
            pub const Input = typ_3rupacec;
            pub const Output = (zx).Vec(2, u64);
            pub const InputValue = typ_3rupacec;
            pub const OutputValue = (zx).Vec(2, u64);
        };
        pub const clmulHiHi = struct {
            pub const Input = typ_3rupacec;
            pub const Output = (zx).Vec(2, u64);
            pub const InputValue = typ_3rupacec;
            pub const OutputValue = (zx).Vec(2, u64);
        };
        pub const crc32Hw = struct {
            pub const Input = typ_pvcdxwdc;
            pub const Output = u32;
            pub const InputValue = typ_pvcdxwdc;
            pub const OutputValue = u32;
        };
    };
};

pub const typ_0bxbifoc = struct { []const u8, u64, };

pub const typ_c6o0s393 = struct {
    out: []const u8,
    pos: u64,
};

pub const typ_gtyeos5q = struct {
    mode: u32,
    path: []const u8,
};

pub const val_wja7jkgg = struct {
    acc: u64,
    pos: u64,
    status: u8,
};

pub const viw_pei2mcpm = struct { []const u16, (zx).Vec(8, u16), };

