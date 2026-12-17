import 'package:flutter/material.dart';
import '../../../design/tokens.dart';

/// 同一段内的思考和工具各自持有展开状态，收起时只构建最新摘要。
class ActivityGroup extends StatefulWidget {
  final List<String> entries;
  final bool tools;
  final bool streaming;

  const ActivityGroup({
    super.key,
    required this.entries,
    this.tools = false,
    this.streaming = false,
  });

  @override
  State<ActivityGroup> createState() => _ActivityGroupState();
}

class _ActivityGroupState extends State<ActivityGroup>
    with SingleTickerProviderStateMixin {
  bool _open = false;
  AnimationController? _pulse;

  @override
  void initState() {
    super.initState();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant ActivityGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streaming != widget.streaming) _syncPulse();
  }

  void _syncPulse() {
    if (widget.streaming) {
      _pulse ??= AnimationController(
          vsync: this, duration: const Duration(milliseconds: 1000));
      _pulse!.repeat(reverse: true);
    } else {
      _pulse?.stop();
    }
  }

  @override
  void dispose() {
    _pulse?.dispose();
    super.dispose();
  }

  String _summary(String text) {
    // 先限制预览长度，避免每个流式增量都排版完整长文或切开 emoji。
    text = text.trimLeft();
    final prefix = text.characters.take(96).toString();
    final truncated = prefix.length < text.length;
    text = prefix;
    if (widget.tools) {
      text = text
          .replaceFirst(RegExp(r'^\s*(?:🔨\s*)?(?:调用工具\s*[:：]\s*)?'), '')
          .replaceFirst(RegExp(r'\s*📎\s*返回结果\s*[:：]\s*'), ' · ');
    }
    final compact = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (compact.isEmpty) return '暂无内容';
    return truncated ? '$compact…' : compact;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final accent = widget.tools ? c.tool : c.primary;
    final title = widget.tools ? '工具调用' : (widget.streaming ? '正在思考' : '思考过程');
    final entries = widget.entries;
    final radius = BorderRadius.circular(AppRadius.lg);
    Widget icon = Icon(
        widget.tools ? Icons.extension_outlined : Icons.auto_awesome_rounded,
        size: 18,
        color: accent);
    if (widget.streaming && _pulse != null) {
      icon = FadeTransition(
          opacity: Tween(begin: 0.3, end: 1.0).animate(_pulse!), child: icon);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.xl3, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: Material(
              color:
                  widget.tools ? c.tool.withValues(alpha: 0.08) : c.primarySoft,
              borderRadius: radius,
              child: InkWell(
                borderRadius: radius,
                onTap: () => setState(() => _open = !_open),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  child: Row(children: [
                    icon,
                    const SizedBox(width: 9),
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('$title · ${entries.length} 条',
                            style: TextStyle(
                                color: accent,
                                fontSize: 13,
                                fontWeight: FontWeight.w600)),
                        if (!_open) ...[
                          const SizedBox(height: 2),
                          Text(_summary(entries.last),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 13)),
                        ],
                      ],
                    )),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: AppMotion.fast,
                        child: Icon(Icons.expand_more_rounded,
                            color: accent, size: 18)),
                  ]),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: AppMotion.normal,
            curve: AppMotion.curve,
            alignment: Alignment.topLeft,
            child: _open
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        for (final text in entries)
                          Container(
                            margin: const EdgeInsets.only(top: 8, left: 10),
                            padding: const EdgeInsets.only(left: 12),
                            decoration: BoxDecoration(
                              border: Border(
                                  left: BorderSide(
                                      color: accent.withValues(alpha: .35),
                                      width: 2)),
                            ),
                            child: SelectableText(text,
                                style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 14,
                                    height: 1.55)),
                          ),
                      ])
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
