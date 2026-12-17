#include "simdutf.h"
#include "rapidhash.h"
#include "fast_float/fast_float.h"
#include "dragonbox/dragonbox_to_chars.h"

#define STRINGZILLA_HEADER_ONLY 1
#include "stringzilla/stringzilla.h"
#if defined(__aarch64__) || defined(_M_ARM64)
#include "stringzilla/find/neon.h"
#elif defined(__x86_64__) || defined(_M_X64)
#include "stringzilla/find/haswell.h"
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>

namespace fs = std::filesystem;

static volatile uint64_t g_sink_u64 = 0;

template <typename T>
static inline T black_box(T v) {
  asm volatile("" : "+r"(v) : : "memory");
  return v;
}

template <typename T>
static inline void do_not_optimize(T const& val) {
  asm volatile("" : : "r,m"(val) : "memory");
}

struct BenchResult {
  double median_gbps;
  double best_gbps;
  double median_us;
  size_t iters;
  uint64_t checksum;
};

template <typename Fn>
static BenchResult run_bench(size_t bytes, Fn&& fn) {
  for (int i = 0; i < 8; ++i) {
    g_sink_u64 ^= fn();
  }
  const int rounds = 15;
  std::vector<double> durations_ns;
  durations_ns.reserve(rounds);

  auto t0 = std::chrono::steady_clock::now();
  uint64_t last_sum = fn();
  do_not_optimize(last_sum);
  auto t1 = std::chrono::steady_clock::now();
  g_sink_u64 ^= last_sum;
  double single_ns = std::chrono::duration<double, std::nano>(t1 - t0).count();
  if (single_ns < 500.0) single_ns = 500.0;

  size_t iters = static_cast<size_t>(20'000'000.0 / single_ns);
  if (iters < 5) iters = 5;
  if (iters > 50000) iters = 50000;

  for (int r = 0; r < rounds; ++r) {
    auto s = std::chrono::steady_clock::now();
    uint64_t acc = 0;
    for (size_t i = 0; i < iters; ++i) {
      uint64_t res = fn();
      do_not_optimize(res);
      acc ^= res;
    }
    auto e = std::chrono::steady_clock::now();
    g_sink_u64 ^= acc;
    last_sum = acc;
    double ns = std::chrono::duration<double, std::nano>(e - s).count();
    durations_ns.push_back(ns / static_cast<double>(iters));
  }
  std::sort(durations_ns.begin(), durations_ns.end());
  double med_ns = durations_ns[rounds / 2];
  double best_ns = durations_ns[0];
  return {
    static_cast<double>(bytes) / med_ns,
    static_cast<double>(bytes) / best_ns,
    med_ns / 1000.0,
    iters,
    last_sum,
  };
}

static void print_row(const std::string& cat, const std::string& name, size_t bytes, const BenchResult& r, const std::string& note = "") {
  std::cout << std::left << std::setw(14) << cat
            << std::setw(30) << name
            << std::right << std::setw(10) << bytes << " B  "
            << std::fixed << std::setprecision(3)
            << "med=" << std::setw(7) << r.median_gbps << " GB/s  "
            << "best=" << std::setw(7) << r.best_gbps << " GB/s  "
            << "(" << std::setprecision(2) << std::setw(8) << r.median_us << " us)"
            << (note.empty() ? "" : "  " + note) << std::endl;
}

static std::string to_hex(const uint8_t* p, size_t n) {
  static const char* kHex = "0123456789abcdef";
  std::string out;
  out.reserve(n * 2);
  for (size_t i = 0; i < n; ++i) {
    out.push_back(kHex[p[i] >> 4]);
    out.push_back(kHex[p[i] & 0x0f]);
  }
  return out;
}

static uint64_t splitmix64(uint64_t& state) {
  uint64_t z = (state += 0x9e3779b97f4a7c15ULL);
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
  return z ^ (z >> 31);
}

static std::string read_file(const fs::path& p) {
  std::ifstream ifs(p, std::ios::binary);
  if (!ifs) throw std::runtime_error("cannot open " + p.string());
  return std::string((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
}

static uint64_t fnv1a_bytes(const void* data, size_t n) {
  const uint8_t* p = reinterpret_cast<const uint8_t*>(data);
  uint64_t h = 14695981039346656037ULL;
  for (size_t i = 0; i < n; ++i) {
    h ^= p[i];
    h *= 1099511628211ULL;
  }
  return h;
}

static int cmd_oracle(const fs::path& out_dir) {
  fs::create_directories(out_dir);

  // 1. rapidhash_oracle.txt
  {
    std::ofstream os(out_dir / "rapidhash_oracle.txt");
    std::vector<size_t> lens;
    for (size_t l = 0; l <= 260; ++l) lens.push_back(l);
    for (size_t l : {511, 512, 513, 1023, 1024, 1025, 4096, 16384, 65536}) lens.push_back(l);

    std::vector<uint8_t> buf(65536);
    uint64_t rng = 0x202612170330ULL;
    for (size_t i = 0; i < buf.size(); ++i) {
      if ((i & 7) == 0) {
        uint64_t v = splitmix64(rng);
        std::memcpy(buf.data() + i, &v, 8);
      }
    }
    for (size_t l : lens) {
      uint64_t h0 = rapidhash(buf.data(), l);
      uint64_t h1 = rapidhash_withSeed(buf.data(), l, 0x123456789abcdef0ULL);
      uint64_t m0 = rapidhashMicro(buf.data(), l);
      uint64_t n0 = rapidhashNano(buf.data(), l);
      os << l << " " << std::hex
         << h0 << " " << h1 << " " << m0 << " " << n0 << std::dec << "\n";
    }
  }

  // 2. dragonbox_oracle.txt (f64 and f32 finite numbers)
  {
    std::ofstream os(out_dir / "dragonbox_oracle.txt");
    std::vector<uint64_t> f64_bits = {
      0x0000000000000000ULL, 0x8000000000000000ULL,
      0x0000000000000001ULL, 0x8000000000000001ULL,
      0x000fffffffffffffULL, 0x0010000000000000ULL,
      0x3ff0000000000000ULL, 0xbff0000000000000ULL,
      0x3fd5555555555555ULL, 0x400921fb54442d18ULL,
      0x4024000000000000ULL, 0x412e848000000000ULL,
      0x444b1ae4d6e2ef50ULL, 0x4480000000000000ULL,
      0x7fefffffffffffffULL, 0xffefffffffffffffULL,
      0x3ddb7cdfd9d7bdbbULL, 0x4341c37937e08000ULL,
      0x4000000000000001ULL, 0x3fffffffffffffffULL,
    };
    uint64_t rng = 0xdeadbeefcafe1234ULL;
    for (int i = 0; i < 4000; ++i) {
      uint64_t b = splitmix64(rng);
      if ((b & 0x7ff0000000000000ULL) == 0x7ff0000000000000ULL) {
        b ^= 0x0010000000000000ULL;
      }
      f64_bits.push_back(b);
    }
    // Powers of 10 and close neighbors
    for (int exp = -320; exp <= 308; exp += 7) {
      double d = std::pow(10.0, exp);
      if (std::isfinite(d)) {
        uint64_t bits;
        std::memcpy(&bits, &d, 8);
        f64_bits.push_back(bits);
        f64_bits.push_back(bits ^ 1);
      }
    }
    char buf[64];
    for (uint64_t bits : f64_bits) {
      double val;
      std::memcpy(&val, &bits, 8);
      if (!std::isfinite(val)) continue;
      char* end = jkj::dragonbox::to_chars(val, buf);
      os << "64 " << std::hex << std::setw(16) << std::setfill('0') << bits << std::dec
         << " " << std::string(buf, end) << "\n";
    }

    std::vector<uint32_t> f32_bits = {
      0x00000000U, 0x80000000U, 0x00000001U, 0x007fffffU, 0x00800000U,
      0x3f800000U, 0xbf800000U, 0x40490fdbU, 0x7f7fffffU, 0xff7fffffU,
      0x4b18967fU, 0x4b189680U, 0x3eaaaaabU,
    };
    for (int i = 0; i < 2000; ++i) {
      uint32_t b = static_cast<uint32_t>(splitmix64(rng));
      if ((b & 0x7f800000U) == 0x7f800000U) b ^= 0x00800000U;
      f32_bits.push_back(b);
    }
    for (uint32_t bits : f32_bits) {
      float val;
      std::memcpy(&val, &bits, 4);
      if (!std::isfinite(val)) continue;
      char* end = jkj::dragonbox::to_chars(val, buf);
      os << "32 " << std::hex << std::setw(8) << std::setfill('0') << bits << std::dec
         << " " << std::string(buf, end) << "\n";
    }
  }

  // 3. fast_float_oracle.txt
  {
    std::ofstream os(out_dir / "fast_float_oracle.txt");
    std::vector<std::string> inputs = {
      "0", "-0", "0.0", "-0.0", "1", "-1", "3.141592653589793",
      "1e-323", "2.4703282292062327e-324", "4.9406564584124654e-324",
      "2.225073858507201e-308", "2.2250738585072014e-308",
      "1.7976931348623157e308", "1.7976931348623159e308", "1e400", "-1e400",
      "1e-400", "9007199254740992", "9007199254740993", "9007199254740994",
      "72057594037927935", "18014398509481984.0", "18446744073709551616",
      "0.00000000000000000001", "123456789012345678901234567890.12345e-20",
      ".5", "1.", "", "-", "+", "abc", "1e", "1.2.3",
    };
    uint64_t rng = 0x987654321abcdef1ULL;
    char fbuf[64];
    for (int i = 0; i < 4000; ++i) {
      uint64_t b = splitmix64(rng);
      if ((b & 0x7ff0000000000000ULL) == 0x7ff0000000000000ULL) {
        b ^= 0x0010000000000000ULL;
      }
      double v;
      std::memcpy(&v, &b, 8);
      char* end = jkj::dragonbox::to_chars(v, fbuf);
      inputs.emplace_back(fbuf, end);
    }
    for (int i = 0; i < 1000; ++i) {
      uint64_t m = splitmix64(rng) % 100000000000000000ULL;
      int e = static_cast<int>(splitmix64(rng) % 620) - 310;
      std::ostringstream ss;
      if ((rng & 1) != 0) ss << '-';
      ss << m << "e" << e;
      inputs.push_back(ss.str());
    }
    for (const auto& s : inputs) {
      double d = 0.0;
      auto r64 = fast_float::from_chars(s.data(), s.data() + s.size(), d);
      bool ok64 = (r64.ec == std::errc() && r64.ptr == s.data() + s.size());
      uint64_t b64 = 0;
      if (ok64) std::memcpy(&b64, &d, 8);

      float f = 0.0f;
      auto r32 = fast_float::from_chars(s.data(), s.data() + s.size(), f);
      bool ok32 = (r32.ec == std::errc() && r32.ptr == s.data() + s.size());
      uint32_t b32 = 0;
      if (ok32) std::memcpy(&b32, &f, 4);

      os << (ok64 ? 1 : 0) << " " << std::hex << std::setw(16) << std::setfill('0') << b64
         << " " << (ok32 ? 1 : 0) << " " << std::setw(8) << b32 << std::dec
         << " " << s << "\n";
    }
  }

  // 4. simdutf_oracle.txt
  {
    std::ofstream os(out_dir / "simdutf_oracle.txt");
    std::vector<std::string> utf8_cases = {
      "",
      "hello world 0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ",
      "The quick brown fox jumps over the lazy dog multiple times across cache lines to exercise NEON and AVX2 loops cleanly.",
      reinterpret_cast<const char*>(u8"你好，世界！这是一个包含中文、日本語、한국어与Emoji 😀🚀🦀✨ 的多字节边界测试用例。"),
      reinterpret_cast<const char*>(u8"Ελληνικά + Кириллица + العربية + עברית + 𝄞𐍈"),
      std::string("\xef\xbb\xbf{\"bom\":true}", 15),
      // Invalid cases:
      std::string("\x80", 1),
      std::string("\xc0\x80", 2), // overlong 2-byte
      std::string("\xe0\x80\x80", 3), // overlong 3-byte
      std::string("\xf0\x80\x80\x80", 4), // overlong 4-byte
      std::string("\xed\xa0\x80", 3), // UTF-16 surrogate in UTF-8
      std::string("\xf4\x90\x80\x80", 4), // > 0x10FFFF
      std::string("\xe2\x82", 2), // truncated 3-byte
      std::string("abc\xff" "def", 7),
    };
    // Deterministic mixed multi-chunk valid string (length 197)
    std::string mixed;
    for (int i = 0; i < 20; ++i) {
      mixed += "ascii_" + std::to_string(i) + "_";
      mixed += reinterpret_cast<const char*>(u8"字");
      mixed += reinterpret_cast<const char*>(u8"🦀");
    }
    utf8_cases.push_back(mixed);

    for (const auto& s : utf8_cases) {
      bool valid = simdutf::validate_utf8(s.data(), s.size());
      bool ascii = simdutf::validate_ascii(s.data(), s.size());
      size_t count = valid ? simdutf::count_utf8(s.data(), s.size()) : 0;
      size_t u16_len = valid ? simdutf::utf16_length_from_utf8(s.data(), s.size()) : 0;
      uint64_t u16_hash = 0;
      uint64_t u32_hash = 0;
      if (valid) {
        std::vector<char16_t> u16(u16_len + 1);
        size_t w16 = simdutf::convert_utf8_to_utf16le(s.data(), s.size(), u16.data());
        u16_hash = fnv1a_bytes(u16.data(), w16 * 2);

        std::vector<char32_t> u32(count + 1);
        size_t w32 = simdutf::convert_utf8_to_utf32(s.data(), s.size(), u32.data());
        u32_hash = fnv1a_bytes(u32.data(), w32 * 4);
      }
      size_t b64_len = simdutf::base64_length_from_binary(s.size(), simdutf::base64_default);
      std::string b64(b64_len, '\0');
      simdutf::binary_to_base64(s.data(), s.size(), b64.data(), simdutf::base64_default);

      os << to_hex(reinterpret_cast<const uint8_t*>(s.data()), s.size())
         << " " << (ascii ? 1 : 0)
         << " " << (valid ? 1 : 0)
         << " " << count
         << " " << u16_len
         << " " << std::hex << u16_hash << " " << u32_hash << std::dec
         << " " << (b64.empty() ? "-" : b64) << "\n";
    }
  }

  std::cout << "Generated batch1 oracles in " << out_dir << "\n";
  return 0;
}

static int cmd_bench(const fs::path& examples_dir) {
  std::string tw = read_file(examples_dir / "twitter.json");
  std::string can = read_file(examples_dir / "canada.json");
  std::string gsoc = read_file(examples_dir / "gsoc-2018.json");

  // Build CJK / emoji 1 MB UTF-8 buffer
  std::string cjk;
  cjk.reserve(1024 * 1024 + 256);
  const char* chunk_u8 = reinterpret_cast<const char*>(u8"编译原理与数据流优化_Compiler_🚀_1234567890_αβγδ_日本語テスト\n");
  while (cjk.size() < 1024 * 1024) cjk += chunk_u8;

  std::cout << "--- C++ Upstream: simdutf & Base64 ---\n";
  print_row("simdutf", "validate_ascii_canada", can.size(), run_bench(can.size(), [&]() -> uint64_t {
    return simdutf::validate_ascii(can.data(), can.size()) ? 1 : 0;
  }));
  print_row("simdutf", "validate_utf8_canada", can.size(), run_bench(can.size(), [&]() -> uint64_t {
    return simdutf::validate_utf8(can.data(), can.size()) ? 1 : 0;
  }));
  print_row("simdutf", "validate_utf8_twitter", tw.size(), run_bench(tw.size(), [&]() -> uint64_t {
    return simdutf::validate_utf8(tw.data(), tw.size()) ? 1 : 0;
  }));
  print_row("simdutf", "validate_utf8_cjk_1mb", cjk.size(), run_bench(cjk.size(), [&]() -> uint64_t {
    return simdutf::validate_utf8(cjk.data(), cjk.size()) ? 1 : 0;
  }));
  print_row("simdutf", "count_utf8_twitter", tw.size(), run_bench(tw.size(), [&]() -> uint64_t {
    return simdutf::count_utf8(tw.data(), tw.size());
  }));
  print_row("simdutf", "count_utf16_twitter", tw.size(), run_bench(tw.size(), [&]() -> uint64_t {
    return simdutf::utf16_length_from_utf8(tw.data(), tw.size());
  }));

  {
    std::vector<char16_t> out_can(can.size() + 16);
    print_row("simdutf", "utf8_to_utf16_canada", can.size(), run_bench(can.size(), [&]() -> uint64_t {
      return simdutf::convert_utf8_to_utf16le(can.data(), can.size(), out_can.data());
    }));
    std::vector<char16_t> out_cjk(cjk.size() + 16);
    size_t w16 = simdutf::convert_utf8_to_utf16le(cjk.data(), cjk.size(), out_cjk.data());
    print_row("simdutf", "utf8_to_utf16_cjk", cjk.size(), run_bench(cjk.size(), [&]() -> uint64_t {
      return simdutf::convert_utf8_to_utf16le(cjk.data(), cjk.size(), out_cjk.data());
    }));
    std::vector<char> back_cjk(w16 * 3 + 16);
    print_row("simdutf", "utf16_to_utf8_cjk", w16 * 2, run_bench(w16 * 2, [&]() -> uint64_t {
      return simdutf::convert_utf16le_to_utf8(out_cjk.data(), w16, back_cjk.data());
    }));
    std::vector<char32_t> out32(can.size() + 16);
    print_row("simdutf", "utf8_to_utf32_canada", can.size(), run_bench(can.size(), [&]() -> uint64_t {
      return simdutf::convert_utf8_to_utf32(can.data(), can.size(), out32.data());
    }));
  }

  {
    std::vector<uint8_t> bin(1024 * 1024);
    uint64_t rng = 0x1122334455667788ULL;
    for (size_t i = 0; i < bin.size(); i += 8) {
      uint64_t v = splitmix64(rng);
      std::memcpy(bin.data() + i, &v, 8);
    }
    size_t enc_len = simdutf::base64_length_from_binary(bin.size());
    std::string b64(enc_len, '\0');
    print_row("base64", "encode_1mb", bin.size(), run_bench(bin.size(), [&]() -> uint64_t {
      return simdutf::binary_to_base64(reinterpret_cast<const char*>(bin.data()), bin.size(), b64.data());
    }));
    std::vector<char> dec(bin.size() + 64);
    print_row("base64", "decode_1mb", b64.size(), run_bench(b64.size(), [&]() -> uint64_t {
      auto r = simdutf::base64_to_binary(b64.data(), b64.size(), dec.data());
      return r.count;
    }));
  }

  std::cout << "\n--- C++ Upstream: StringZilla ---\n";
  {
    sz_capability_t caps = 0;
    sz_capabilities_enabled_cpu(&caps);
    (void)caps;

    auto sz_byte = [&](const char* h, size_t len, char c) -> sz_cptr_t {
#if defined(__aarch64__) || defined(_M_ARM64)
      return sz_find_byte_neon_(h, len, &c);
#elif defined(__x86_64__) || defined(_M_X64)
      return sz_find_byte_haswell_(h, len, &c);
#else
      return sz_find_byte_serial_(h, len, &c);
#endif
    };
    auto sz_sub = [&](const char* h, size_t len, const char* n, size_t nl) -> sz_cptr_t {
#if defined(__aarch64__) || defined(_M_ARM64)
      return sz_find_neon_(h, len, n, nl);
#elif defined(__x86_64__) || defined(_M_X64)
      return sz_find_haswell_(h, len, n, nl);
#else
      return sz_find_serial_(h, len, n, nl);
#endif
    };
    auto sz_bset = [&](const char* h, size_t len, const sz_byteset_t* set) -> sz_cptr_t {
#if defined(__aarch64__) || defined(_M_ARM64)
      return sz_find_byteset_neon_(h, len, set);
#elif defined(__x86_64__) || defined(_M_X64)
      return sz_find_byteset_haswell_(h, len, set);
#else
      return sz_find_byteset_serial_(h, len, set);
#endif
    };

    print_row("stringzilla", "count_newlines_gsoc", gsoc.size(), run_bench(gsoc.size(), [&]() -> uint64_t {
      size_t count = 0;
      const char* p = gsoc.data();
      size_t rem = gsoc.size();
      while (rem > 0) {
        const char* hit = sz_byte(p, rem, '\n');
        if (!hit) break;
        count++;
        size_t adv = static_cast<size_t>(hit - p) + 1;
        p += adv;
        rem -= adv;
      }
      return count;
    }));
    const char* miss_needle = "\x01\x02zxc_never_exists";
    print_row("stringzilla", "find_substr_gsoc_miss", gsoc.size(), run_bench(gsoc.size(), [&]() -> uint64_t {
      const char* hit = sz_sub(gsoc.data(), gsoc.size(), miss_needle, 18);
      return hit ? static_cast<uint64_t>(hit - gsoc.data()) : 0;
    }));
    const char* hit_needle = "\"is_translator\"";
    print_row("stringzilla", "find_substr_twitter_all", tw.size(), run_bench(tw.size(), [&]() -> uint64_t {
      size_t count = 0;
      const char* p = black_box(tw.data());
      size_t rem = tw.size();
      while (rem >= 15) {
        const char* hit = sz_sub(p, rem, hit_needle, 15);
        if (!hit) break;
        count++;
        size_t adv = static_cast<size_t>(hit - p) + 15;
        p += adv;
        rem -= adv;
      }
      return count;
    }));
    sz_byteset_t set;
    sz_byteset_init(&set);
    for (uint8_t c : {'{', '}', '[', ']', ':', ','}) sz_byteset_add(&set, static_cast<char>(c));
    print_row("stringzilla", "find_byteset_twitter", tw.size(), run_bench(tw.size(), [&]() -> uint64_t {
      size_t count = 0;
      const char* p = tw.data();
      size_t rem = tw.size();
      while (rem > 0) {
        const char* hit = sz_bset(p, rem, &set);
        if (!hit) break;
        count++;
        size_t adv = static_cast<size_t>(hit - p) + 1;
        p += adv;
        rem -= adv;
      }
      return count;
    }));
  }

  std::cout << "\n--- C++ Upstream: rapidhash ---\n";
  {
    std::vector<uint8_t> buf(1024 * 1024);
    uint64_t rng = 0xabcdef0123456789ULL;
    for (size_t i = 0; i < buf.size(); i += 8) {
      uint64_t v = splitmix64(rng);
      std::memcpy(buf.data() + i, &v, 8);
    }
    for (size_t klen : {size_t(8), size_t(16), size_t(32)}) {
      const size_t total = 65536;
      size_t count = total / klen;
      print_row("rapidhash", "short_" + std::to_string(klen) + "B", total, run_bench(total, [&]() -> uint64_t {
        const uint8_t* ptr = black_box(buf.data());
        uint64_t acc = 0;
        for (size_t i = 0; i < count; ++i) {
          uint64_t h = rapidhash(ptr + i * klen, klen);
          do_not_optimize(h);
          acc ^= h;
        }
        return acc;
      }));
    }
    print_row("rapidhash", "bulk_64kb", 65536, run_bench(65536, [&]() -> uint64_t {
      const uint8_t* ptr = black_box(buf.data());
      return rapidhash(ptr, 65536);
    }));
    print_row("rapidhash", "bulk_1mb", buf.size(), run_bench(buf.size(), [&]() -> uint64_t {
      const uint8_t* ptr = black_box(buf.data());
      return rapidhash(ptr, buf.size());
    }));
  }

  std::cout << "\n--- C++ Upstream: fast_float & dragonbox ---\n";
  {
    // Extract numeric float tokens from canada.json for realistic distribution
    std::vector<std::string> toks;
    size_t tok_bytes = 0;
    size_t pos = 0;
    while (pos < can.size()) {
      char c = can[pos];
      if (c == '-' || (c >= '0' && c <= '9')) {
        size_t s = pos;
        while (pos < can.size()) {
          char ch = can[pos];
          if ((ch >= '0' && ch <= '9') || ch == '-' || ch == '+' || ch == '.' || ch == 'e' || ch == 'E') {
            pos++;
          } else break;
        }
        toks.emplace_back(can.data() + s, pos - s);
        tok_bytes += (pos - s);
      } else {
        pos++;
      }
    }
    std::vector<double> floats;
    floats.reserve(toks.size());
    for (const auto& t : toks) {
      double v = 0;
      fast_float::from_chars(t.data(), t.data() + t.size(), v);
      floats.push_back(v);
    }
    print_row("fast_float", "parse_canada_floats", tok_bytes, run_bench(tok_bytes, [&]() -> uint64_t {
      uint64_t acc = 0;
      for (const auto& t : toks) {
        double v = 0;
        fast_float::from_chars(t.data(), t.data() + t.size(), v);
        uint64_t b = 0;
        std::memcpy(&b, &v, 8);
        acc ^= b;
      }
      return acc;
    }), "n=" + std::to_string(toks.size()));

    char out_buf[64];
    print_row("dragonbox", "format_canada_floats", tok_bytes, run_bench(tok_bytes, [&]() -> uint64_t {
      uint64_t total_len = 0;
      for (double v : floats) {
        char* end = jkj::dragonbox::to_chars_n(v, out_buf);
        total_len += static_cast<uint64_t>(end - out_buf);
      }
      return total_len;
    }), "n=" + std::to_string(floats.size()));
  }

  return 0;
}

int main(int argc, char** argv) {
  if (argc >= 3 && std::string(argv[1]) == "--oracle") {
    return cmd_oracle(argv[2]);
  }
  if (argc >= 3 && std::string(argv[1]) == "--bench") {
    return cmd_bench(argv[2]);
  }
  std::cerr << "Usage: cpp_bench --oracle <out_dir> | --bench <jsonexamples_dir>\n";
  return 1;
}
