import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// macOS에서 카카오 OAuth를 브라우저로 처리
/// 카카오 SDK가 macOS를 지원하지 않으므로 REST API OAuth 사용
class KakaoOAuthMacOS {
  static const String _restApiKey = '5278c07b52550581ea0ac2f32e588952';
  static const int _port = 5000;
  static const String _redirectUri = 'http://localhost:$_port/login/kakao/callback';

  /// 카카오 로그인 실행 → accessToken 반환
  static Future<String?> login() async {
    HttpServer? server;

    try {
      // 1. 로컬 HTTP 서버 시작
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
      debugPrint('[KakaoOAuth] 로컬 서버 시작: $_port');

      // 2. 브라우저에서 카카오 인증 페이지 열기
      final authUrl = Uri.parse(
        'https://kauth.kakao.com/oauth/authorize'
        '?client_id=$_restApiKey'
        '&redirect_uri=$_redirectUri'
        '&response_type=code'
        '&prompt=login',
      );

      await launchUrl(authUrl, mode: LaunchMode.externalApplication);

      // 3. /login/kakao/callback 경로로 오는 콜백 대기
      final completer = Completer<HttpRequest>();
      final subscription = server.listen((request) {
        if (request.uri.path == '/login/kakao/callback') {
          completer.complete(request);
        } else {
          // 다른 경로 요청은 무시
          request.response
            ..statusCode = 404
            ..close();
        }
      });

      final request = await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw TimeoutException('카카오 로그인 시간 초과'),
      );
      await subscription.cancel();

      final code = request.uri.queryParameters['code'];
      final error = request.uri.queryParameters['error'];

      if (error != null || code == null) {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write(_buildHtmlResponse(false, error ?? '인증 코드를 받지 못했습니다'))
          ..close();
        return null;
      }

      // 성공 응답 (브라우저에 표시)
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(_buildHtmlResponse(true, null))
        ..close();

      debugPrint('[KakaoOAuth] 인증 코드 수신');

      // 4. authorization code → access token 교환
      final tokenUrl = Uri.parse('https://kauth.kakao.com/oauth/token');
      final httpClient = HttpClient();
      final tokenRequest = await httpClient.postUrl(tokenUrl);
      tokenRequest.headers.contentType = ContentType('application', 'x-www-form-urlencoded');

      final body = 'grant_type=authorization_code'
          '&client_id=$_restApiKey'
          '&redirect_uri=$_redirectUri'
          '&code=$code';
      tokenRequest.write(body);

      final tokenResponse = await tokenRequest.close();
      final responseBody = await tokenResponse.transform(utf8.decoder).join();
      final tokenData = jsonDecode(responseBody) as Map<String, dynamic>;

      httpClient.close();

      if (tokenData.containsKey('access_token')) {
        debugPrint('[KakaoOAuth] 토큰 발급 성공');
        return tokenData['access_token'] as String;
      } else {
        debugPrint('[KakaoOAuth] 토큰 발급 실패: $responseBody');
        return null;
      }
    } catch (e) {
      debugPrint('[KakaoOAuth] 에러: $e');
      return null;
    } finally {
      await server?.close();
    }
  }

  static String _buildHtmlResponse(bool success, String? error) {
    if (success) {
      return '''
<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>로그인 완료</title></head>
<body style="display:flex;justify-content:center;align-items:center;height:100vh;font-family:-apple-system,sans-serif;background:#f5f5f5;">
<div style="text-align:center;padding:40px;background:white;border-radius:16px;box-shadow:0 2px 10px rgba(0,0,0,0.1);">
<h2>카카오 로그인 완료</h2>
<p style="color:#666;">이 창을 닫고 앱으로 돌아가주세요.</p>
</div>
</body>
</html>''';
    } else {
      return '''
<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>로그인 실패</title></head>
<body style="display:flex;justify-content:center;align-items:center;height:100vh;font-family:-apple-system,sans-serif;background:#f5f5f5;">
<div style="text-align:center;padding:40px;background:white;border-radius:16px;box-shadow:0 2px 10px rgba(0,0,0,0.1);">
<h2>로그인 실패</h2>
<p style="color:#666;">$error</p>
</div>
</body>
</html>''';
    }
  }
}
