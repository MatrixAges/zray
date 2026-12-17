#include "simdjson.h"
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <sstream>
#include <string>
#include <unordered_set>
#include <vector>

namespace fs = std::filesystem;

static volatile uint64_t g_sink_u64 = 0;
static volatile double g_sink_f64 = 0.0;

struct BenchResult {
  double median_gbps;
  double best_gbps;
  double median_us;
  size_t iters;
  uint64_t checksum;
};

template <typename Fn>
static BenchResult run_bench(size_t bytes, Fn&& fn) {
  // Warmup
  for (int i = 0; i < 10; ++i) {
    fn();
  }
  const int rounds = 15;
  std::vector<double> durations_ns;
  durations_ns.reserve(rounds);
  uint64_t last_sum = 0;
  // Determine batch size so each round takes >= 25ms
  auto t0 = std::chrono::steady_clock::now();
  last_sum = fn();
  auto t1 = std::chrono::steady_clock::now();
  double single_ns = std::chrono::duration<double, std::nano>(t1 - t0).count();
  if (single_ns < 1000.0) single_ns = 1000.0;
  size_t iters = static_cast<size_t>(25'000'000.0 / single_ns);
  if (iters < 5) iters = 5;
  if (iters > 5000) iters = 5000;

  for (int r = 0; r < rounds; ++r) {
    auto s = std::chrono::steady_clock::now();
    uint64_t acc = 0;
    for (size_t i = 0; i < iters; ++i) {
      acc ^= fn();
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
            << std::setw(28) << name
            << std::right << std::setw(10) << bytes << " B  "
            << std::fixed << std::setprecision(3)
            << "med=" << std::setw(6) << r.median_gbps << " GB/s  "
            << "best=" << std::setw(6) << r.best_gbps << " GB/s  "
            << "(" << std::setprecision(1) << std::setw(8) << r.median_us << " us)"
            << (note.empty() ? "" : "  " + note) << "\n";
}

struct PartialTweet {
  std::string_view created_at;
  uint64_t id;
  std::string_view text;
  uint64_t in_reply_to_status_id;
  uint64_t user_id;
  std::string_view user_screen_name;
  uint64_t retweet_count;
  uint64_t favorite_count;
};

static int cmd_oracle(const fs::path& jsonchecker_dir, const fs::path& jsonexamples_dir) {
  simdjson::dom::parser parser;
  auto run_dir = [&](const fs::path& dir) {
    std::vector<fs::path> files;
    for (auto& e : fs::directory_iterator(dir)) {
      if (e.is_regular_file() && e.path().extension() == ".json") {
        files.push_back(e.path());
      }
    }
    std::sort(files.begin(), files.end());
    for (auto& f : files) {
      simdjson::padded_string p;
      if (simdjson::padded_string::load(f.string()).get(p)) {
        std::cout << "ERR_LOAD " << f.filename().string() << "\n";
        continue;
      }
      simdjson::dom::element doc;
      auto err = parser.parse(p).get(doc);
      std::cout << f.filename().string() << " "
                << (err == simdjson::SUCCESS ? "PASS" : "FAIL")
                << " (" << simdjson::error_message(err) << ")\n";
    }
  };
  std::cout << "=== jsonchecker ===\n";
  run_dir(jsonchecker_dir);
  if (fs::exists(jsonchecker_dir / "minefield")) {
    std::cout << "=== jsonchecker/minefield ===\n";
    run_dir(jsonchecker_dir / "minefield");
  }
  std::cout << "=== jsonexamples ===\n";
  run_dir(jsonexamples_dir);
  return 0;
}

static int cmd_bench(const fs::path& examples_dir, const fs::path& shuffled_twitter_path) {
  std::cout << "simdjson active implementation: " << simdjson::get_active_implementation()->name()
            << " (" << simdjson::get_active_implementation()->description() << ")\n\n";

  const std::vector<std::string> dom_files = {
    "twitter.json",
    "canada.json",
    "citm_catalog.json",
    "gsoc-2018.json",
    "mesh.json",
    "twitterescaped.json",
    "random.json",
    "apache_builds.json",
    "github_events.json",
    "instruments.json",
    "marine_ik.json",
    "numbers.json",
    "update-center.json",
  };

  simdjson::dom::parser dom_parser;
  simdjson::ondemand::parser od_parser;

  std::cout << "--- C++ simdjson::validate_utf8 ---\n";
  for (const auto& name : {"twitter.json", "canada.json", "citm_catalog.json", "gsoc-2018.json"}) {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / name).string()).get(p)) return 1;
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      bool ok = simdjson::validate_utf8(p.data(), p.size());
      return ok ? 1 : 0;
    });
    print_row("utf8", name, p.size(), r);
  }

  std::cout << "\n--- C++ simdjson::dom::parser ---\n";
  for (const auto& name : dom_files) {
    fs::path path = examples_dir / name;
    if (!fs::exists(path)) continue;
    simdjson::padded_string p;
    if (simdjson::padded_string::load(path.string()).get(p)) return 1;
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      simdjson::dom::element doc;
      auto err = dom_parser.parse(p).get(doc);
      if (err) throw std::runtime_error(simdjson::error_message(err));
      return static_cast<uint64_t>(doc.type());
    });
    print_row("dom", name, p.size(), r);
  }

  std::cout << "\n--- C++ simdjson::ondemand stage1-only (iterate) ---\n";
  for (const auto& name : {"twitter.json", "canada.json", "citm_catalog.json", "gsoc-2018.json"}) {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / name).string()).get(p)) return 1;
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      auto doc = od_parser.iterate(p);
      auto t = doc.type();
      if (t.error()) throw std::runtime_error(simdjson::error_message(t.error()));
      return static_cast<uint64_t>(t.value_unsafe());
    });
    print_row("od_stage1", name, p.size(), r);
  }

  std::cout << "\n--- C++ simdjson::ondemand workloads ---\n";
  {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / "twitter.json").string()).get(p)) return 1;

    uint64_t distinct_count = 0, id_xor = 0;
    auto r1 = run_bench(p.size(), [&]() -> uint64_t {
      std::vector<uint64_t> ids;
      ids.reserve(200);
      auto doc = od_parser.iterate(p);
      for (simdjson::ondemand::object tweet : doc.find_field("statuses")) {
        ids.push_back(uint64_t(tweet.find_field("user").find_field("id")));
        auto rt = tweet.find_field("retweeted_status");
        if (!rt.error()) {
          ids.push_back(uint64_t(rt.find_field("user").find_field("id")));
        }
      }
      std::sort(ids.begin(), ids.end());
      ids.erase(std::unique(ids.begin(), ids.end()), ids.end());
      distinct_count = ids.size();
      uint64_t h = 0;
      for (auto v : ids) h ^= v;
      id_xor = h;
      return h ^ distinct_count;
    });
    print_row("ondemand", "twitter_distinct_uid", p.size(), r1,
              "unique=" + std::to_string(distinct_count) + " xor=" + std::to_string(id_xor));

    uint64_t tweet_count = 0, text_bytes = 0, uid_sum = 0;
    auto run_partial = [&](const simdjson::padded_string& buf, bool unordered) {
      std::vector<PartialTweet> out;
      out.reserve(100);
      return run_bench(buf.size(), [&]() -> uint64_t {
        out.clear();
        auto doc = od_parser.iterate(buf);
        auto statuses = unordered ? doc.find_field_unordered("statuses") : doc.find_field("statuses");
        for (simdjson::ondemand::object t : statuses) {
          PartialTweet pt{};
          if (unordered) {
            pt.created_at = std::string_view(t.find_field_unordered("created_at"));
            pt.id = uint64_t(t.find_field_unordered("id"));
            pt.text = std::string_view(t.find_field_unordered("text"));
            auto ir = t.find_field_unordered("in_reply_to_status_id");
            pt.in_reply_to_status_id = ir.is_null() ? 0 : uint64_t(ir);
            auto u = t.find_field_unordered("user").get_object();
            pt.user_id = uint64_t(u.find_field_unordered("id"));
            pt.user_screen_name = std::string_view(u.find_field_unordered("screen_name"));
            pt.retweet_count = uint64_t(t.find_field_unordered("retweet_count"));
            pt.favorite_count = uint64_t(t.find_field_unordered("favorite_count"));
          } else {
            pt.created_at = std::string_view(t.find_field("created_at"));
            pt.id = uint64_t(t.find_field("id"));
            pt.text = std::string_view(t.find_field("text"));
            auto ir = t.find_field("in_reply_to_status_id");
            pt.in_reply_to_status_id = ir.is_null() ? 0 : uint64_t(ir);
            auto u = t.find_field("user").get_object();
            pt.user_id = uint64_t(u.find_field("id"));
            pt.user_screen_name = std::string_view(u.find_field("screen_name"));
            pt.retweet_count = uint64_t(t.find_field("retweet_count"));
            pt.favorite_count = uint64_t(t.find_field("favorite_count"));
          }
          out.push_back(pt);
        }
        tweet_count = out.size();
        uint64_t tb = 0, us = 0;
        for (const auto& x : out) { tb += x.text.size(); us += x.user_id + x.id; }
        text_bytes = tb;
        uid_sum = us;
        return tb ^ us;
      });
    };
    auto r2 = run_partial(p, false);
    print_row("ondemand", "twitter_partial_ordered", p.size(), r2,
              "n=" + std::to_string(tweet_count) + " text_b=" + std::to_string(text_bytes) + " sum=" + std::to_string(uid_sum));

    if (!shuffled_twitter_path.empty() && fs::exists(shuffled_twitter_path)) {
      simdjson::padded_string ps;
      if (simdjson::padded_string::load(shuffled_twitter_path.string()).get(ps)) return 1;
      auto r2s = run_partial(ps, true);
      print_row("ondemand", "twitter_partial_shuffled", ps.size(), r2s,
                "n=" + std::to_string(tweet_count) + " text_b=" + std::to_string(text_bytes) + " sum=" + std::to_string(uid_sum));
    }

    const uint64_t target_id = 505874901689851904ULL;
    size_t found_len = 0;
    auto r3 = run_bench(p.size(), [&]() -> uint64_t {
      auto doc = od_parser.iterate(p);
      for (simdjson::ondemand::object tweet : doc["statuses"]) {
        if (uint64_t(tweet["id"]) == target_id) {
          std::string_view txt = tweet["text"];
          found_len = txt.size();
          return txt.size();
        }
      }
      throw std::runtime_error("tweet not found");
    });
    print_row("ondemand", "twitter_find_tweet", p.size(), r3, "text_len=" + std::to_string(found_len));
  }

  {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / "canada.json").string()).get(p)) return 1;
    uint64_t count = 0;
    double coord_sum = 0;
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      double sum = 0.0;
      uint64_t cnt = 0;
      auto doc = od_parser.iterate(p);
      for (simdjson::ondemand::object feat : doc["features"]) {
        for (simdjson::ondemand::array ring : feat["geometry"]["coordinates"]) {
          for (simdjson::ondemand::array pt : ring) {
            for (double v : pt) {
              sum += v;
              cnt++;
            }
          }
        }
      }
      count = cnt;
      coord_sum = sum;
      g_sink_f64 = sum;
      uint64_t bits = 0;
      std::memcpy(&bits, &sum, sizeof(bits));
      return cnt ^ bits;
    });
    std::ostringstream ss;
    ss << "cnt=" << count << " sum=" << std::setprecision(12) << coord_sum;
    print_row("ondemand", "canada_coords", p.size(), r, ss.str());
  }

  {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / "citm_catalog.json").string()).get(p)) return 1;
    uint64_t perf_count = 0, id_sum = 0;
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      uint64_t cnt = 0, sum = 0;
      auto doc = od_parser.iterate(p);
      for (simdjson::ondemand::object perf : doc["performances"]) {
        sum += uint64_t(perf["eventId"]);
        cnt++;
      }
      perf_count = cnt;
      id_sum = sum;
      return cnt ^ sum;
    });
    print_row("ondemand", "citm_performances", p.size(), r,
              "cnt=" + std::to_string(perf_count) + " sum=" + std::to_string(id_sum));
  }

  std::cout << "\n--- C++ simdjson::minify ---\n";
  for (const auto& name : {"twitter.json", "canada.json"}) {
    simdjson::padded_string p;
    if (simdjson::padded_string::load((examples_dir / name).string()).get(p)) return 1;
    std::string out(p.size() + 64, '\0');
    auto r = run_bench(p.size(), [&]() -> uint64_t {
      size_t dst_len = 0;
      auto err = simdjson::minify(p.data(), p.size(), out.data(), dst_len);
      if (err) throw std::runtime_error(simdjson::error_message(err));
      return dst_len;
    });
    print_row("minify", name, p.size(), r);
  }

  return 0;
}

int main(int argc, char** argv) {
  if (argc >= 2 && std::string(argv[1]) == "--oracle" && argc >= 4) {
    return cmd_oracle(argv[2], argv[3]);
  }
  if (argc >= 2 && std::string(argv[1]) == "--bench" && argc >= 3) {
    fs::path shuffled = argc >= 4 ? fs::path(argv[3]) : fs::path();
    return cmd_bench(argv[2], shuffled);
  }
  std::cerr << "Usage: simdjson_bench --oracle <jsonchecker> <jsonexamples> | --bench <jsonexamples> [twitter_shuffled.json]\n";
  return 1;
}
