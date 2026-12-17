// lib/screens/chat/bubbles/image_bubble.dart
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../design/tokens.dart';
import '../../../models/message.dart';
import '../../../providers/chat_provider.dart';

class UploadBadge extends StatelessWidget {
  final double progress;
  const UploadBadge({super.key, required this.progress});

  @override
  Widget build(BuildContext context) {
    final pct = (progress.clamp(0.0, 1.0) * 100).round();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(
            value: progress > 0 ? progress : null,
            strokeWidth: 3,
            valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            backgroundColor: Colors.white.withValues(alpha: 0.25),
          )),
      const SizedBox(height: 4),
      Text('$pct%',
          style: const TextStyle(
              color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
    ]);
  }
}

class ImageBubble extends ConsumerStatefulWidget {
  final LocalMessage m;
  final double bw;
  final bool isMe;
  const ImageBubble(
      {required this.m, required this.bw, required this.isMe, super.key});
  @override
  ConsumerState<ImageBubble> createState() => _ImageBubbleState();
}

class _ImageBubbleState extends ConsumerState<ImageBubble> {
  final _heroTag = Object();
  String? _downloaded;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final lp = widget.m.localPath ?? '';
    if (lp.isNotEmpty) {
      _downloaded = lp;
    }
  }

  @override
  void didUpdateWidget(covariant ImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    final m = widget.m;
    if (oldWidget.m.createdAt != m.createdAt ||
        oldWidget.m.attachmentId != m.attachmentId ||
        oldWidget.m.localPath != m.localPath) {
      final path = m.localPath;
      _downloaded = path == null || path.isEmpty ? null : path;
      _loading = false;
    }
  }

  Future<void> _tryDownload() async {
    if (_downloaded != null || _loading) return;
    setState(() => _loading = true);
    final url = widget.m.attachmentId ?? '';
    if (url.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final path = await ref.read(chatProvider.notifier).downloadMedia(url);
    if (!mounted || widget.m.attachmentId != url) return;
    if (path != null) {
      setState(() {
        _downloaded = path;
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
    }
  }

  void _openFullScreen() {
    final path = _downloaded;
    if (path == null) {
      _tryDownload();
      return;
    }
    Navigator.of(context).push(PageRouteBuilder(
      opaque: false,
      barrierColor: Colors.black87,
      barrierDismissible: true,
      pageBuilder: (_, __, ___) =>
          _FullScreenImage(path: path, heroTag: _heroTag),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final w = (widget.bw * 0.80).clamp(160.0, 280.0);
    final uploading = widget.m.status == MessageStatus.uploading;
    final prog = widget.m.uploadProgress ?? 0;
    final radius = BorderRadius.circular(AppRadius.xl);
    if (_downloaded != null && widget.m.status != MessageStatus.error) {
      return GestureDetector(
        onTap: uploading ? null : _openFullScreen,
        child: Hero(
          tag: _heroTag,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: c.bubbleOtherBorder, width: 0.8),
            ),
            child: ClipRRect(
              borderRadius: radius,
              child: Stack(children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: w * 1.4),
                  child: Image.file(File(_downloaded!),
                      width: w,
                      fit: BoxFit.cover,
                      frameBuilder: (_, child, frame, sync) =>
                          frame == null && !sync
                              ? _placeholder(
                                  c,
                                  w,
                                  const Center(
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2)))
                              : child,
                      errorBuilder: (_, __, ___) => _placeholder(
                          c,
                          w,
                          Icon(Icons.broken_image_outlined,
                              size: 36, color: c.textTertiary))),
                ),
                if (uploading)
                  Positioned.fill(
                      child: Container(
                          color: Colors.black.withValues(alpha: 0.45),
                          child: Center(child: UploadBadge(progress: prog)))),
              ]),
            ),
          ),
        ),
      );
    }
    final errored = widget.m.status == MessageStatus.error;
    Widget inner;
    if (errored) {
      inner = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => ref.read(chatProvider.notifier).retryMediaSend(
              widget.m.createdAt,
              'image',
              widget.m.localPath,
              widget.m.content),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(fit: StackFit.expand, children: [
              if (_downloaded != null)
                Image.file(File(_downloaded!),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink()),
              ColoredBox(color: c.surface.withValues(alpha: 0.82)),
              Center(
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.refresh_rounded, color: c.error, size: 26),
                        const SizedBox(height: 4),
                        Text('发送失败，点击重试',
                            style: TextStyle(
                                color: c.error,
                                fontWeight: FontWeight.w600,
                                fontSize: 13)),
                      ]))),
            ]),
          ));
    } else if (uploading) {
      inner = Center(
          child: DecoratedBox(
              decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(AppRadius.md)),
              child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: UploadBadge(progress: prog))));
    } else if (_loading) {
      inner = Center(
          child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(c.primary))));
    } else {
      inner = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _tryDownload,
          child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.image_outlined, size: 36, color: c.textTertiary),
            const SizedBox(height: 6),
            Text('点击加载图片',
                style: TextStyle(color: c.textSecondary, fontSize: 12.5)),
          ])));
    }
    return _placeholder(c, w, inner);
  }

  Widget _placeholder(AppColors c, double w, Widget child) => Container(
        width: w,
        height: w * 0.66,
        decoration: BoxDecoration(
          color: c.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(color: c.bubbleOtherBorder, width: 0.8),
        ),
        child: child,
      );
}

class _FullScreenImage extends StatelessWidget {
  final String path;
  final Object heroTag;
  const _FullScreenImage({required this.path, required this.heroTag});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.transparent,
        body: GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Center(
            child: InteractiveViewer(
              maxScale: 5.0,
              child: Hero(tag: heroTag, child: Image.file(File(path))),
            ),
          ),
        ),
      );
}
