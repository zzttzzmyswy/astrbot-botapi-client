// lib/screens/chat/slash_suggestion.dart
import 'package:flutter/material.dart';
import '../../design/tokens.dart';

/// 内置斜杠命令(名称 + 说明)。
class SlashCommand {
  final String cmd;
  final String desc;
  const SlashCommand(this.cmd, this.desc);
  IconData get icon => switch (cmd) {
        '/provider' => Icons.hub_outlined,
        '/reset' => Icons.restart_alt_rounded,
        '/help' => Icons.help_outline_rounded,
        _ => Icons.terminal_rounded,
      };
}

class SlashSuggestionPanel extends StatelessWidget {
  final List<SlashCommand> matches;
  final bool isDark;
  final ValueChanged<String> onPick;

  const SlashSuggestionPanel({
    super.key,
    required this.matches,
    required this.isDark,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    final bg = c.surface;
    final fg = c.textPrimary;
    final sub = c.textSecondary;
    final accent = c.primary;
    final div = c.border;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(left: 12, right: 12, bottom: 4),
        constraints: BoxConstraints(
            maxHeight: ((MediaQuery.sizeOf(context).height -
                        MediaQuery.viewInsetsOf(context).bottom) *
                    .36)
                .clamp(64, 216)),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(color: div, width: 0.5),
          boxShadow: AppShadows.card(isDark),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: matches.length,
          separatorBuilder: (_, __) =>
              Divider(height: 1, thickness: 0.5, color: div, indent: 58),
          itemBuilder: (_, i) {
            final c = matches[i];
            return InkWell(
              onTap: () => onPick(c.cmd),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8)),
                    child: Icon(c.icon, size: 16, color: accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        Text(c.cmd,
                            style: TextStyle(
                                color: fg,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                fontFamily: 'monospace')),
                        const SizedBox(height: 1),
                        Text(c.desc,
                            style: TextStyle(color: sub, fontSize: 13)),
                      ])),
                ]),
              ),
            );
          },
        ),
      ),
    );
  }
}
