// KataGo analysis engine(JSON) 을 라이브러리 안에서 부르는 얇은 C 인터페이스.
// 한 프로세스에 엔진 하나만 돈다(KataGo 가 std::cin / std::cout 을 쓰기 때문에 그 둘을 이 라이브러리가 잠시 가로챈다).
#pragma once
#include <stdint.h>

#if defined(_WIN32)
#define KG_API __declspec(dllexport)
#else
#define KG_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// kind: 0 = 분석 결과 JSON 한 줄, 1 = 엔진 로그(stderr) 한 줄, 2 = 오류, 3 = 엔진 종료(line 은 종료 코드)
// line 은 malloc 한 문자열이다. 받는 쪽이 kg_free 로 풀어야 한다(Dart NativeCallable.listener 가 비동기라서).
typedef void (*kg_line_cb)(int32_t kind, char* line);

// 엔진을 뒤 스레드로 띄운다. overrides 는 "key=value,key=value" (없으면 NULL/빈 문자열).
// 0 = 시작함, -1 = 이미 돌고 있음, -2 = 인자 오류
KG_API int32_t kg_start(const char* config_path, const char* model_path, const char* overrides, kg_line_cb cb);
// 질의 JSON 한 줄을 넣는다. 0 = 넣음, -1 = 엔진이 안 돎
KG_API int32_t kg_send(const char* json_line);
// 입력을 닫는다(EOF). 엔진은 남은 질의를 다 하고 끝난다.
KG_API void kg_close_input(void);
// 1 = 도는 중
KG_API int32_t kg_running(void);
// 끝날 때까지 기다린다. timeout_ms < 0 이면 무한. 1 = 끝남, 0 = 시간 초과
KG_API int32_t kg_wait(int32_t timeout_ms);
KG_API void kg_free(char* p);
// "eigen" 또는 "opencl"
KG_API const char* kg_backend(void);
KG_API const char* kg_version(void);

#ifdef __cplusplus
}
#endif
