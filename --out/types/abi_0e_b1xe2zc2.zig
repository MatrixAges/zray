const zxc_shard_00 = (@import("../types_ref/b_28.zig")).shard;
const zxc_shard_01 = (@import("../types_ref/b_11.zig")).shard;
const zxc_shard_02 = (@import("../types_ref/b_27.zig")).shard;
const zxc_shard_03 = (@import("../types_ref/b_30.zig")).shard;
const zxc_shard_04 = (@import("../types_ref/b_3c.zig")).shard;
const typ_16a3g5a3 = ((@import("../types_ref/b_32.zig")).shard).typ_16a3g5a3;
const typ_24u3gj53 = (zxc_shard_00).typ_24u3gj53;
const typ_298yfmhf = ((@import("../types_ref/b_1e.zig")).shard).typ_298yfmhf;
const typ_2gqefy7h = ((@import("../types_ref/b_12.zig")).shard).typ_2gqefy7h;
const typ_3meufxta = ((@import("../types_ref/b_3b.zig")).shard).typ_3meufxta;
const typ_3qfrfkue = ((@import("../types_ref/b_1a.zig")).shard).typ_3qfrfkue;
const typ_3vt72u04 = ((@import("../types_ref/b_14.zig")).shard).typ_3vt72u04;
const typ_7fhcko7c = (zxc_shard_01).typ_7fhcko7c;
const typ_aupoe6qz = (zxc_shard_01).typ_aupoe6qz;
const typ_ew27ngz3 = (zxc_shard_02).typ_ew27ngz3;
const typ_f0bnkbq6 = (zxc_shard_00).typ_f0bnkbq6;
const typ_h0wbowdq = ((@import("../types_ref/b_0c.zig")).shard).typ_h0wbowdq;
const typ_h4dvf8be = ((@import("../types_ref/b_07.zig")).shard).typ_h4dvf8be;
const typ_h61elymz = ((@import("../types_ref/b_26.zig")).shard).typ_h61elymz;
const typ_pnhwlz85 = (zxc_shard_00).typ_pnhwlz85;
const typ_sodhbn34 = (zxc_shard_03).typ_sodhbn34;
const typ_ucoffxms = ((@import("../types_ref/b_3f.zig")).shard).typ_ucoffxms;
const typ_w057op17 = ((@import("../types_ref/b_13.zig")).shard).typ_w057op17;
const typ_wjexgsmo = (zxc_shard_03).typ_wjexgsmo;
const typ_ys2gd2bw = (zxc_shard_04).typ_ys2gd2bw;
const typ_zpqb8wq6 = (zxc_shard_04).typ_zpqb8wq6;
const val_6dajpqii = (zxc_shard_02).val_6dajpqii;
const val_iukvpgyf = ((@import("../types_ref/b_2d.zig")).shard).val_iukvpgyf;

pub const layouts = struct {
    pub const @"std:sys/process" = struct {
        pub const TerminationKind = typ_298yfmhf;
        pub const EnvironmentEntry = typ_3meufxta;
        pub const Options = typ_2gqefy7h;
        pub const ByteArguments = typ_f0bnkbq6;
        pub const InputOptions = typ_3qfrfkue;
        pub const Result = typ_h4dvf8be;
        pub const BatchFailure = typ_ys2gd2bw;
        pub const SysProcess = typ_16a3g5a3;
    };
    pub const @"std:sys/context" = struct {
        pub const Header = typ_pnhwlz85;
        pub const SysRequest = typ_24u3gj53;
        pub const SysSignal = typ_ucoffxms;
        pub const SysDeadline = typ_h61elymz;
    };
    pub const @"std:sys/io" = struct {
        pub const Kind = typ_h0wbowdq;
        pub const Stat = typ_ew27ngz3;
        pub const TimestampNs = typ_w057op17;
        pub const DirectoryEntry = typ_sodhbn34;
        pub const SysIo = typ_zpqb8wq6;
    };
    pub const @"std:simd" = struct {
        pub const Vec16x3 = typ_wjexgsmo;
        pub const Vec8x3 = typ_7fhcko7c;
        pub const Vec16x4 = typ_aupoe6qz;
        pub const Vec24 = typ_3vt72u04;
    };
};

pub const typ_rw7o4v7d = struct {
    acc: u64,
    pos: u64,
    valid: bool,
};

pub const viw_6dajpqii = val_6dajpqii;
pub const viw_iukvpgyf = val_iukvpgyf;

