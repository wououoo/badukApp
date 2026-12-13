# KataGo 를 arm64-v8a JNI .so 로 빌드해 android/app/src/main/jniLibs/arm64-v8a 에 넣는다.
# 준비물(한 번만): D:\build\katago-src (lightvector/KataGo v1.18.2), D:\build\deps\{eigen-3.4.0, OpenCL-Headers, zlib-1.3.1}
#   git clone --depth 1 --branch v1.18.2 https://github.com/lightvector/KataGo D:\build\katago-src
# 사용: powershell -File build_android.ps1 [-Backend EIGEN|OPENCL|ALL]
# 무거운 컴파일이라 Idle 우선순위로 돈다(작업기를 막지 않게).
param(
  [string]$Backend = "ALL",
  [string]$KataGoSrc = "D:\build\katago-src",
  [string]$Deps = "D:\build\deps",
  [string]$Ndk = "$env:LOCALAPPDATA\Android\Sdk\ndk\28.2.13676358",
  [string]$CMakeDir = "$env:LOCALAPPDATA\Android\Sdk\cmake\3.22.1\bin",
  [int]$Jobs = 6
)
$ErrorActionPreference = "Stop"
[System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = "Idle"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$app = Resolve-Path "$here\..\.."
$out = "$app\android\app\src\main\jniLibs\arm64-v8a"
New-Item -ItemType Directory -Force $out | Out-Null

# KataGo 소스 최소 수정(Adreno 장치 열거) — 여러 번 돌려도 같다
python -X utf8 "$here\patch_katago.py" $KataGoSrc
if ($LASTEXITCODE -ne 0) { throw "KataGo 패치 실패" }

$list = if ($Backend -eq "ALL") { @("EIGEN", "OPENCL") } else { @($Backend) }
foreach ($b in $list) {
  $bd = "D:\build\kg-android-$($b.ToLower())"
  & "$CMakeDir\cmake.exe" -S $here -B $bd -G Ninja "-DCMAKE_MAKE_PROGRAM=$CMakeDir\ninja.exe" `
    "-DCMAKE_TOOLCHAIN_FILE=$Ndk\build\cmake\android.toolchain.cmake" `
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_static `
    -DCMAKE_BUILD_TYPE=Release "-DKG_BACKEND=$b" `
    "-DKATAGO_SRC=$KataGoSrc" "-DEIGEN_DIR=$Deps\eigen-3.4.0" `
    "-DOPENCL_HEADERS=$Deps\OpenCL-Headers" "-DZLIB_SRC=$Deps\zlib-1.3.1"
  if ($LASTEXITCODE -ne 0) { throw "cmake 설정 실패: $b" }
  & "$CMakeDir\ninja.exe" -C $bd -j $Jobs
  if ($LASTEXITCODE -ne 0) { throw "빌드 실패: $b" }
  $name = if ($b -eq "OPENCL") { "libkatago_opencl.so" } else { "libkatago_eigen.so" }
  Copy-Item "$bd\$name" "$out\$name" -Force
  Write-Host "완료: $out\$name  $((Get-Item "$out\$name").Length) bytes"
}
# libOpenCL.so(스텁)는 일부러 복사하지 않는다 — 폰의 것을 써야 한다.
