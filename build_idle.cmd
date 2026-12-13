@echo off
rem Build at low priority so BadukLab stays fast (2026-12-13). Children inherit. Usage: build_idle.cmd testNN
cd /d %~dp0
set PATH=C:\Users\uset\AppData\Local\Android\Sdk\cmake\3.22.1\bin;%PATH%
start "" /low /wait /b cmd /c flutter build apk --release --obfuscate --split-debug-info=C:\Users\uset\baduk_app_symbols\symbols_%1 ^> build_%1.log 2^>^&1
