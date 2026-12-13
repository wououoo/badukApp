// PC 확인용: kg_pctest <config> <model> <질의.jsonl>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <string>
#include "katago_ffi.h"

static auto t0 = std::chrono::steady_clock::now();
static void onLine(int32_t kind, char* line) {
  double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  std::printf("[%8.0fms] %s %s\n", ms, kind == 0 ? "OUT" : kind == 1 ? "LOG" : kind == 2 ? "ERR" : "END", line);
  std::fflush(stdout);
  kg_free(line);
}
int main(int argc, char** argv) {
  if(argc < 4) { std::printf("usage: kg_pctest cfg model queries.jsonl [overrides]\n"); return 2; }
  std::printf("backend=%s version=%s\n", kg_backend(), kg_version());
  // 앱처럼 한 프로세스에서 엔진을 두 번 띄웠다 내려 본다(다시 띄우기 확인)
  for(int round = 0; round < 2; round++) {
    std::printf("=== round %d\n", round);
    if(kg_start(argv[1], argv[2], argc > 4 ? argv[4] : "", onLine) != 0) return 1;
    std::ifstream in(argv[3]);
    std::string l;
    while(std::getline(in, l)) if(!l.empty()) kg_send(l.c_str());
    kg_close_input();
    kg_wait(-1);
  }
  return 0;
}
