# PC 확인용: 같은 소스로 Windows Eigen(CPU) 빌드 → katago_eigen.dll + kg_pctest.exe (앱에는 안 들어감)
# 사용: powershell -File build_windows.ps1  → D:\build\kg-win-eigen\
param(
  [string]$KataGoSrc = "D:\build\katago-src",
  [string]$Deps = "D:\build\deps",
  [string]$Vcvars = "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat",
  [string]$CMakeDir = "$env:LOCALAPPDATA\Android\Sdk\cmake\3.22.1\bin",
  [int]$Jobs = 6
)
$ErrorActionPreference = "Stop"
[System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = "Idle"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$bd = "D:\build\kg-win-eigen"
$cfg = "`"$CMakeDir\cmake.exe`" -S `"$here`" -B `"$bd`" -G Ninja `"-DCMAKE_MAKE_PROGRAM=$CMakeDir\ninja.exe`" -DCMAKE_BUILD_TYPE=Release -DKG_BACKEND=EIGEN `"-DKATAGO_SRC=$KataGoSrc`" `"-DEIGEN_DIR=$Deps\eigen-3.4.0`" `"-DOPENCL_HEADERS=$Deps\OpenCL-Headers`" `"-DZLIB_SRC=$Deps\zlib-1.3.1`" -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl"
$bld = "`"$CMakeDir\ninja.exe`" -C `"$bd`" -j $Jobs"
cmd /c "call `"$Vcvars`" >nul && $cfg && $bld"
if ($LASTEXITCODE -ne 0) { throw "Windows 빌드 실패" }
