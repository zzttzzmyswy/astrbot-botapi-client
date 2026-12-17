// lib/screens/chat/input_bar.dart
import 'dart:math';
import 'package:flutter/material.dart';
import '../../design/tokens.dart';
import 'slash_suggestion.dart';

class ChatInputBar extends StatelessWidget {
  final VoidCallback send;
  final VoidCallback showAttachment;
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isDark;
  final bool hasText;
  final bool attachOpen;
  final VoidCallback onVoiceStart;
  final void Function(double dy) onVoiceMove;
  final VoidCallback onVoiceEnd;
  final VoidCallback? onVoiceCancel;
  final List<SlashCommand> slashMatches;
  final ValueChanged<String> onPickSlash;

  const ChatInputBar({
    super.key,
    required this.send,
    required this.showAttachment,
    required this.controller,
    required this.focusNode,
    required this.isDark,
    required this.hasText,
    this.attachOpen = false,
    required this.onVoiceStart,
    required this.onVoiceMove,
    required this.onVoiceEnd,
    this.onVoiceCancel,
    this.slashMatches = const [],
    required this.onPickSlash,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    final pad = MediaQuery.of(context).padding;
    final keyVisible = MediaQuery.of(context).viewInsets.bottom > 0;

    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (slashMatches.isNotEmpty)
        SlashSuggestionPanel(
            matches: slashMatches, isDark: isDark, onPick: onPickSlash),
      Container(
        margin:
            EdgeInsets.fromLTRB(12, 6, 12, 12 + (keyVisible ? 0 : pad.bottom)),
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(30),
            boxShadow: AppShadows.card(isDark),
            border: Border.all(color: c.border)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _RoundButton(
            tooltip: attachOpen ? '收起' : '附件',
            onTap: showAttachment,
            bg: attachOpen ? c.primarySoft : c.surfaceMuted,
            child: AnimatedRotation(
              turns: attachOpen ? 0.125 : 0,
              duration: AppMotion.normal,
              curve: AppMotion.curve,
              child: Icon(Icons.add_rounded,
                  color: attachOpen ? c.primary : c.textSecondary, size: 26),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
              child: Container(
            constraints: const BoxConstraints(minHeight: 48, maxHeight: 140),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(24),
            ),
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              maxLines: null,
              textCapitalization: TextCapitalization.sentences,
              cursorColor: c.primary,
              style:
                  TextStyle(color: c.textPrimary, fontSize: 16, height: 1.35),
              decoration: InputDecoration(
                hintText: '输入消息或 / 指令',
                hintStyle: TextStyle(color: c.textTertiary, fontSize: 15.5),
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                isCollapsed: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
              ),
            ),
          )),
          const SizedBox(width: 4),
          AnimatedSwitcher(
            duration: AppMotion.normal,
            switchInCurve: AppMotion.curve,
            transitionBuilder: (child, animation) =>
                ScaleTransition(scale: animation, child: child),
            child: hasText
                ? _RoundButton(
                    key: const ValueKey('send'),
                    tooltip: '发送',
                    onTap: send,
                    gradient: c.bubbleMineGradient,
                    shadow: AppShadows.mine(c.bubbleMineGradient[1]),
                    child: Icon(Icons.arrow_upward_rounded,
                        color: c.bubbleMineText, size: 22),
                  )
                : GestureDetector(
                    key: const ValueKey('mic'),
                    behavior: HitTestBehavior.opaque,
                    onLongPressStart: (_) => onVoiceStart(),
                    onLongPressMoveUpdate: (d) =>
                        onVoiceMove(d.localPosition.dy),
                    onLongPressEnd: (_) => onVoiceEnd(),
                    onLongPressCancel: onVoiceCancel,
                    // 不能用 Tooltip：它自带长按识别器，会抢赢手势竞技场，
                    // 只弹提示而不触发 onLongPressStart（录音失效）。
                    child: Semantics(
                      label: '按住说话',
                      button: true,
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: c.primarySoft),
                        child: Icon(Icons.mic_none_rounded,
                            color: c.primary, size: 24),
                      ),
                    ),
                  ),
          ),
        ]),
      ),
    ]);
  }
}

class _RoundButton extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;
  final String tooltip;
  final Color? bg;
  final List<Color>? gradient;
  final List<BoxShadow>? shadow;

  const _RoundButton({
    super.key,
    required this.onTap,
    required this.child,
    required this.tooltip,
    this.bg,
    this.gradient,
    this.shadow,
  });

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: gradient == null ? bg : null,
            gradient: gradient == null
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: gradient!,
                    transform: const GradientRotation(pi / 8)),
            boxShadow: shadow,
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child:
                  SizedBox(width: 48, height: 48, child: Center(child: child)),
            ),
          ),
        ),
      );
}
