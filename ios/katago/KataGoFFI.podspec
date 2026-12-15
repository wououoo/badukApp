# KataGo FFI(정적) 를 Runner 에 붙인다. 먼저 build_katago_ios.sh 로 KataGoFFI.xcframework 를 만들 것.
# Podfile 의 target 'Runner' do 안에:  pod 'KataGoFFI', :path => 'katago'
Pod::Spec.new do |s|
  s.name             = 'KataGoFFI'
  s.version          = '1.18.2'
  s.summary          = 'KataGo analysis engine (static, FFI) for 바둑패스'
  s.homepage         = 'https://github.com/lightvector/KataGo'
  s.license          = { :type => 'MIT' }
  s.author           = { 'KataGo' => 'lightvector' }
  s.source           = { :path => '.' }
  s.platform         = :ios, '15.0'
  s.vendored_frameworks = 'KataGoFFI.xcframework'
  s.frameworks       = 'Metal', 'MetalPerformanceShaders', 'MetalPerformanceShadersGraph', 'Foundation'
  s.libraries        = 'c++'
  # Dart 쪽은 DynamicLibrary.process() 로 kg_* 를 찾는다 → 아무도 부르지 않는 심볼이 링크 때 버려지지 않게 통째로 넣고,
  # 릴리스 strip 때 전역 심볼이 지워지지 않게 한다.
  # -force_load 만으로는 dead code stripping 이 kg_* 를 지운다 → -u 로 꼭 남길 심볼을 지정한다.
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "${PODS_ROOT}/../katago/KataGoFFI.xcframework/ios-arm64/libkatago_ffi.a" -Wl,-u,_kg_start -Wl,-u,_kg_send -Wl,-u,_kg_close_input -Wl,-u,_kg_running -Wl,-u,_kg_wait -Wl,-u,_kg_free -Wl,-u,_kg_backend -Wl,-u,_kg_version',
    'STRIP_STYLE' => 'non-global',
  }
end
