import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:record/record.dart';
import '../design/tokens.dart';
import '../design/orbit_mark.dart';
import '../providers/audio_provider.dart';
import '../providers/chat_provider.dart';
import '../services/audio_playback_service.dart';
import '../services/audio_service.dart';
import '../providers/platform_providers.dart';
import '../models/botapi_event.dart';
import '../models/message.dart';
import '../util/mime.dart';
import '../widgets/attachment_panel.dart';
import '../widgets/account_drawer.dart';
import '../services/account_store.dart' show kNoAccount;
import 'account_editor_screen.dart';
import 'chat/app_bar.dart';
import 'chat/input_bar.dart';
import 'chat/voice_overlay.dart';
import 'chat/scroll_thumb.dart';
import 'chat/date_divider.dart';
import 'chat/slash_suggestion.dart';
import 'chat/bubbles/message_bubble.dart';
import 'chat/message_grouping.dart';
import 'chat/bubbles/streaming_bubble.dart';
import 'chat/bubbles/activity_group.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});
  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _scrollCtrl = ScrollController();
  final _inputCtrl = TextEditingController();
  final _focusNode = FocusNode();
  ChatState _state = const ChatState();

  static const List<SlashCommand> _slashCommands = [
    SlashCommand('/provider', '显示、切换后端大模型供应商'),
    SlashCommand('/reset', '清空会话上下文'),
    SlashCommand('/help', '显示详细的帮助指令'),
  ];

  List<SlashCommand> get _slashMatches {
    final t = _inputCtrl.text;
    if (!t.startsWith('/') || t.contains(' ')) return const [];
    return _slashCommands.where((c) => c.cmd.startsWith(t)).toList();
  }

  void _pickSlashCommand(String cmd) {
    _inputCtrl.text = cmd;
    _inputCtrl.selection = TextSelection.collapsed(offset: cmd.length);
    _focusNode.requestFocus();
  }

  static const double _maxChatWidth = 840;
  double _w = 360;
  int _lastLen = 0;
  List<({int start, int time})> _rows = const [];
  ConnState _lastConn = ConnState.disconnected;
  List<LocalMessage> _lastMessages = const [];
  bool _initSync = true;
  bool _atBottom = true;
  bool _showAttach = false;
  bool _pinBottomOnResize = false;
  bool _loadingMore = false;
  bool _noMoreHistory = false;
  bool _firstLoad = true;
  bool _streamingActive = false;
  bool _streamingThinkingActive = false;
  bool _loadingHistory = false;
  double _preLoadPixels = 0;
  double _preLoadMaxExtent = 0;
  bool _scrollBarVisible = false;
  bool _draggingThumb = false;
  double _scrollFraction = 0;
  Timer? _scrollBarHideTimer;
  double _bottomPad = 0;
  bool _isDark = false;

  // Voice recording state
  bool _recording = false;
  double _recAmplitude = 0;
  bool _recCancel = false;
  late final AudioService _audioService;
  StreamSubscription<Amplitude>? _recSub;

  @override
  void initState() {
    super.initState();
    _audioService = AudioService(ref.read(permissionProvider));
    _scrollCtrl.addListener(() {
      if (!_scrollCtrl.hasClients) return;
      final pos = _scrollCtrl.position;
      final at = pos.pixels >= pos.maxScrollExtent - 100;
      if (at != _atBottom) setState(() => _atBottom = at);
      _onUserScroll();
    });
    _inputCtrl.addListener(() => setState(() {}));
    Future.microtask(() {
      ref.read(chatProvider.notifier).connect();
      ref
          .read(chatProvider.notifier)
          .attachPlayback(ref.read(audioPlaybackProvider.notifier));
      () async {
        final ka = ref.read(keepAliveProvider);
        await ka.init();
        await ka.start();
      }();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bottomPad = MediaQuery.of(context).padding.bottom;
    _isDark = Theme.of(context).brightness == Brightness.dark;
  }

  @override
  Widget build(BuildContext context) {
    final viewBottom = MediaQuery.of(context).viewInsets.bottom;
    if (viewBottom > 0 && _atBottom && _scrollCtrl.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients &&
            _scrollCtrl.position.maxScrollExtent > 0) {
          _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
        }
      });
    }

    if (_initSync) {
      _initSync = false;
      final s = ref.read(chatProvider);
      _state = s;
      _lastLen = s.messages.length;
      _lastConn = s.connectionState;
      _lastMessages = s.messages;
      _rows = _indexRows(s);
      _streamingActive = s.streamingText?.isNotEmpty == true;
      _streamingThinkingActive = s.streamingThinking?.isNotEmpty == true;
    }
    ref.listen(chatProvider, (_, n) {
      final streamingToggled =
          (n.streamingText?.isNotEmpty == true) != _streamingActive;
      final thinkingToggled =
          (n.streamingThinking?.isNotEmpty == true) != _streamingThinkingActive;
      final needsRebuild = n.messages.length != _lastLen ||
          n.connectionState != _lastConn ||
          n.errorMessage != _state.errorMessage ||
          n.autoPlayVoice != _state.autoPlayVoice ||
          n.currentAccountId != _state.currentAccountId ||
          n.currentAccountName != _state.currentAccountName ||
          n.currentSessionId != _state.currentSessionId ||
          !identical(n.sessions, _state.sessions) ||
          streamingToggled ||
          thinkingToggled ||
          !identical(n.messages, _lastMessages);

      final prevLen = _lastLen;
      _streamingActive = n.streamingText?.isNotEmpty == true;
      _streamingThinkingActive = n.streamingThinking?.isNotEmpty == true;
      _lastConn = n.connectionState;
      if (thinkingToggled || !identical(n.messages, _lastMessages)) {
        _rows = _indexRows(n);
        _lastMessages = n.messages;
      }
      if (n.messages.length < _lastLen) _noMoreHistory = false;
      _lastLen = n.messages.length;

      if (!needsRebuild) {
        _state = n;
        return;
      }

      final wasAtBottom = _atBottom;
      final isFirst = _firstLoad && n.messages.isNotEmpty;
      final grew = n.messages.length > prevLen;
      final historyLoad = _loadingHistory && grew;
      if (_firstLoad && n.messages.isNotEmpty) _firstLoad = false;
      _state = n;
      setState(() {});
      if (historyLoad) {
        _loadingHistory = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_scrollCtrl.hasClients) return;
          final maxExtent = _scrollCtrl.position.maxScrollExtent;
          final target = (_preLoadPixels + (maxExtent - _preLoadMaxExtent))
              .clamp(0.0, maxExtent);
          _scrollCtrl.jumpTo(target);
        });
      } else if (isFirst || grew || (wasAtBottom && n.streamingText != null)) {
        if (isFirst) {
          _settleToBottom();
        } else {
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _scrollToEnd(jump: grew));
        }
      }
    });

    final w = MediaQuery.of(context).size.width;
    _w = w.clamp(0, _maxChatWidth);
    final isDark = _isDark;
    final conn = _state.connectionState == ConnState.connected;
    final n = _rows.length + (_streamingActive ? 1 : 0);
    final slashMatches = _slashMatches;
    final noAccount = _state.currentAccountId == kNoAccount;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      drawer: const AccountDrawer(),
      backgroundColor: AppColors.forDark(isDark).background,
      appBar: ChatAppBar(
        connected: conn,
        isDark: isDark,
        error: _state.errorMessage,
        accountName: _state.currentAccountName,
        sessionName: noAccount ? 'Bot 助手' : _state.currentSessionName,
        streaming: _state.streamingText?.isNotEmpty == true,
        reconnecting: _state.connectionState == ConnState.reconnecting,
        autoPlay: _state.autoPlayVoice,
        onToggleAutoPlay: () => ref
            .read(chatProvider.notifier)
            .setAutoPlayVoice(!_state.autoPlayVoice),
      ),
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxChatWidth),
              child: Column(children: [
                AnimatedSize(
                  duration: AppMotion.normal,
                  curve: AppMotion.curve,
                  child: (_state.connectionState == ConnState.disconnected &&
                          _state.errorMessage != null &&
                          !noAccount)
                      ? _ConnBanner(
                          isDark: isDark,
                          message: _state.errorMessage!,
                          onRetry: () =>
                              ref.read(chatProvider.notifier).connect())
                      : const SizedBox(width: double.infinity),
                ),
                Expanded(
                    child: noAccount
                        ? _NoAccount(isDark: isDark, onAdd: _addAccount)
                        : n == 0
                            ? _EmptyChat(
                                isDark: isDark,
                                accountName: _state.currentAccountName,
                                sessionName: _state.currentSessionName,
                                commands: slashMatches.isEmpty
                                    ? _slashCommands
                                    : const [],
                                onPick: _pickSlashCommand)
                            : Stack(children: [
                                NotificationListener<ScrollMetricsNotification>(
                                  onNotification: (_) {
                                    if (_pinBottomOnResize &&
                                        _scrollCtrl.hasClients) {
                                      final pos = _scrollCtrl.position;
                                      if (pos.maxScrollExtent > 0) {
                                        _scrollCtrl.jumpTo(pos.maxScrollExtent);
                                      }
                                    }
                                    return false;
                                  },
                                  child: NotificationListener<
                                      ScrollEndNotification>(
                                    onNotification: (_) {
                                      _maybeLoadMore();
                                      return false;
                                    },
                                    child: CustomScrollView(
                                      controller: _scrollCtrl,
                                      physics: const BouncingScrollPhysics(),
                                      slivers: [
                                        if (_loadingMore)
                                          const SliverToBoxAdapter(
                                              child: SizedBox(
                                                  height: 36,
                                                  child: Center(
                                                      child: SizedBox(
                                                          width: 20,
                                                          height: 20,
                                                          child:
                                                              CircularProgressIndicator(
                                                                  strokeWidth:
                                                                      2))))),
                                        const SliverPadding(
                                            padding: EdgeInsets.only(top: 12)),
                                        SliverList(
                                          delegate: SliverChildBuilderDelegate(
                                            (ctx, i) => RepaintBoundary(
                                                child: _item(i)),
                                            childCount: n,
                                          ),
                                        ),
                                        SliverPadding(
                                            padding: EdgeInsets.only(
                                                bottom: 16 + _bottomPad)),
                                      ],
                                    ),
                                  ),
                                ),
                                if (!_atBottom && n > 0)
                                  Positioned(
                                      right: 14,
                                      bottom: 12,
                                      child: _FAB(
                                          isDark: isDark,
                                          onTap: _jumpToBottom)),
                                if (n > 0 &&
                                    (_scrollBarVisible || _draggingThumb))
                                  ScrollThumbOverlay(
                                    fraction: _scrollFraction,
                                    isDark: isDark,
                                    dateLabel: _dateAtFraction(),
                                    showDate: _draggingThumb,
                                    onDrag: _onThumbDrag,
                                    onDragEnd: _onThumbDragEnd,
                                  ),
                              ])),
                if (_recording)
                  VoiceOverlay(
                      amplitude: _recAmplitude,
                      isCancel: _recCancel,
                      isDark: isDark),
                AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeInOut,
                    child: _showAttach
                        ? AttachmentPanel(
                            onClose: () => setState(() => _showAttach = false),
                            onPickImage: _sendImage,
                            onPickFile: _sendFile,
                          )
                        : const SizedBox.shrink()),
                ChatInputBar(
                  send: _send,
                  controller: _inputCtrl,
                  focusNode: _focusNode,
                  isDark: isDark,
                  hasText: _inputCtrl.text.trim().isNotEmpty,
                  attachOpen: _showAttach,
                  showAttachment: _toggleAttach,
                  slashMatches: slashMatches,
                  onPickSlash: _pickSlashCommand,
                  onVoiceStart: _startVoice,
                  onVoiceMove: _voiceMove,
                  onVoiceEnd: _endVoice,
                  onVoiceCancel: _cancelVoiceGesture,
                ),
              ]))),
    );
  }

  void _scrollToEnd({bool jump = false}) {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.maxScrollExtent <= 0) return;
    if (jump) {
      _scrollCtrl.jumpTo(pos.maxScrollExtent);
    } else {
      _scrollCtrl.animateTo(pos.maxScrollExtent,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  void _jumpToBottom() => _settleToBottom();

  void _settleToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _settleStep(0));
  }

  void _settleStep(int n) {
    if (!mounted || !_scrollCtrl.hasClients || n > 8) return;
    final pos = _scrollCtrl.position;
    if (pos.maxScrollExtent <= 0) return;
    final prevExtent = pos.maxScrollExtent;
    _scrollCtrl.jumpTo(pos.maxScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final p = _scrollCtrl.position;
      if (p.maxScrollExtent > prevExtent + 1) _settleStep(n + 1);
    });
  }

  void _toggleAttach() {
    final willShow = !_showAttach;
    final pin = _atBottom;
    setState(() => _showAttach = willShow);
    if (pin) {
      _pinBottomOnResize = true;
      Future.delayed(const Duration(milliseconds: 260), () {
        if (mounted) _pinBottomOnResize = false;
      });
    }
  }

  void _maybeLoadMore() {
    if (_loadingMore || _noMoreHistory || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.maxScrollExtent <= 0) return;
    if (pos.pixels > pos.minScrollExtent + 2) return;
    _loadingMore = true;
    _loadingHistory = true;
    _preLoadPixels = pos.pixels;
    _preLoadMaxExtent = pos.maxScrollExtent;
    ref.read(chatProvider.notifier).loadMoreHistory().then((added) {
      if (!mounted) return;
      if (!added) _noMoreHistory = true;
      setState(() => _loadingMore = false);
      _loadingHistory = false;
    });
  }

  void _onUserScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final max = pos.maxScrollExtent <= 0 ? 1.0 : pos.maxScrollExtent;
    _scrollFraction = (pos.pixels / max).clamp(0.0, 1.0);
    if (!_scrollBarVisible) setState(() => _scrollBarVisible = true);
    _scrollBarHideTimer?.cancel();
    _scrollBarHideTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted && !_draggingThumb) {
        setState(() => _scrollBarVisible = false);
      }
    });
  }

  String? _dateAtFraction() {
    if (_rows.isEmpty) return null;
    final row = (_scrollFraction * (_rows.length - 1)).round();
    return _dateLabel(_rows[row].time);
  }

  void _onThumbDrag(double frac) {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final max = pos.maxScrollExtent;
    if (max <= 0) return;
    _scrollFraction = frac;
    _scrollCtrl.jumpTo(frac * max);
    if (!_draggingThumb) setState(() => _draggingThumb = true);
    setState(() {});
  }

  void _onThumbDragEnd() {
    if (_draggingThumb) setState(() => _draggingThumb = false);
    _scrollBarHideTimer?.cancel();
    _scrollBarHideTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _scrollBarVisible = false);
    });
  }

  // 连续系统消息同日合为一行。流式思考视作尾部的一条，增量只刷新组内摘要。
  static List<({int start, int time})> _indexRows(ChatState state) {
    final msgs = state.messages;
    final rows = <({int start, int time})>[];
    final count =
        msgs.length + (state.streamingThinking?.isNotEmpty == true ? 1 : 0);
    for (var i = 0; i < count; i++) {
      final live = i == msgs.length;
      final time =
          live ? DateTime.now().millisecondsSinceEpoch : msgs[i].createdAt;
      if (i > 0 &&
          (live || isSystemRow(msgs[i])) &&
          isSystemRow(msgs[i - 1]) &&
          _dayKey(time) == _dayKey(rows.last.time)) {
        continue;
      }
      rows.add((start: i, time: time));
    }
    return rows;
  }

  Widget _item(int rowIndex) {
    final msgs = _state.messages;
    if (rowIndex < _rows.length) {
      final (start: i, :time) = _rows[rowIndex];
      final showDate =
          rowIndex == 0 || _dayKey(_rows[rowIndex - 1].time) != _dayKey(time);
      Widget row;
      if (i == msgs.length || isSystemRow(msgs[i])) {
        final last = rowIndex == _rows.length - 1;
        final end = last ? msgs.length : _rows[rowIndex + 1].start;
        row = _activity(i, end, last && _streamingThinkingActive);
      } else {
        final m = msgs[i];
        final prevGrouped = i > 0 && !showDate && sameGroup(msgs[i - 1], m);
        // 最后一条对方消息后紧跟流式内容时，视为同组（不显示时间）。
        final nextGrouped = i + 1 < msgs.length
            ? sameGroup(m, msgs[i + 1])
            : (!m.isFromMe && _streamingActive && !_streamingThinkingActive);
        row = MessageBubble(
          m: m,
          maxWidth: _w - 2 * AppSpacing.lg - 8,
          isDark: _isDark,
          groupedWithPrev: prevGrouped,
          groupedWithNext: nextGrouped,
        );
      }
      if (!showDate) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          DateDivider(label: _dateLabel(time), isDark: _isDark),
          row,
        ],
      );
    }
    return Consumer(builder: (ctx, ref, _) {
      final st = ref.watch(chatProvider.select((s) => s.streamingText)) ?? '';
      return StreamingBubble(
          text: st, bw: _w - 2 * AppSpacing.lg - 8, isDark: _isDark);
    });
  }

  Widget _activity(int start, int end, bool live) {
    final msgs = _state.messages;
    final thoughts = <String>[];
    final tools = <String>[];
    for (final m in msgs.getRange(start, end)) {
      (m.msgType == 'thinking' ? thoughts : tools).add(m.content ?? '');
    }
    // 用前一条消息定位这一段，流式思考期间插入工具也不重置展开状态。
    final anchor = start == 0 ? null : msgs[start - 1].createdAt;
    return Consumer(
      key: ValueKey((_state.currentAccountId, _state.currentSessionId, anchor)),
      builder: (context, ref, _) {
        final (thinking, answering) = live
            ? ref.watch(chatProvider.select((s) =>
                (s.streamingThinking, s.streamingText?.isNotEmpty == true)))
            : (null, false);
        return Column(children: [
          if (thoughts.isNotEmpty || thinking?.isNotEmpty == true)
            ActivityGroup(
              key: const ValueKey('thinking'),
              entries: [
                ...thoughts,
                if (thinking != null && thinking.isNotEmpty) thinking
              ],
              streaming: live && !answering,
            ),
          if (tools.isNotEmpty)
            ActivityGroup(
                key: const ValueKey('tools'), entries: tools, tools: true),
        ]);
      },
    );
  }

  static DateTime _dayKey(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
    return DateTime(d.year, d.month, d.day);
  }

  static String _dateLabel(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
    final today = DateTime.now();
    final day = DateTime(d.year, d.month, d.day);
    final now = DateTime(today.year, today.month, today.day);
    final diff = now.difference(day).inDays;
    if (diff <= 0) return '今天';
    if (diff == 1) return '昨天';
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  void _send() {
    final t = _inputCtrl.text.trim();
    if (t.isEmpty) return;
    _inputCtrl.clear();
    _focusNode.requestFocus();
    _showAttach = false;
    ref.read(chatProvider.notifier).sendText(t);
  }

  // --- Voice recording ---
  //
  // 手势与录音是两条异步线：长按开始后 _startVoice 要先 await 权限（首次会弹系统
  // 对话框）与 recorder.start；期间手指可能已松开（onLongPressEnd），或系统对话框
  // 抢走焦点导致手势被取消（onLongPressCancel，此时 End 不会触发）。旧实现不跟踪
  // 手势是否仍按住，start 完成后照样置 _recording=true —— 麦克风常开、录音条
  // 卡在界面上。这里用 [_voiceGesture] 代号串起一次按压：start 完成后若手势已
  // 结束，立即停止并丢弃本次录音。
  int _voiceGesture = 0;
  bool _voiceHeld = false;

  Future<void> _startVoice() async {
    final gesture = ++_voiceGesture;
    _voiceHeld = true;
    final ok = await _audioService.hasPermission();
    if (!ok || !mounted) return;
    if (!_voiceHeld || gesture != _voiceGesture) return; // 授权期间已松手
    if (!await _audioService.startRecording() || !mounted) return;
    if (!_voiceHeld || gesture != _voiceGesture) {
      // recorder.start 期间已松手/取消：停掉并丢弃，不留常开麦克风。
      _discardRecording(await _audioService.stopRecording());
      return;
    }
    setState(() {
      _recording = true;
      _recCancel = false;
      _recAmplitude = 0;
    });
    ref.read(audioProvider.notifier).startRecording();
    _recSub = _audioService
        .amplitudeStream(const Duration(milliseconds: 100))
        .listen((amp) {
      if (mounted) {
        setState(
            () => _recAmplitude = ((amp.current + 60) / 60).clamp(0.0, 1.0));
      }
    });
  }

  void _voiceMove(double dy) {
    if (_recording) setState(() => _recCancel = dy < -60);
  }

  /// 手势被系统取消（如权限对话框弹出）：按「取消录音」处理。
  void _cancelVoiceGesture() {
    _voiceHeld = false;
    if (_recording) {
      _recCancel = true;
      _endVoice();
    }
  }

  void _discardRecording(File? file) {
    try {
      file?.deleteSync();
    } on FileSystemException {
      // 临时文件可能已被系统清理。
    }
  }

  Future<void> _endVoice() async {
    _voiceHeld = false;
    if (!_recording) return; // 录音尚未真正开始：_startVoice 会自行收尾
    _recSub?.cancel();
    _recSub = null;
    final cancel = _recCancel;
    ref.read(audioProvider.notifier).stopRecording();
    setState(() {
      _recording = false;
      _recCancel = false;
    });
    final file = await _audioService.stopRecording();
    if (cancel || !mounted) {
      _discardRecording(file);
      return;
    }
    if (file == null) return;

    final notifier = ref.read(chatProvider.notifier);
    final key =
        notifier.createPendingMedia(msgType: 'voice', localPath: file.path);
    // m4a → audio/mp4，服务端按 audio/* 前缀映射为 Record 语音消息
    final r = await notifier.uploadMedia(
        file, mimeForMediaSend(file.path, 'voice'), onProgress: (s, t) {
      notifier.updateUploadProgress(key, t > 0 ? s / t : 0);
    });
    if (r.fileId != null && mounted) {
      notifier.finalizeMediaSend(key, r.fileId!, 'voice');
    } else if (mounted) {
      notifier.failMediaUpload(key);
      _toast(r.error ?? '语音发送失败');
    }
  }

  void _addAccount() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const AccountEditorScreen()));
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _sendImage(File file) async {
    final notifier = ref.read(chatProvider.notifier);
    final key =
        notifier.createPendingMedia(msgType: 'image', localPath: file.path);
    final r =
        await notifier.uploadMedia(file, 'image/jpeg', onProgress: (s, t) {
      notifier.updateUploadProgress(key, t > 0 ? s / t : 0);
    });
    if (r.fileId != null && mounted) {
      notifier.finalizeMediaSend(key, r.fileId!, 'image');
    } else if (mounted) {
      notifier.failMediaUpload(key);
      _toast(r.error ?? '图片上传失败');
    }
  }

  Future<void> _sendFile(File file, String filename, String mime) async {
    final notifier = ref.read(chatProvider.notifier);
    final key = notifier.createPendingMedia(
        msgType: 'file', localPath: file.path, content: filename);
    final r = await notifier.uploadMedia(file, mime, onProgress: (s, t) {
      notifier.updateUploadProgress(key, t > 0 ? s / t : 0);
    });
    if (r.fileId != null && mounted) {
      notifier.finalizeMediaSend(key, r.fileId!, 'file');
    } else if (mounted) {
      notifier.failMediaUpload(key);
      _toast(r.error ?? '文件上传失败');
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _inputCtrl.dispose();
    _focusNode.dispose();
    _recSub?.cancel();
    _audioService.dispose();
    _scrollBarHideTimer?.cancel();
    super.dispose();
  }
}

// ====== 回到底部 ======
class _FAB extends StatelessWidget {
  final bool isDark;
  final VoidCallback onTap;
  const _FAB({required this.isDark, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: AppShadows.fab(isDark),
      ),
      child: Material(
        color: c.surface,
        shape: CircleBorder(side: BorderSide(color: c.border, width: 0.5)),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          label: '回到底部',
          button: true,
          child: InkWell(
              onTap: onTap,
              child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(Icons.keyboard_arrow_down_rounded,
                      color: c.primary, size: 26))),
        ),
      ),
    );
  }
}

// ====== 空状态 ======
class _EmptyChat extends StatelessWidget {
  final bool isDark;
  final String accountName;
  final String sessionName;
  final List<SlashCommand> commands;
  final ValueChanged<String> onPick;
  const _EmptyChat({
    required this.isDark,
    required this.accountName,
    required this.sessionName,
    required this.commands,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const OrbitMark(),
          const SizedBox(height: 20),
          Text('有什么可以帮你？',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary)),
          const SizedBox(height: 6),
          Text('$accountName · $sessionName',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: c.textSecondary)),
          const SizedBox(height: 24),
          for (final cmd in commands)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Material(
                  color: c.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    side: BorderSide(color: c.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onPick(cmd.cmd),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        Icon(cmd.icon, size: 22, color: c.primary),
                        const SizedBox(width: 14),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(cmd.cmd,
                                  style: TextStyle(
                                      color: c.textPrimary,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      fontFamily: 'monospace')),
                              const SizedBox(height: 2),
                              Text(cmd.desc,
                                  style: TextStyle(
                                      color: c.textSecondary, fontSize: 13)),
                            ])),
                        Icon(Icons.north_west_rounded,
                            size: 17, color: c.textTertiary),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

// ====== 无账户 ======
class _NoAccount extends StatelessWidget {
  final bool isDark;
  final VoidCallback onAdd;
  const _NoAccount({required this.isDark, required this.onAdd});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const OrbitMark(icon: Icons.link_rounded),
          const SizedBox(height: 20),
          Text('还没有账户',
              style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary)),
          const SizedBox(height: 6),
          Text('添加一个 BotAPI 连接后即可开始对话',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, color: c.textSecondary)),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加账户'),
          ),
        ]),
      ),
    );
  }
}

// ====== 连接异常横幅 ======
class _ConnBanner extends StatelessWidget {
  final bool isDark;
  final String message;
  final VoidCallback onRetry;
  const _ConnBanner(
      {required this.isDark, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.forDark(isDark);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: BoxDecoration(
        color: c.error.withValues(alpha: isDark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: c.error.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(children: [
        Icon(Icons.cloud_off_rounded, size: 22, color: c.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13.5, height: 1.45, color: c.textPrimary)),
        ),
        TextButton(
          onPressed: onRetry,
          style: TextButton.styleFrom(
              foregroundColor: c.error,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10)),
          child: const Text('重连'),
        ),
      ]),
    );
  }
}
