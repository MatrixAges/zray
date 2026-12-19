#define PCRE2_CODE_UNIT_WIDTH 8
#include <pcre2.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>

namespace fs = std::filesystem;

static volatile uint64_t g_sink_u64 = 0;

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
static BenchResult run_bench(size_t bytes, Fn&& fn, size_t min_iters = 5) {
  auto w0 = std::chrono::steady_clock::now();
  uint64_t first_warm = fn();
  do_not_optimize(first_warm);
  auto w1 = std::chrono::steady_clock::now();
  g_sink_u64 ^= first_warm;

  double first_ns = std::chrono::duration<double, std::nano>(w1 - w0).count();
  int warm_extra = (first_ns >= 5'000'000.0) ? 1 : 7;
  for (int i = 0; i < warm_extra; ++i) {
    uint64_t wv = fn();
    do_not_optimize(wv);
    g_sink_u64 ^= wv;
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
  if (single_ns >= 5'000'000.0) {
    iters = 1;
  } else {
    if (iters < min_iters) iters = min_iters;
    if (iters > 50000) iters = 50000;
  }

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

static uint64_t splitmix64(uint64_t& state) {
  uint64_t z = (state += 0x9e3779b97f4a7c15ULL);
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
  return z ^ (z >> 31);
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

static void append_2digits(std::string& out, uint64_t v) {
  out.push_back(static_cast<char>('0' + (v / 10) % 10));
  out.push_back(static_cast<char>('0' + (v % 10)));
}

static void append_u64(std::string& out, uint64_t v) {
  char buf[24];
  int len = 0;
  do {
    buf[len++] = static_cast<char>('0' + (v % 10));
    v /= 10;
  } while (v != 0);
  for (int i = len - 1; i >= 0; --i) {
    out.push_back(buf[i]);
  }
}

static void append_ts(std::string& out, uint64_t v1) {
  out.append("2026-");
  append_2digits(out, 1 + (v1 % 12));
  out.push_back('-');
  append_2digits(out, 1 + ((v1 >> 8) % 28));
  out.push_back(' ');
  append_2digits(out, (v1 >> 16) % 24);
  out.push_back(':');
  append_2digits(out, (v1 >> 24) % 60);
  out.push_back(':');
  append_2digits(out, (v1 >> 32) % 60);
}

static void append_ip(std::string& out, uint64_t sel, uint64_t v3) {
  static constexpr const char* kPrefixes[3] = {"10.0.", "192.168.", "172.16."};
  out.append(kPrefixes[sel % 3]);
  append_u64(out, v3 % 256);
  out.push_back('.');
  append_u64(out, (v3 >> 8) % 256);
}

// Deterministic 1 MiB log corpus generator (must match zsimd/bench/main.zig byte-for-byte).
static std::string generateLogCorpus(size_t target_bytes) {
  static constexpr const char* kNormalLevels[3] = {"INFO", "DEBUG", "WARN"};
  static constexpr const char* kAlertLevels[8] = {
      "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW"};
  static constexpr const char* kHttpTargets[4] = {
      "GET /api/v1/users/", "POST /auth/token/", "PUT /items/item_", "DELETE /cache/key_"};
  static constexpr const char* kHttpTails[4] = {
      " HTTP/1.1 200 ok_cached",
      " HTTP/1.0 201 token_issued",
      " HTTP/1.1 204 updated_ok",
      " HTTP/1.1 200 key_evicted"};

  std::string out;
  out.reserve(target_bytes + 256);
  uint64_t rng = 0x51a7c0de20260011ULL;

  while (out.size() < target_bytes) {
    uint64_t r = splitmix64(rng) % 100;
    uint64_t v1 = splitmix64(rng);
    uint64_t v2 = splitmix64(rng);
    uint64_t v3 = splitmix64(rng);

    if (r < 55) {
      out.append("trace worker=pool_alpha shard=");
      append_u64(out, v1 % 64);
      out.append(" seq=");
      append_u64(out, v2 % 100000);
      out.append(" bytes=");
      append_u64(out, 256 + (v3 % 4096));
      out.append(" status=ok latency_us=");
      append_u64(out, 10 + (v1 % 900));
      out.append(" msg=heartbeat_checkpoint_ok\n");
    } else if (r < 70) {
      append_ts(out, v1);
      out.append(" [");
      out.append(kNormalLevels[v2 % 3]);
      out.append("] client=");
      append_ip(out, v2 >> 8, v3);
      out.append(" msg=packet_dispatched_to_upstream_node\n");
    } else if (r < 75) {
      append_ts(out, v1);
      out.append(" [");
      out.append(kAlertLevels[v2 % 8]);
      out.append("] service=core_router code=500 reason=upstream_node_check_failed\n");
    } else if (r < 77) {
      append_ts(out, v1);
      out.append(" [WARN] ");
      out.append(kHttpTargets[v2 % 4]);
      append_u64(out, v3 % 1000);
      out.append(" HTTP/1.1 503 upstream_unavailable_retry\n");
    } else if (r < 85) {
      append_ts(out, v1);
      out.append(" [INFO] ");
      out.append(kHttpTargets[v2 % 4]);
      append_u64(out, v3 % 1000);
      out.append(kHttpTails[v2 % 4]);
      out.push_back('\n');
    } else if (r < 92) {
      append_ts(out, v1);
      out.append(" [INFO] actor=");
      switch (v2 % 4) {
        case 0:
          out.append("alice_");
          append_u64(out, v3 % 100);
          out.append("@corp-mail.example.com");
          break;
        case 1:
          out.append("dev+ops");
          append_u64(out, v3 % 50);
          out.append("@matrix.org");
          break;
        case 2:
          out.append("bob.smith");
          append_u64(out, v3 % 90);
          out.append("@eng-team.internal.net");
          break;
        default:
          out.append("svc.alerts-");
          append_u64(out, v3 % 30);
          out.append("@telemetry.zray.io");
          break;
      }
      out.append(" action=profile_sync ip=");
      append_ip(out, v2 >> 8, v3);
      out.append(" verified=true\n");
    } else {
      out.append("sql_exec shard=");
      append_u64(out, v3 % 16);
      out.append(" query=\"");
      switch (v2 % 4) {
        case 0:
          out.append("SELECT user_name FROM accounts WHERE id = ");
          append_u64(out, v1 % 1000);
          out.push_back(';');
          break;
        case 1:
          out.append("insert into audit_log values (");
          append_u64(out, v1 % 1000);
          out.append(");");
          break;
        case 2:
          out.append("UPDATE session_state SET ok = 1 WHERE uid = ");
          append_u64(out, v1 % 1000);
          out.push_back(';');
          break;
        default:
          out.append("delete from stale_cache where ttl < ");
          append_u64(out, v1 % 1000);
          out.push_back(';');
          break;
      }
      out.append("\"\n");
    }
  }

  if (out.size() > target_bytes) {
    out.resize(target_bytes);
  }
  if (!out.empty()) {
    out.back() = '\n';
  }
  return out;
}

static std::string read_file(const fs::path& p) {
  std::ifstream ifs(p, std::ios::binary);
  if (!ifs) throw std::runtime_error("cannot open " + p.string());
  return std::string((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
}

static fs::path resolve_canada_path(const std::string& explicit_path) {
  if (!explicit_path.empty()) {
    return fs::path(explicit_path);
  }
  static constexpr const char* kCandidates[] = {
      "tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
      "skills/simd-toolchain-benchmark/data/canada.json",
      "../../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
      "../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
  };
  for (const char* cand : kCandidates) {
    if (fs::exists(cand)) return fs::path(cand);
  }
  return {};
}

struct CompiledPcre2 {
  pcre2_code* re = nullptr;
  pcre2_match_data* md = nullptr;
  pcre2_jit_stack* jstack = nullptr;
  pcre2_match_context* mctx = nullptr;
  bool jit_enabled = false;

  CompiledPcre2(const char* pattern, bool enable_jit, uint32_t match_limit = 0) {
    int errcode = 0;
    PCRE2_SIZE erroffset = 0;
    re = pcre2_compile(reinterpret_cast<PCRE2_SPTR>(pattern), PCRE2_ZERO_TERMINATED, 0, &errcode, &erroffset, nullptr);
    if (!re) {
      PCRE2_UCHAR msg[256];
      pcre2_get_error_message(errcode, msg, sizeof(msg));
      std::ostringstream oss;
      oss << "pcre2_compile failed at " << erroffset << ": " << reinterpret_cast<const char*>(msg);
      throw std::runtime_error(oss.str());
    }
    if (enable_jit) {
      if (pcre2_jit_compile(re, PCRE2_JIT_COMPLETE) == 0) {
        jit_enabled = true;
      }
    }
    md = pcre2_match_data_create_from_pattern(re, nullptr);
    mctx = pcre2_match_context_create(nullptr);
    if (jit_enabled) {
      jstack = pcre2_jit_stack_create(32 * 1024, 512 * 1024, nullptr);
      pcre2_jit_stack_assign(mctx, nullptr, jstack);
    }
    if (match_limit > 0) {
      pcre2_set_match_limit(mctx, match_limit);
    }
  }

  ~CompiledPcre2() {
    if (mctx) pcre2_match_context_free(mctx);
    if (jstack) pcre2_jit_stack_free(jstack);
    if (md) pcre2_match_data_free(md);
    if (re) pcre2_code_free(re);
  }

  CompiledPcre2(const CompiledPcre2&) = delete;
  CompiledPcre2& operator=(const CompiledPcre2&) = delete;

  struct ScanSummary {
    uint64_t matches;
    uint64_t checksum;
    int last_rc;
  };

  ScanSummary scan_all(std::string_view subject) const {
    PCRE2_SPTR subj_ptr = reinterpret_cast<PCRE2_SPTR>(subject.data());
    PCRE2_SIZE subj_len = subject.size();
    PCRE2_SIZE* ovector = pcre2_get_ovector_pointer(md);
    PCRE2_SIZE offset = 0;
    uint64_t count = 0;
    uint64_t hash = 0;
    int last_rc = PCRE2_ERROR_NOMATCH;

    while (offset <= subj_len) {
      int rc = jit_enabled
                   ? pcre2_jit_match(re, subj_ptr, subj_len, offset, 0, md, mctx)
                   : pcre2_match(re, subj_ptr, subj_len, offset, PCRE2_NO_JIT, md, mctx);
      last_rc = rc;
      if (rc < 0) break;
      PCRE2_SIZE mstart = ovector[0];
      PCRE2_SIZE mend = ovector[1];
      ++count;
      hash ^= (static_cast<uint64_t>(mstart) * 0x9e3779b97f4a7c15ULL) ^ static_cast<uint64_t>(mend);
      offset = (mend > mstart) ? mend : (mend + 1);
    }

    return {count, hash ^ count, last_rc};
  }
};

static void run_workload(const std::string& name, const char* pattern, std::string_view subject, bool enable_jit = true, uint32_t match_limit = 0) {
  CompiledPcre2 engine(pattern, enable_jit, match_limit);
  auto verify = engine.scan_all(subject);

  auto res = run_bench(subject.size(), [&]() -> uint64_t {
    return engine.scan_all(subject).checksum;
  });

  std::ostringstream note;
  note << "matches=" << verify.matches;
  if (verify.last_rc != PCRE2_ERROR_NOMATCH && verify.last_rc < 0) {
    note << " rc=" << verify.last_rc;
  }
  print_row(enable_jit && engine.jit_enabled ? "pcre2-jit" : "pcre2-interp", name, subject.size(), res, note.str());
}

int main(int argc, char** argv) {
  std::string canada_arg;
  for (int i = 1; i < argc; ++i) {
    std::string_view arg(argv[i]);
    if (arg == "--canada-path" && i + 1 < argc) {
      canada_arg = argv[++i];
    } else if (arg == "--help" || arg == "-h") {
      std::cout << "Usage: regex_bench [--canada-path <path_to_canada.json>]\n";
      return 0;
    } else {
      std::cerr << "Unknown argument: " << arg << "\n";
      return 1;
    }
  }

  const std::string corpus = generateLogCorpus(1024 * 1024);
  const uint64_t corpus_fnv1a = fnv1a_bytes(corpus.data(), corpus.size());
  std::cout << "corpus_bytes=" << corpus.size()
            << " corpus_fnv1a=0x" << std::hex << std::setw(16) << std::setfill('0') << corpus_fnv1a
            << std::dec << std::setfill(' ') << "\n";

  // 1. literal_rare_log
  run_workload("literal_rare_log", "HTTP/1\\.1 503", corpus);

  // 2. literal_miss_log
  run_workload("literal_miss_log", "NONEXISTENT_NEEDLE_XYZ_999", corpus);

  // 3. literal_canada
  fs::path canada_path = resolve_canada_path(canada_arg);
  if (!canada_path.empty() && fs::exists(canada_path)) {
    const std::string canada = read_file(canada_path);
    run_workload("literal_canada", "coordinates", canada);
  } else {
    std::cout << std::left << std::setw(14) << "pcre2-jit"
              << std::setw(30) << "literal_canada"
              << "  SKIPPED (canada.json not found; pass --canada-path <path>)\n";
  }

  // 4. date_class_log
  run_workload("date_class_log", "[0-9]{4}-[0-9]{2}-[0-9]{2}", corpus);

  // 5. email_extract_log
  run_workload("email_extract_log", "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}", corpus);

  // 6. ipv4_extract_log
  run_workload(
      "ipv4_extract_log",
      "(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\."
      "(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\."
      "(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\."
      "(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)",
      corpus);

  // 7. http_req_shift_mask
  run_workload("http_req_shift_mask", "(?:GET|POST|PUT|DELETE) /[a-z0-9/_-]+ HTTP/1\\.[01]", corpus);

  // 8. multi_literal_8_log
  run_workload("multi_literal_8_log", "(?:ERROR|FATAL|CRITICAL|PANIC|TIMEOUT|REFUSED|CORRUPT|OVERFLOW)", corpus);

  // 9. case_insensitive_sql
  run_workload("case_insensitive_sql", "(?i)(?:select|insert|update|delete)\\s+[a-z_]+", corpus);

  // 10. redos_pathological ("a" x 26 + "!", 27 bytes -> forces catastrophic backtracking without missing-literal skip)
  std::string redos_input(26, 'a');
  redos_input.push_back('!');
  run_workload("redos_pathological_jit", "^(a+)+$", redos_input, true, 500'000);
  run_workload("redos_pathological_interp", "^(a+)+$", redos_input, false, 500'000);

  return 0;
}
