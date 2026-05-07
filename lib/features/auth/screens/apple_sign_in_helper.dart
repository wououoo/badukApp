import 'package:flutter/foundation.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

/// 모바일용 Apple Sign In 헬퍼
/// Apple은 최초 로그인 시에만 이름/이메일을 제공하므로 반드시 캡처해야 함
Future<Map<String, String>?> performAppleSignIn() async {
  final credential = await SignInWithApple.getAppleIDCredential(
    scopes: [
      AppleIDAuthorizationScopes.email,
      AppleIDAuthorizationScopes.fullName,
    ],
  );

  final identityToken = credential.identityToken;
  if (identityToken == null) return null;

  final givenName = credential.givenName ?? '';
  final familyName = credential.familyName ?? '';
  final fullName = '$familyName$givenName'.trim();
  final email = credential.email ?? '';

  debugPrint('[Apple] fullName=$fullName, email=$email');

  return {
    'identityToken': identityToken,
    'userIdentifier': credential.userIdentifier ?? '',
    'authorizationCode': credential.authorizationCode ?? '',
    'fullName': fullName,
    'email': email,
  };
}
