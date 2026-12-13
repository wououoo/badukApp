// KataGo analysis engine 을 공유 라이브러리 안에서 돌리는 감싸개.
// KataGo 소스는 고치지 않는다. MainCmds::analysis 를 뒤 스레드에서 부르고,
// 그동안 std::cin / std::cout / std::cerr 의 버퍼를 이 파일의 버퍼로 바꿔 끼운다.
#include "katago_ffi.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <exception>
#include <iostream>
#include <mutex>
#include <streambuf>
#include <string>
#include <thread>
#include <vector>

#include "main.h"

#if defined(__ANDROID__)
#include <android/log.h>
#endif

namespace {

kg_line_cb g_cb = nullptr;

char* dupStr(const std::string& s) {
  char* p = (char*)std::malloc(s.size() + 1);
  if(p == nullptr) return nullptr;
  std::memcpy(p, s.data(), s.size());
  p[s.size()] = 0;
  return p;
}

void emit(int kind, const std::string& s) {
#if defined(__ANDROID__)
  if(kind != 0)
    __android_log_print(kind == 2 ? ANDROID_LOG_ERROR : ANDROID_LOG_INFO, "katago", "%s", s.c_str());
#endif
  kg_line_cb cb = g_cb;
  if(cb != nullptr) cb(kind, dupStr(s));
}

// 입력: kg_send 로 받은 줄을 쌓아 두고, 엔진의 getline(cin) 이 읽어 간다.
class InBuf : public std::streambuf {
 public:
  void push(const std::string& s) {
    std::lock_guard<std::mutex> lk(mu_);
    if(closed_) return;
    q_.insert(q_.end(), s.begin(), s.end());
    cv_.notify_all();
  }
  void close() {
    std::lock_guard<std::mutex> lk(mu_);
    closed_ = true;
    cv_.notify_all();
  }
  void reset() {
    std::lock_guard<std::mutex> lk(mu_);
    closed_ = false;
    q_.clear();
    setg(nullptr, nullptr, nullptr);
  }

 protected:
  int_type underflow() override {
    if(gptr() < egptr()) return traits_type::to_int_type(*gptr());
    std::unique_lock<std::mutex> lk(mu_);
    cv_.wait(lk, [this] { return !q_.empty() || closed_; });
    if(q_.empty()) return traits_type::eof();
    size_t n = q_.size() < sizeof(buf_) ? q_.size() : sizeof(buf_);
    for(size_t i = 0; i < n; i++) buf_[i] = q_[i];
    q_.erase(q_.begin(), q_.begin() + n);
    setg(buf_, buf_, buf_ + n);
    return traits_type::to_int_type(*gptr());
  }

 private:
  std::mutex mu_;
  std::condition_variable cv_;
  std::deque<char> q_;
  bool closed_ = false;
  char buf_[4096];
};

// 출력: 줄 단위로 모아 콜백으로 넘긴다.
class LineBuf : public std::streambuf {
 public:
  explicit LineBuf(int kind) : kind_(kind) {}

 protected:
  int_type overflow(int_type c) override {
    if(c == traits_type::eof()) return traits_type::not_eof(c);
    std::lock_guard<std::mutex> lk(mu_);
    putOne((char)c);
    return c;
  }
  std::streamsize xsputn(const char* s, std::streamsize n) override {
    std::lock_guard<std::mutex> lk(mu_);
    for(std::streamsize i = 0; i < n; i++) putOne(s[i]);
    return n;
  }
  int sync() override { return 0; }

 private:
  void putOne(char c) {
    if(c == '\n') {
      if(!line_.empty() && line_.back() == '\r') line_.pop_back();
      if(!line_.empty()) emit(kind_, line_);
      line_.clear();
    } else {
      line_.push_back(c);
    }
  }
  int kind_;
  std::mutex mu_;
  std::string line_;
};

InBuf g_in;
LineBuf g_out(0);
LineBuf g_err(1);

std::mutex g_runMu;
std::condition_variable g_runCv;
std::atomic<bool> g_running(false);
std::thread g_thread;

void runEngine(std::vector<std::string> args) {
  std::streambuf* oldIn = std::cin.rdbuf(&g_in);
  std::streambuf* oldOut = std::cout.rdbuf(&g_out);
  std::streambuf* oldErr = std::cerr.rdbuf(&g_err);
  std::cin.clear();
  int code = -100;
  try {
    code = MainCmds::analysis(args);
  } catch(const std::exception& e) {
    emit(2, std::string("exception: ") + e.what());
  } catch(...) {
    emit(2, "exception: unknown");
  }
  std::cout.flush();
  std::cerr.flush();
  std::cin.rdbuf(oldIn);
  std::cout.rdbuf(oldOut);
  std::cerr.rdbuf(oldErr);
  emit(3, std::to_string(code));
  {
    std::lock_guard<std::mutex> lk(g_runMu);
    g_running = false;
  }
  g_runCv.notify_all();
}

}  // namespace

extern "C" {

KG_API int32_t kg_start(const char* config_path, const char* model_path, const char* overrides, kg_line_cb cb) {
  if(config_path == nullptr || model_path == nullptr) return -2;
  std::lock_guard<std::mutex> lk(g_runMu);
  if(g_running) return -1;
  if(g_thread.joinable()) g_thread.join();
  g_cb = cb;
  g_in.reset();
  // -quit-without-waiting: 입력을 닫으면 남은 질의를 버리고 바로 끝난다(녹화가 시작되면 즉시 멈추려고)
  std::vector<std::string> args = {"analysis", "-config", config_path, "-model", model_path, "-quit-without-waiting"};
  if(overrides != nullptr && overrides[0] != 0) {
    args.push_back("-override-config");
    args.push_back(overrides);
  }
  g_running = true;
  g_thread = std::thread(runEngine, args);
  return 0;
}

KG_API int32_t kg_send(const char* json_line) {
  if(!g_running || json_line == nullptr) return -1;
  std::string s(json_line);
  if(s.empty() || s.back() != '\n') s.push_back('\n');
  g_in.push(s);
  return 0;
}

KG_API void kg_close_input(void) { g_in.close(); }

KG_API int32_t kg_running(void) { return g_running ? 1 : 0; }

KG_API int32_t kg_wait(int32_t timeout_ms) {
  std::unique_lock<std::mutex> lk(g_runMu);
  if(timeout_ms < 0) {
    g_runCv.wait(lk, [] { return !g_running.load(); });
  } else if(!g_runCv.wait_for(lk, std::chrono::milliseconds(timeout_ms), [] { return !g_running.load(); })) {
    return 0;
  }
  if(g_thread.joinable()) g_thread.join();
  return 1;
}

KG_API void kg_free(char* p) { std::free(p); }

KG_API const char* kg_backend(void) {
#if defined(USE_OPENCL_BACKEND)
  return "opencl";
#else
  return "eigen";
#endif
}

KG_API const char* kg_version(void) { return "KataGo v1.18.2 (ffi r2, adreno-devtype)"; }

}  // extern "C"
