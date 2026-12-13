/* 링크할 때만 쓰는 빈 libOpenCL.so. APK 에 넣지 않는다.
   실제 실행 때는 폰 제조사의 /vendor/lib64/libOpenCL.so 가 같은 이름으로 대신 올라온다.
   함수 목록은 opencl_stub_syms.h (KataGo OpenCL 백엔드가 실제로 부르는 것). */
#define KG_STUB(name) void name(void) {}
#include "opencl_stub_syms.h"
