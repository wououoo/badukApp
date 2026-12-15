# KataGo 를 앱 안 JNI 공유 라이브러리로 빌드한다(실행 파일 아님).
# 사용: build_android.ps1 / build_windows.ps1 가 KATAGO_SRC·EIGEN_DIR·OPENCL_HEADERS·ZLIB_SRC 를 넘긴다.
cmake_minimum_required(VERSION 3.18)
project(katago_ffi C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(MSVC)
  add_compile_options(/utf-8)  # 한글 주석을 cp949 로 읽어 줄이 먹히는 것 방지
endif()
set(KG_BACKEND "EIGEN" CACHE STRING "EIGEN 또는 OPENCL")
# iOS 는 앱에 정적으로 넣는다(ios/katago/build_katago_ios.sh 가 STATIC 으로 넘김). 안드로이드·윈도우는 기본 SHARED 그대로
set(KG_LIB_TYPE "SHARED" CACHE STRING "SHARED 또는 STATIC")

foreach(v KATAGO_SRC EIGEN_DIR OPENCL_HEADERS ZLIB_SRC)
  file(TO_CMAKE_PATH "${${v}}" ${v})
endforeach()
set(KG "${KATAGO_SRC}/cpp")

# zlib 은 정적으로 같이 넣는다(안드로이드 시스템 libz 에 기대지 않음)
file(GLOB ZLIB_C ${ZLIB_SRC}/*.c)
list(FILTER ZLIB_C EXCLUDE REGEX "example|minigzip")
add_library(kgz STATIC ${ZLIB_C})
target_include_directories(kgz PUBLIC ${ZLIB_SRC})
set_target_properties(kgz PROPERTIES POSITION_INDEPENDENT_CODE ON)
if(MSVC)
  target_compile_definitions(kgz PRIVATE _CRT_SECURE_NO_WARNINGS)
else()
  target_compile_definitions(kgz PUBLIC Z_HAVE_UNISTD_H)
endif()

set(KG_SOURCES
  ${KG}/core/global.cpp
  ${KG}/core/base64.cpp
  ${KG}/core/bsearch.cpp
  ${KG}/core/commandloop.cpp
  ${KG}/core/config_parser.cpp
  ${KG}/core/datetime.cpp
  ${KG}/core/elo.cpp
  ${KG}/core/fancymath.cpp
  ${KG}/core/fileutils.cpp
  ${KG}/core/hash.cpp
  ${KG}/core/logger.cpp
  ${KG}/core/mainargs.cpp
  ${KG}/core/makedir.cpp
  ${KG}/core/md5.cpp
  ${KG}/core/multithread.cpp
  ${KG}/core/parallel.cpp
  ${KG}/core/rand.cpp
  ${KG}/core/rand_helpers.cpp
  ${KG}/core/sha2.cpp
  ${KG}/core/test.cpp
  ${KG}/core/threadsafecounter.cpp
  ${KG}/core/threadsafequeue.cpp
  ${KG}/core/threadtest.cpp
  ${KG}/core/timer.cpp
  ${KG}/game/board.cpp
  ${KG}/game/rules.cpp
  ${KG}/game/boardhistory.cpp
  ${KG}/game/graphhash.cpp
  ${KG}/dataio/sgf.cpp
  ${KG}/dataio/numpywrite.cpp
  ${KG}/dataio/poswriter.cpp
  ${KG}/dataio/trainingwrite.cpp
  ${KG}/dataio/loadmodel.cpp
  ${KG}/dataio/homedata.cpp
  ${KG}/dataio/files.cpp
  ${KG}/neuralnet/nninputs.cpp
  ${KG}/neuralnet/sgfmetadata.cpp
  ${KG}/neuralnet/modelversion.cpp
  ${KG}/neuralnet/nneval.cpp
  ${KG}/neuralnet/desc.cpp
  ${KG}/neuralnet/debugprint.cpp
  ${KG}/book/book.cpp
  ${KG}/book/bookcssjs.cpp
  ${KG}/search/timecontrols.cpp
  ${KG}/search/searchparams.cpp
  ${KG}/search/mutexpool.cpp
  ${KG}/search/search.cpp
  ${KG}/search/searchnode.cpp
  ${KG}/search/searchresults.cpp
  ${KG}/search/searchhelpers.cpp
  ${KG}/search/searchexplorehelpers.cpp
  ${KG}/search/searchmirror.cpp
  ${KG}/search/searchmultithreadhelpers.cpp
  ${KG}/search/searchnnhelpers.cpp
  ${KG}/search/searchtimehelpers.cpp
  ${KG}/search/searchupdatehelpers.cpp
  ${KG}/search/asyncbot.cpp
  ${KG}/search/distributiontable.cpp
  ${KG}/search/localpattern.cpp
  ${KG}/search/searchnodetable.cpp
  ${KG}/search/subtreevaluebiastable.cpp
  ${KG}/search/evalcache.cpp
  ${KG}/search/patternbonustable.cpp
  ${KG}/search/analysisdata.cpp
  ${KG}/search/reportedsearchvalues.cpp
  ${KG}/program/gtpconfig.cpp
  ${KG}/program/setup.cpp
  ${KG}/program/playutils.cpp
  ${KG}/program/playsettings.cpp
  ${KG}/program/play.cpp
  ${KG}/program/selfplaymanager.cpp
  ${KG}/tests/testboardarea.cpp
  ${KG}/tests/testboardbasic.cpp
  ${KG}/tests/testbook.cpp
  ${KG}/tests/testcommon.cpp
  ${KG}/tests/testconfig.cpp
  ${KG}/tests/testmisc.cpp
  ${KG}/tests/testnnevalcanary.cpp
  ${KG}/tests/testbackendreference.cpp
  ${KG}/tests/backendreferencedata.cpp
  ${KG}/tests/testpassalivesuicide.cpp
  ${KG}/tests/testexcludeterritoryatari.cpp
  ${KG}/tests/testrules.cpp
  ${KG}/tests/testscore.cpp
  ${KG}/tests/testsgf.cpp
  ${KG}/tests/testsymmetries.cpp
  ${KG}/tests/testnninputs.cpp
  ${KG}/tests/testownership.cpp
  ${KG}/tests/testsearchcommon.cpp
  ${KG}/tests/testsearchnonn.cpp
  ${KG}/tests/testsearch.cpp
  ${KG}/tests/testsearchv3.cpp
  ${KG}/tests/testsearchv8.cpp
  ${KG}/tests/testsearchv9.cpp
  ${KG}/tests/testsearchmisc.cpp
  ${KG}/tests/testtime.cpp
  ${KG}/tests/testtrainingwrite.cpp
  ${KG}/tests/testnn.cpp
  ${KG}/tests/testonnxmodelfile.cpp
  ${KG}/tests/tinymodel.cpp
  ${KG}/tests/tinymodeldata.cpp
  ${KG}/distributed/client.cpp
  ${KG}/command/commandline.cpp
  ${KG}/command/analysis.cpp
  ${KG}/command/benchmark.cpp
  ${KG}/command/benchmarknn.cpp
  ${KG}/command/contribute.cpp
  ${KG}/command/dumponnx.cpp
  ${KG}/command/evalsgf.cpp
  ${KG}/command/gatekeeper.cpp
  ${KG}/command/genbook.cpp
  ${KG}/command/gputest.cpp
  ${KG}/command/gtp.cpp
  ${KG}/command/match.cpp
  ${KG}/command/misc.cpp
  ${KG}/command/runtests.cpp
  ${KG}/command/sandbox.cpp
  ${KG}/command/selfplay.cpp
  ${KG}/command/startposes.cpp
  ${KG}/command/tune.cpp
  ${KG}/command/writetrainingdata.cpp
  ${KG}/main.cpp
)

if(KG_BACKEND STREQUAL "METAL")
  # iOS/맥 GPU(12-13 준비, 맥에서 검증 필요). KataGo 원본 CMakeLists 의 METAL 구성을 옮긴 것: Swift 와 C++ 상호운용
  set(KG_NAME katago_metal)
  list(APPEND KG_SOURCES ${KG}/neuralnet/metalbackend.cpp)
elseif(KG_BACKEND STREQUAL "OPENCL")
  set(KG_NAME katago_opencl)
  list(APPEND KG_SOURCES ${KG}/neuralnet/openclbackend.cpp ${KG}/neuralnet/openclkernels.cpp
    ${KG}/neuralnet/openclhelpers.cpp ${KG}/neuralnet/opencltuner.cpp)
else()
  set(KG_NAME katago_eigen)
  list(APPEND KG_SOURCES ${KG}/neuralnet/eigenbackend.cpp)
endif()
list(REMOVE_DUPLICATES KG_SOURCES)

add_library(${KG_NAME} ${KG_LIB_TYPE} ${KG_SOURCES} katago_ffi.cpp)
target_include_directories(${KG_NAME} PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/gen ${KG}
  ${KG}/external ${KG}/external/tclap-1.2.5/include ${KG}/external/filesystem-1.5.8/include
  ${KG}/external/nlohmann_json ${KG}/external/half-2.2.0/include)
# 원래 main() 은 쓰지 않는다 — 이름만 바꿔 같이 넣는다(Version:: 함수가 main.cpp 에 있음)
set_source_files_properties(${KG}/main.cpp PROPERTIES COMPILE_DEFINITIONS "main=katago_unused_main")
target_compile_definitions(${KG_NAME} PRIVATE NO_LIBZIP NO_GIT_REVISION KATAGO_FFI_BUILD)
target_link_libraries(${KG_NAME} PRIVATE kgz)

# git 리비전 헤더(고정)
file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/gen/program/gitinfo.h "#define GIT_REVISION \"v1.18.2-ffi\"\n")

if(KG_BACKEND STREQUAL "METAL")
  enable_language(Swift)
  target_compile_definitions(${KG_NAME} PRIVATE USE_METAL_BACKEND)
  add_library(KataGoSwift STATIC ${KG}/neuralnet/metalbackend.swift ${KG}/neuralnet/metallayers.swift)
  set_target_properties(KataGoSwift PROPERTIES Swift_MODULE_NAME "KataGoSwift")
  target_compile_options(KataGoSwift PUBLIC "$<$<COMPILE_LANGUAGE:Swift>:-cxx-interoperability-mode=default>")
  target_include_directories(KataGoSwift PUBLIC ${KG} ${KG}/external ${KG}/external/nlohmann_json)
  target_link_libraries(${KG_NAME} PRIVATE KataGoSwift "-framework Metal" "-framework MetalPerformanceShaders" "-framework MetalPerformanceShadersGraph" "-framework Foundation")
elseif(KG_BACKEND STREQUAL "OPENCL")
  target_compile_definitions(${KG_NAME} PRIVATE USE_OPENCL_BACKEND CL_TARGET_OPENCL_VERSION=120)
  target_include_directories(${KG_NAME} SYSTEM PRIVATE ${OPENCL_HEADERS})
  # 링크용 빈 libOpenCL.so — APK 에 넣지 않는다. 실제는 폰 /vendor 의 libOpenCL.so 를 쓴다.
  add_library(OpenCL SHARED opencl_stub.c)
  target_include_directories(OpenCL PRIVATE ${OPENCL_HEADERS})
  target_compile_definitions(OpenCL PRIVATE CL_TARGET_OPENCL_VERSION=300)
  target_link_libraries(${KG_NAME} PRIVATE OpenCL)
else()
  target_compile_definitions(${KG_NAME} PRIVATE USE_EIGEN_BACKEND)
  target_include_directories(${KG_NAME} SYSTEM PRIVATE ${EIGEN_DIR})
endif()

if(ANDROID)
  # sha2.cpp·numpywrite.cpp 가 BYTE_ORDER 를 요구한다(bionic 은 <endian.h> 에 있음)
  target_compile_options(${KG_NAME} PRIVATE -include endian.h)
  target_link_libraries(${KG_NAME} PRIVATE log)
  # 16KB 페이지 정렬(구글 플레이 요구) + 쓰지 않는 코드 제거
  target_compile_options(${KG_NAME} PRIVATE -O3 -ffunction-sections -fdata-sections -fvisibility=hidden)
  target_link_options(${KG_NAME} PRIVATE -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384
    -Wl,--gc-sections -Wl,--exclude-libs,ALL -static-libstdc++ -s)
  if(TARGET OpenCL)
    target_link_options(OpenCL PRIVATE -Wl,-z,max-page-size=16384)
  endif()
elseif(APPLE)
  # iOS: 정적 라이브러리. 심볼은 앱 실행 파일 안에서 DynamicLibrary.process() 로 찾는다(링크 때 -force_load 필요)
  target_compile_options(${KG_NAME} PRIVATE -O3)
  target_link_libraries(${KG_NAME} PRIVATE kgz)
  # quick_exit 는 옛 iOS(16.5 확인)의 libSystem 에 없어 앱이 켜지자마자 dyld 오류로 죽는다(1.3.6) → _Exit 로 바꾼다
  target_compile_definitions(${KG_NAME} PRIVATE quick_exit=_Exit)
elseif(MSVC)
  target_compile_options(${KG_NAME} PRIVATE /O2 /bigobj /EHsc /wd4996 /wd4267 /wd4244)
  target_compile_definitions(${KG_NAME} PRIVATE NOMINMAX _CRT_SECURE_NO_WARNINGS BYTE_ORDER=1234 LITTLE_ENDIAN=1234 BIG_ENDIAN=4321)
  target_link_libraries(${KG_NAME} PRIVATE ws2_32)
endif()

# PC 확인용 작은 실행 파일(앱에는 안 들어감): 질의 파일을 넣고 JSON 결과를 찍는다
if(NOT ANDROID AND NOT IOS)
  add_executable(kg_pctest pctest.cpp)
  target_link_libraries(kg_pctest PRIVATE ${KG_NAME})
endif()
