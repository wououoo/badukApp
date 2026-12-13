import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// 앱 공통 확인 창. 둥근 모서리, 가운데 제목·본문, 아래에 같은 크기 버튼 두 개.
/// 왼쪽 = 취소(연한 회색 채움), 오른쪽 = 주 동작(주색, 위험하면 빨강).
class AppDialog extends StatelessWidget {
  const AppDialog({
    super.key,
    required this.title,
    this.message,
    this.content,
    this.cancelText = '취소',
    this.okText = '확인',
    this.danger = false,
    this.onOk,
    this.onCancel,
    this.single = false,
    this.okSecondary = false,
  });

  final String title;
  final String? message;
  final Widget? content;
  final String cancelText;
  final String okText;
  final bool danger;

  /// null 이면 true 를 돌려주며 닫는다.
  final VoidCallback? onOk;
  final VoidCallback? onCancel;

  /// 버튼 하나만(알림용).
  final bool single;

  /// 오른쪽(유일한) 버튼을 연한 채움으로(고르기 창의 취소)
  final bool okSecondary;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                textAlign: TextAlign.center,
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            if (message != null) ...[
              const SizedBox(height: 10),
              Text(message!,
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: AppColors.secondaryDark, height: 1.45)),
            ],
            if (content != null) ...[
              const SizedBox(height: 14),
              Flexible(child: SingleChildScrollView(child: content!)),
            ],
            const SizedBox(height: 20),
            AppDialogButtons(
              cancelText: single ? null : cancelText,
              okText: okText,
              danger: danger,
              secondary: okSecondary,
              onCancel: onCancel ?? () => Navigator.pop(context, false),
              onOk: onOk ?? () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
  }
}

/// 창 아래 버튼 줄. 다른 곳에서도 같은 모양으로 쓴다.
class AppDialogButtons extends StatelessWidget {
  const AppDialogButtons({
    super.key,
    this.cancelText,
    required this.okText,
    this.danger = false,
    this.onCancel,
    this.onOk,
    this.secondary = false,
  });

  final bool secondary;
  final String? cancelText;
  final String okText;
  final bool danger;
  final VoidCallback? onCancel;
  final VoidCallback? onOk;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    return Row(
      children: [
        if (cancelText != null) ...[
          Expanded(
            child: SizedBox(
              height: 48,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.statusClosedBg,
                  foregroundColor: AppColors.statusClosedText,
                  shape: shape,
                ),
                onPressed: onCancel,
                child: Text(cancelText!),
              ),
            ),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: SizedBox(
            height: 48,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: secondary ? AppColors.statusClosedBg : (danger ? AppColors.error : AppColors.primary),
                foregroundColor: secondary ? AppColors.statusClosedText : AppColors.textOnPrimary,
                shape: shape,
              ),
              onPressed: onOk,
              child: Text(okText),
            ),
          ),
        ),
      ],
    );
  }
}

/// 예/아니요 확인. 확인이면 true.
Future<bool> showConfirm(
  BuildContext context, {
  required String title,
  String? message,
  String okText = '확인',
  String cancelText = '취소',
  bool danger = false,
  bool barrierDismissible = true,
}) async {
  final r = await showDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (_) => AppDialog(
      title: title,
      message: message,
      okText: okText,
      cancelText: cancelText,
      danger: danger,
    ),
  );
  return r == true;
}

/// 버튼 하나짜리 알림.
Future<void> showNotice(BuildContext context, {required String title, String? message, String okText = '확인'}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AppDialog(title: title, message: message, okText: okText, single: true),
  );
}

/// 공통 버튼 모양: 주 = 채움, 보조 = 연한 채움.
ButtonStyle appPrimaryButton({bool danger = false}) => FilledButton.styleFrom(
      backgroundColor: danger ? AppColors.error : AppColors.primary,
      foregroundColor: AppColors.textOnPrimary,
      minimumSize: const Size(0, 48),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

ButtonStyle appSecondaryButton() => FilledButton.styleFrom(
      backgroundColor: AppColors.statusClosedBg,
      foregroundColor: AppColors.statusClosedText,
      minimumSize: const Size(0, 48),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

/// 여러 갈래 중 하나 고르기: 같은 폭 버튼을 세로로(첫 줄 = 주 동작), 아래에 취소. 고른 번호, 취소면 null
Future<int?> showChoices(
  BuildContext context, {
  required String title,
  String? message,
  required List<String> choices,
  String cancelText = '취소',
}) {
  return showDialog<int>(
    context: context,
    builder: (ctx) => AppDialog(
      title: title,
      message: message,
      single: true,
      okSecondary: true,
      okText: cancelText,
      onOk: () => Navigator.pop(ctx),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < choices.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          FilledButton(
            style: appPrimaryButton(),
            onPressed: () => Navigator.pop(ctx, i),
            child: Text(choices[i]),
          ),
        ],
      ]),
    ),
  );
}
