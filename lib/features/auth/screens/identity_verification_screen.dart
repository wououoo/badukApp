import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kakao_flutter_sdk/kakao_flutter_sdk.dart';
import '../../../core/theme/app_colors.dart';
import '../../../data/providers/auth_provider.dart';

/// 본인인증 화면
/// - 카카오 유저: 카카오 추가 동의 방식으로 본인인증
/// - Apple 유저: SMS OTP 방식으로 본인인증
class IdentityVerificationScreen extends ConsumerStatefulWidget {
  const IdentityVerificationScreen({super.key});

  @override
  ConsumerState<IdentityVerificationScreen> createState() =>
      _IdentityVerificationScreenState();
}

class _IdentityVerificationScreenState
    extends ConsumerState<IdentityVerificationScreen> {
  bool _isLoading = false;

  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _otpController = TextEditingController();
  bool _otpSent = false;

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _otpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AuthState>(authProvider, (previous, next) {
      if (next.errorMessage != null && next.errorMessage!.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(next.errorMessage!), backgroundColor: AppColors.error),
        );
        ref.read(authProvider.notifier).clearError();
      }
    });

    final authState = ref.watch(authProvider);
    final isAppleUser = authState.isAppleUser;

    if (isAppleUser && authState.verifiedName != null && _nameController.text.isEmpty) {
      _nameController.text = authState.verifiedName!;
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('본인인증'),
        automaticallyImplyLeading: false,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: isAppleUser ? _buildOtpFlow() : _buildKakaoFlow(),
        ),
      ),
    );
  }

  Widget _buildKakaoFlow() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 40),
        Icon(Icons.verified_user_outlined, size: 80, color: AppColors.primary),
        const SizedBox(height: 32),
        const Text('본인인증이 필요합니다', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
        const SizedBox(height: 16),
        Text('대회 참가를 위해 본인인증이 필요합니다.\n카카오 계정을 통해 간편하게 인증해주세요.', style: TextStyle(fontSize: 16, color: AppColors.textSecondary), textAlign: TextAlign.center),
        const SizedBox(height: 48),
        SizedBox(
          height: 52,
          child: ElevatedButton(
            onPressed: _isLoading ? null : _handleKakaoVerify,
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFEE500), foregroundColor: Colors.black87, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: _isLoading
                ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Container(width: 24, height: 24, decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(6)), child: const Icon(Icons.chat_bubble, size: 16, color: Color(0xFFFEE500))),
                    const SizedBox(width: 12),
                    const Text('카카오로 본인인증', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ]),
          ),
        ),
        const SizedBox(height: 32),
        _buildInfoBox(['수집 항목: 이름, 전화번호, 생년월일, 성별', '대회 참가 본인 확인 용도로만 사용됩니다', '카카오 계정에 등록된 정보로 자동 인증됩니다']),
      ],
    );
  }

  Widget _buildOtpFlow() {
    final hasAppleName = ref.read(authProvider).verifiedName != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 40),
        Icon(Icons.sms_outlined, size: 80, color: AppColors.primary),
        const SizedBox(height: 32),
        const Text('본인인증이 필요합니다', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
        const SizedBox(height: 16),
        Text('대회 참가를 위해 본인인증이 필요합니다.\nSMS로 인증번호를 받아주세요.', style: TextStyle(fontSize: 16, color: AppColors.textSecondary), textAlign: TextAlign.center),
        const SizedBox(height: 40),
        TextField(
          controller: _nameController,
          enabled: !_otpSent && !hasAppleName,
          readOnly: hasAppleName,
          decoration: InputDecoration(labelText: '이름', hintText: '실명을 입력해주세요', border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), prefixIcon: const Icon(Icons.person_outline)),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _phoneController,
          enabled: !_otpSent,
          keyboardType: TextInputType.phone,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
          decoration: InputDecoration(labelText: '휴대폰 번호', hintText: '01012345678', border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), prefixIcon: const Icon(Icons.phone_outlined)),
        ),
        const SizedBox(height: 16),
        if (_otpSent) ...[
          TextField(
            controller: _otpController,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            decoration: InputDecoration(labelText: '인증번호', hintText: '6자리 숫자', border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), prefixIcon: const Icon(Icons.lock_outline)),
          ),
          const SizedBox(height: 16),
        ],
        SizedBox(
          height: 52,
          child: ElevatedButton(
            onPressed: _isLoading ? null : (_otpSent ? _handleVerifyOtp : _handleSendOtp),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: _isLoading
                ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(_otpSent ? '인증번호 확인' : '인증번호 받기', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
        ),
        if (_otpSent) ...[
          const SizedBox(height: 12),
          TextButton(onPressed: _isLoading ? null : () => setState(() { _otpSent = false; _otpController.clear(); }), child: const Text('번호 다시 입력')),
        ],
        const SizedBox(height: 32),
        _buildInfoBox(['입력하신 정보는 대회 참가 본인 확인 용도로만 사용됩니다', 'SMS로 받은 6자리 인증번호를 입력해주세요']),
      ],
    );
  }

  Widget _buildInfoBox(List<String> messages) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: AppColors.surfaceVariant, borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: messages.map((text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Icon(Icons.info_outline, size: 18, color: AppColors.textSecondary),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: AppColors.textTertiary))),
          ]),
        )).toList(),
      ),
    );
  }

  Future<void> _handleKakaoVerify() async {
    setState(() => _isLoading = true);
    try {
      OAuthToken token;
      try {
        token = await UserApi.instance.loginWithNewScopes(['name', 'phone_number', 'birthyear', 'birthday', 'gender']);
      } catch (e) {
        if (e.toString().contains('CANCELED') || e.toString().contains('cancelled')) return;
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('카카오 동의에 실패했습니다. 다시 시도해주세요.')));
        return;
      }
      await ref.read(authProvider.notifier).verifyIdentityWithKakaoScopes(kakaoAccessToken: token.accessToken);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleSendOtp() async {
    if (_nameController.text.trim().isEmpty) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('이름을 입력해주세요.'))); return; }
    if (_phoneController.text.trim().length < 10) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('올바른 휴대폰 번호를 입력해주세요.'))); return; }
    setState(() => _isLoading = true);
    try {
      final success = await ref.read(authProvider.notifier).sendOtpForIdentity(_phoneController.text.trim());
      if (success && mounted) { setState(() => _otpSent = true); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('인증번호가 발송되었습니다.'))); }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleVerifyOtp() async {
    if (_otpController.text.trim().length != 6) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('6자리 인증번호를 입력해주세요.'))); return; }
    setState(() => _isLoading = true);
    try {
      await ref.read(authProvider.notifier).verifyOtpForIdentity(phone: _phoneController.text.trim(), otpCode: _otpController.text.trim(), name: _nameController.text.trim());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}
