// lib/providers/chat_provider.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/botapi_event.dart';
import '../models/message.dart';
import '../models/history_row.dart';
import '../models/account.dart';
import '../models/chat_session.dart';
import '../services/botapi_client.dart';
import '../services/botapi_http.dart';
import '../services/audio_playback_service.dart';
import '../services/cache_service.dart';
import '../services/config_service.dart';
import '../services/account_store.dart';
import '../services/session_store.dart';
import '../util/active_connection.dart';
import '../util/mime.dart';
import '../util/stream_text.dart';
import '../util/interrupted_marker.dart';
import 'config_provider.dart';

final chatProvider = StateNotifierProvider<ChatNotifier, ChatState>((ref) {
  final config = ref.read(configServiceProvider);
  return ChatNotifier(config);
});

String _mediaCategory(String t) {
  switch (t) {
    case 'voice':
    case 'audio':
    case 'record':
      return 'audio';
    case 'image':
    case 'photo':
      return 'image';
    default:
      return t;
  }
}

// 哨兵:区分 copyWith「未传该参数」(保留旧值)与「显式传 null」(清空)。
// 用于 streamingText/streamingThinking/errorMessage 三个可空且可被故意清空的
// 字段。否则任何不传它们的 copyWith 都会把已累积的流式状态清成 null——例如
// isToolStatus 分支 copyWith(messages: ...) 会清空 streamingText,导致工具调用
// 之间的文本段丢失、final 只剩末段;isStreamingText 会清空 streamingThinking,
// 致 final 时 thinking 为 null 不落库。用 const 实例才能作命名参数默认值。
class _StrUnset { const _StrUnset(); }
const _strUnset = _StrUnset();

class ChatState {
  final List<LocalMessage> messages;
  final ConnState connectionState;
  final String? streamingText;
  final String? streamingThinking;
  final String? errorMessage;
  final bool autoPlayVoice;
  final List<Account> accounts;
  final String currentAccountId;
  final String currentAccountName;
  final List<ChatSession> sessions;
  final String currentSessionId;
  final String? sessionsError;

  const ChatState({
    this.messages = const [],
    this.connectionState = ConnState.disconnected,
    this.streamingText,
    this.streamingThinking,
    this.errorMessage,
    this.autoPlayVoice = false,
    this.accounts = const [],
    this.currentAccountId = kNoAccount,
    this.currentAccountName = '未选择账户',
    this.sessions = const [],
    this.currentSessionId = kDefaultSessionId,
    this.sessionsError,
  });

  /// 当前会话显示名：按 currentSessionId 从 sessions 列表匹配；
  /// 匹配不到（含单会话降级/默认会话不在列表）回退「默认会话」。
  String get currentSessionName {
    for (final s in sessions) {
      if (s.id == currentSessionId) return s.name;
    }
    return '默认会话';
  }

  ChatState copyWith({
    List<LocalMessage>? messages,
    ConnState? connectionState,
    Object? streamingText = _strUnset,
    Object? streamingThinking = _strUnset,
    Object? errorMessage = _strUnset,
    bool? autoPlayVoice,
    List<Account>? accounts,
    String? currentAccountId,
    String? currentAccountName,
    List<ChatSession>? sessions,
    String? currentSessionId,
    Object? sessionsError = _strUnset,
  }) =>
      ChatState(
        messages: messages ?? this.messages,
        connectionState: connectionState ?? this.connectionState,
        streamingText: identical(streamingText, _strUnset)
            ? this.streamingText
            : streamingText as String?,
        streamingThinking: identical(streamingThinking, _strUnset)
            ? this.streamingThinking
            : streamingThinking as String?,
        errorMessage: identical(errorMessage, _strUnset)
            ? this.errorMessage
            : errorMessage as String?,
        autoPlayVoice: autoPlayVoice ?? this.autoPlayVoice,
        accounts: accounts ?? this.accounts,
        currentAccountId: currentAccountId ?? this.currentAccountId,
        currentAccountName: currentAccountName ?? this.currentAccountName,
        sessions: sessions ?? this.sessions,
        currentSessionId: currentSessionId ?? this.currentSessionId,
        sessionsError: identical(sessionsError, _strUnset)
            ? this.sessionsError
            : sessionsError as String?,
      );
}

class ChatNotifier extends StateNotifier<ChatState> with WidgetsBindingObserver {
  final ConfigService _config;
  final CacheService _cache = CacheService();
  final AccountStore _accounts;
  final SessionStore _sessionStore;
  bool _accountsLoaded = false;
  bool _sessionStoreLoaded = false;
  BotApiHttp? _http;
  String? _visibleKey;
  final ActiveConnection _conn = ActiveConnection();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  // 未连接时暂存的待发消息（文本/媒体 fileIds），connected 后 drain。
  final List<_PendingSend> _pendingQueue = [];
  AudioPlaybackNotifier? _playback;
  // SSE 在途：当前正在等服务端响应的「我发出」文本消息的 createdAt（用于失败关联）。
  int? _inflightTextCreatedAt;

  // 懒加载分页
  static const int _pageSize = 50;
  bool _hasMoreHistory = true;

  // 定时对齐：周期性用 since=本地最大 server_id 轻量拉取，有新行就合并补齐，
  // 兜底 SSE 静默丢消息。仅在前台运行（后台靠 SSE 实时 + 看门狗）。
  Timer? _alignTimer;
  static const Duration _alignInterval = Duration(seconds: 60);
  bool _resumed = true;
  // 收到 bot 回复(final)后 2s 触发一次增量对齐：botapi 的 SSE 只推 bot 回复、
  // 不回显用户消息,故从其它设备/curl 发的用户消息需靠历史对齐同步。挂在回复后
  // 触发,使其紧随回复到达(而非等 60s 定时)。
  Timer? _replyCatchupTimer;

  ChatNotifier(this._config)
      : _accounts = AccountStore(PrefsAccountStorage(_config.prefs)),
        _sessionStore = SessionStore(PrefsSessionStorage(_config.prefs)),
        super(ChatState(autoPlayVoice: _config.autoPlayVoice)) {
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (_resumed) _onAppResumed();
  }

  void _onAppResumed() {
    final intent = _conn.intent;
    Future.delayed(const Duration(milliseconds: 600), () async {
      if (!mounted || !_resumed || !_conn.isCurrent(intent)) return;
      if (state.connectionState == ConnState.connected) {
        // 流仍连：但可能「假活」（OS 后台冻结期间 SSE 静默、onDone 未触发、
        // 状态仍报 connected）。无条件合并一次历史，把冻结期间错过的文本捞回。
        await _catchupHistory();
      } else {
        connect();
      }
    });
  }

  // v3.0.8 的 SSE 不回放历史。REST 返回最新一页，用 before 回溯到
  // 本轮开始时的游标，取全后再合并，避免中途失败留下永久缺口。
  Future<void> _catchupHistory({bool refresh = false}) async {
    final http = _http;
    if (http == null || !mounted) return;
    final intent = _conn.intent;
    final key = _cacheKey;
    try {
      final since = refresh ? 0 : await _cache.maxServerId(key);
      final rows = <HistoryRow>[];
      int? before;
      while (_conn.isCurrent(intent)) {
        final page =
            await http.fetchHistory(since: since, before: before, limit: 200);
        if (!_conn.isCurrent(intent) || page.messages.isEmpty) return;
        final first = page.messages.first.messageId;
        if (before != null && first >= before) return;
        rows.insertAll(0, page.messages);
        if (!page.hasMore) break;
        before = first;
      }
      if (!_conn.isCurrent(intent)) return;
      await _cache.mergeHistory(rows, accountId: key);
      final cursor = await _cache.maxServerId(key);
      if (!_conn.isCurrent(intent)) return;
      _conn.client?.sinceCursor = cursor;
      final previous = state.messages;
      final limit = previous.length > _pageSize ? previous.length : _pageSize;
      final messages =
          await _cache.getMessages(accountId: key, limit: limit + 1);
      if (!_conn.isCurrent(intent) || !identical(previous, state.messages)) {
        return;
      }
      _hasMoreHistory = messages.length > limit;
      // 不让落库后的 uploading 恢复逻辑把正在上传的消息改成失败。
      final uploads = {
        for (final m in previous)
          if (m.status == MessageStatus.uploading) m.createdAt: m
      };
      state = state.copyWith(messages: [
        for (final m in messages.skip(_hasMoreHistory ? 1 : 0))
          if (m.isFromMe) uploads[m.createdAt] ?? m else m,
      ]);
    } catch (_) {
      // 网络异常等：下次再试。
    }
  }

  /// 启动定时对齐检查（前台 + 已连接时每 60s 一次）。
  void _startAlignCheck() {
    _alignTimer?.cancel();
    _alignTimer = Timer.periodic(_alignInterval, (_) => _alignCheck());
  }

  /// 用 since=本地最大 server_id 轻量拉取：返回为空即已对齐；有新行则合并补齐。
  /// 仅前台运行（后台靠 SSE 实时 + 看门狗，且进程冻结时 Timer 本就不触发）。
  Future<void> _alignCheck() async {
    if (!mounted || !_resumed) return;
    if (state.connectionState != ConnState.connected) return;
    await _catchupHistory();
  }

  // 本地消息时间戳：严格单调递增的毫秒值。
  //
  // created_at 同时是本地库 upsert 的匹配键（CacheService.upsert 按
  // created_at + 分区查找）与内存里定位消息的键。服务端一次回复连推多张图 /
  // 图 + 文件 + 语音时，事件在同一毫秒内被处理，旧实现直接取
  // DateTime.now()，几条消息撞同一 created_at：库里后写覆盖先写，重启后只剩
  // 一条且 attachment/localPath 错位。这里保证每次取值都比上次大。
  int _lastTs = 0;
  int _nextTs() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastTs = now > _lastTs ? now : _lastTs + 1;
    return _lastTs;
  }

  void attachPlayback(AudioPlaybackNotifier p) => _playback = p;

  /// 构造 SSE 客户端（测试可覆写注入假实现）。生产用真实 [BotApiClient]。
  /// [sessionId] 为当前会话 id；空/默认会话省略 session_id（兼容老服务器）。
  @visibleForTesting
  BotApiClient buildClient(Account acc, {String sessionId = ''}) =>
      BotApiClient(serverUrl: acc.serverUrl, token: acc.token, sessionId: sessionId);

  /// 构造 REST 客户端（测试可覆写）。生产用真实 [BotApiHttp]。
  @visibleForTesting
  BotApiHttp buildHttp(Account acc, {String sessionId = ''}) =>
      BotApiHttp(serverUrl: acc.serverUrl, token: acc.token, sessionId: sessionId);

  /// 测试 seam：直接驱动事件处理（绕过 SSE 客户端，测 _handleEvent 过滤逻辑）。
  @visibleForTesting
  Future<void> handleEventForTest(BotApiEvent event) => _handleEvent(event);

  /// 测试 seam：暴露 SessionStore 供断言镜像/级联清理。
  @visibleForTesting
  SessionStore get sessionStoreForTest => _sessionStore;

  bool get autoPlayVoice => state.autoPlayVoice;

  Future<void> setAutoPlayVoice(bool v) async {
    await _config.setAutoPlayVoice(v);
    state = state.copyWith(autoPlayVoice: v);
  }

  Future<void> _ensureAccountsLoaded() async {
    if (_accountsLoaded) return;
    await _accounts.load();
    await _cache.wipeIfFlagged(_config.prefs);
    _accountsLoaded = true;
  }

  Future<void> _ensureSessionStoreLoaded() async {
    if (_sessionStoreLoaded) return;
    await _sessionStore.load();
    _sessionStoreLoaded = true;
  }

  /// 拉服务端权威会话列表 → 写 [SessionStore] 镜像 → 恢复该账户当前会话。
  /// 服务器 404（不支持会话 API）→ 降级单会话模式 `[default]`。
  /// 失败（网络异常等）→ 清空 sessions、回退默认会话、置 sessionsError，
  /// 防止旧账户的列表/当前会话泄漏到新账户（面板渲染别家数据、connect 打错会话）。
  Future<void> _loadAuthoritativeSessions(Account acc) async {
    final intent = _conn.intent;
    try {
      final fetched = await buildHttp(acc).fetchSessions();
      if (!_conn.isCurrent(intent)) return;
      // 镜像过滤在 SessionStore.replaceAll 中集中处理（默认会话隐式，不持久化）。
      await _sessionStore.replaceAll(acc.id, fetched);

      var restored = await _sessionStore.getCurrent(acc.id) ?? kDefaultSessionId;
      // 服务端已无该会话（其它设备删除）→ 回退默认会话。
      if (!_conn.isCurrent(intent)) return;
      final known = fetched.map((s) => s.id).toSet();
      if (!known.contains(restored)) restored = kDefaultSessionId;
      state = state.copyWith(
          currentSessionId: restored, sessions: fetched, sessionsError: null);
    } on SessionApiUnavailable {
      if (!_conn.isCurrent(intent)) return;
      state = state.copyWith(
        sessions: const [ChatSession(id: kDefaultSessionId, name: '默认会话')],
        currentSessionId: kDefaultSessionId,
        sessionsError: null,
      );
    } catch (_) {
      // 网络异常等：不能保留旧账户的会话列表/当前会话（账户已切换），否则面板
      // 会渲染上一账户的会话、connect 也会用旧会话 id 打新服务器。清空回退默认，
      // 让面板展示错误态而不是别家数据。
      state = state.copyWith(
        sessions: const [],
        currentSessionId: kDefaultSessionId,
        sessionsError: '会话列表加载失败',
      );
    }
  }

  void _syncAccountState({List<LocalMessage>? messages}) {
    final cur = _accounts.currentId;
    String name;
    if (cur == kNoAccount) {
      name = '未选择账户';
    } else {
      final match = _accounts.accounts.where((a) => a.id == cur).toList();
      name = match.isEmpty ? 'Bot' : match.first.displayName;
    }
    state = state.copyWith(
      accounts: _accounts.accounts,
      currentAccountId: cur,
      currentAccountName: name,
      messages: messages ?? state.messages,
    );
  }

  /// 消息 DB 分区键：账户 id + 当前会话 id。会话切换后分区随之切换。
  String get _cacheKey =>
      '${_accountsLoaded ? _accounts.currentId : kNoAccount}:${state.currentSessionId}';

  Account? get _currentAccount {
    final cur = _accounts.currentId;
    if (cur == kNoAccount) return null;
    final m = _accounts.accounts.where((a) => a.id == cur);
    return m.isEmpty ? null : m.first;
  }

  Future<void> connect() async {
    if (!mounted) return;
    final intent = _conn.beginIntent();
    _replyCatchupTimer?.cancel();
    _http = null;
    final switching = _visibleKey != null && _visibleKey != _cacheKey;
    if (switching) {
      _visibleKey = null;
      _playback?.stop();
    }
    state = state.copyWith(
        connectionState: ConnState.connecting,
        messages: switching ? const [] : null);
    _alignTimer?.cancel();
    _alignTimer = null;
    await _conn.disposeCurrent();
    if (!_conn.isCurrent(intent)) return;
    try {
      state = state.copyWith(
          errorMessage: null,
          streamingText: null,
          streamingThinking: null);
      await _ensureAccountsLoaded();
      if (!_conn.isCurrent(intent)) return; // 被更新的 connect 超越
      // 会话/账户切换或重连：作废断线期间暂存的待发消息与在途文本，防止
      // 队列在重连后被派发到「新会话」的 http（跨会话误发）。
      await _resetOutboundState();
      if (!_conn.isCurrent(intent)) return;
      final acc = _currentAccount;
      if (acc == null) {
        // 无账户（含删掉最后一个账户）：清掉上一账户残留的消息与会话，
        // 否则顶栏仍显示旧会话名、列表仍显示已删账户的消息。
        state = state.copyWith(
            connectionState: ConnState.disconnected,
            errorMessage: '未添加账户，请点击左上角菜单添加',
            sessions: const [],
            currentSessionId: kDefaultSessionId,
            sessionsError: null);
        _syncAccountState(messages: const []);
        return;
      }
      // 会话权威列表：先拉全量（fetchSessions 不需要 session_id），写镜像，
      // 恢复该账户当前会话 id，再以带 session_id 的 http 走 auth/history。
      await _ensureSessionStoreLoaded();
      if (!_conn.isCurrent(intent)) return;
      await _loadAuthoritativeSessions(acc);
      if (!_conn.isCurrent(intent)) return;
      // 关键：auth/history/stream 必须携带恢复后的当前会话 id。
      _http = buildHttp(acc, sessionId: state.currentSessionId);

      final key = _cacheKey;
      if (_visibleKey != null && _visibleKey != key) _playback?.stop();
      _visibleKey = key;
      final total = await _cache.getMessageCount(accountId: key);
      final history =
          await _cache.getMessages(accountId: key, limit: _pageSize);
      if (!_conn.isCurrent(intent)) return;
      _hasMoreHistory = history.length >= _pageSize && total > _pageSize;
      _syncAccountState(messages: history);
      if (!_conn.isCurrent(intent)) return;

      // 离线启动时鉴权就可能失败，必须在早退前监听网络恢复。
      _connectivitySub ??= Connectivity().onConnectivityChanged.listen((results) {
        if (mounted && _http != null &&
            !results.contains(ConnectivityResult.none) &&
            state.connectionState == ConnState.disconnected) {
          connect();
        }
      });
      // 校验 token（带 transient 重试，克服冷启动 DNS 解析失败）
      final ok = await _http!.auth();
      if (!_conn.isCurrent(intent)) return;
      if (!ok) {
        state = state.copyWith(
            connectionState: ConnState.disconnected,
            errorMessage: 'token 无效或服务器不可达，请在账户管理中更新');
        return;
      }

      await _catchupHistory(refresh: true);
      if (!_conn.isCurrent(intent)) return;
      final cursor = await _cache.maxServerId(key);
      if (!_conn.isCurrent(intent)) return;
      var connectedOnce = false;
      final client = buildClient(acc, sessionId: state.currentSessionId);
      final stateSub = client.state.listen((s) {
        if (!_conn.isCurrent(intent) || key != _cacheKey) return;
        if (s == ConnState.connected) {
          if (connectedOnce) _catchupHistory();
          connectedOnce = true;
        }
        if (s == ConnState.disconnected || s == ConnState.reconnecting) {
          _flushInterruptedStream();
        }
        final err = (s == ConnState.connected) ? null : state.errorMessage;
        state = state.copyWith(connectionState: s, errorMessage: err);
        if (s == ConnState.connected && _pendingQueue.isNotEmpty) {
          final pending = List<_PendingSend>.from(_pendingQueue);
          _pendingQueue.clear();
          for (final p in pending) {
            if (p.partitionKey == key) {
              _dispatchPending(p);
            } else {
              _cache.setOutboundStatus(
                  p.partitionKey, p.createdAt, MessageStatus.error);
            }
          }
        }
      });
      final eventSub = client.events.listen((event) {
        if (_conn.isCurrent(intent) && key == _cacheKey) _handleEvent(event);
      });
      await _conn.install(
          client: client, eventSub: eventSub, stateSub: stateSub);
      if (!_conn.isCurrent(intent)) return;
      await client.connect(sinceCursor: cursor);
      if (!_conn.isCurrent(intent)) return;
      _startAlignCheck();
    } catch (e) {
      if (!_conn.isCurrent(intent)) return;
      state = state.copyWith(
          connectionState: ConnState.disconnected, errorMessage: '连接失败: $e');
    }
  }

  /// connected 后 drain 暂存消息。
  void _dispatchPending(_PendingSend p) {
    if (p.isText) {
      _doSendText(createdAt: p.createdAt, text: p.text, fileIds: null);
    } else {
      _doSendText(createdAt: p.createdAt, text: null, fileIds: p.fileIds);
    }
  }

  Future<void> _resetOutboundState() async {
    final pending = List.of(_pendingQueue);
    _pendingQueue.clear();
    _inflightTextCreatedAt = null;
    for (final p in pending) {
      await _cache.setOutboundStatus(
          p.partitionKey, p.createdAt, MessageStatus.error);
    }
  }

  void sendText(String text) {
    final now = _nextTs();
    final localMsg = LocalMessage(
      msgType: 'text',
      content: text,
      isFromMe: true,
      status: MessageStatus.pending,
      createdAt: now,
    );
    state = state.copyWith(messages: [...state.messages, localMsg]);
    _cache.insertMessage(localMsg, accountId: _cacheKey);
    _doSendText(createdAt: now, text: text, fileIds: null);
  }

  void _doSendText({required int createdAt, String? text, List<String>? fileIds}) {
    final http = _http;
    if (http == null || state.connectionState != ConnState.connected) {
      _pendingQueue.add(_PendingSend(
          createdAt: createdAt, text: text, fileIds: fileIds, partitionKey: _cacheKey));
      return;
    }
    if (text != null) _inflightTextCreatedAt = createdAt;
    // 回调异步返回时会话可能已切换，落库须写回发送时的分区。
    final partitionKey = _cacheKey;
    http.sendMessage(text: text, fileIds: fileIds).then((mid) {
      final status = mid == null ? MessageStatus.error : MessageStatus.sent;
      _cache.setOutboundStatus(partitionKey, createdAt, status);
      if (!mounted || _cacheKey != partitionKey) return;
      if (_inflightTextCreatedAt == createdAt) _inflightTextCreatedAt = null;
      final msgs = [...state.messages];
      final i = msgs.indexWhere((m) => m.isFromMe && m.createdAt == createdAt);
      if (i < 0 || msgs[i].serverId != null) return;
      msgs[i] = msgs[i].copyWith(status: status);
      state = state.copyWith(
          messages: msgs,
          errorMessage: mid == null ? '发送失败' : state.errorMessage);
    });
  }

  Future<void> retryTextSend(int createdAt) async {
    final idx = state.messages
        .indexWhere((m) => m.createdAt == createdAt && m.isFromMe);
    if (idx < 0 || state.messages[idx].status != MessageStatus.error) return;
    final text = state.messages[idx].content;
    if (text == null || text.isEmpty) return;
    state = state.copyWith(messages: _setMessagePending(state.messages, createdAt));
    _doSendText(createdAt: createdAt, text: text, fileIds: null);
  }

  // ── 媒体发送 ──

  int createPendingMedia({required String msgType, String? localPath, String? content}) {
    final now = _nextTs();
    final msg = LocalMessage(
      msgType: msgType,
      content: content,
      localPath: localPath,
      isFromMe: true,
      status: MessageStatus.uploading,
      uploadProgress: 0.0,
      createdAt: now,
    );
    state = state.copyWith(messages: [...state.messages, msg]);
    _cache.upsert(msg, accountId: _cacheKey);
    return now;
  }

  void updateUploadProgress(int createdAt, double progress) {
    if (!mounted) return;
    if (_visibleKey != _cacheKey) return;
    final msgs = [...state.messages];
    for (int i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].createdAt == createdAt && msgs[i].isFromMe) {
        msgs[i] = msgs[i].copyWith(uploadProgress: progress.clamp(0.0, 1.0));
        state = state.copyWith(messages: msgs);
        return;
      }
    }
  }

  /// 上传媒体文件,返回 (fileId, error)。UI 据失败原因弹具体提示(如 413 需改 nginx)。
  Future<({String? fileId, String? error})> uploadMedia(File file, String mime,
      {void Function(int, int)? onProgress}) async {
    final acc = _currentAccount;
    if (acc == null) return (fileId: null, error: '未添加账户');
    final http = _http ?? BotApiHttp(serverUrl: acc.serverUrl, token: acc.token);
    final r = await http.uploadFile(file, mime, onProgress: onProgress);
    return (fileId: r.result?.fileId, error: r.error);
  }

  /// 上传完成 → 发 message(file_ids)。
  void finalizeMediaSend(int createdAt, String fileId, String msgType) {
    if (_visibleKey != _cacheKey) return;
    final msgs = [...state.messages];
    for (int i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].createdAt == createdAt && msgs[i].isFromMe) {
        if (msgs[i].status != MessageStatus.uploading) return;
        msgs[i] = msgs[i]
            .copyWith(status: MessageStatus.pending, uploadProgress: null);
        state = state.copyWith(messages: msgs);
        _cache.setOutboundStatus(_cacheKey, createdAt, MessageStatus.pending);
        _doSendText(createdAt: createdAt, text: null, fileIds: [fileId]);
        return;
      }
    }
  }

  void failMediaUpload(int createdAt) {
    if (_visibleKey != _cacheKey) return;
    final msgs = [...state.messages];
    for (int i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].createdAt == createdAt && msgs[i].isFromMe) {
        msgs[i] = msgs[i].copyWith(status: MessageStatus.error, uploadProgress: null);
        state = state.copyWith(messages: msgs);
        _cache.upsert(msgs[i], accountId: _cacheKey);
        return;
      }
    }
  }

  Future<void> retryMediaSend(
      int createdAt, String msgType, String? localPath, String? content) async {
    if (localPath == null || localPath.isEmpty) return;
    final file = File(localPath);
    if (!await file.exists() || !mounted) return;
    if (!state.messages.any((m) =>
        m.isFromMe &&
        m.createdAt == createdAt &&
        m.status == MessageStatus.error)) {
      return;
    }
    if (_visibleKey != _cacheKey) return;
    final msgs = [...state.messages];
    for (int i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].createdAt == createdAt && msgs[i].isFromMe) {
        msgs[i] = msgs[i].copyWith(status: MessageStatus.uploading, uploadProgress: 0.0);
        state = state.copyWith(messages: msgs);
        break;
      }
    }
    String mime;
    switch (msgType) {
      case 'voice':
        // 录音已是 AAC(m4a)，重试按实际扩展名给 MIME（老 wav 录音兼容回退）
        mime = mimeForMediaSend(localPath, 'voice');
        break;
      case 'image':
        mime = 'image/jpeg';
        break;
      default:
        // 与首次发送（AttachmentPanel 按原文件名推断）保持一致；旧实现只认
        // .pdf，其余一律 octet-stream，导致重试后服务端把图片/音频文件当普通
        // 文件处理，与首发结果不一致。
        mime = mimeForExtension(content ?? localPath);
    }
    final r = await uploadMedia(file, mime, onProgress: (s, t) {
      updateUploadProgress(createdAt, t > 0 ? s / t : 0);
    });
    if (r.fileId != null && mounted) {
      finalizeMediaSend(createdAt, r.fileId!, msgType);
    } else if (mounted) {
      failMediaUpload(createdAt);
    }
  }

  // ── 事件处理 ──

  Future<void> _handleEvent(BotApiEvent event) async {
    final intent = _conn.intent;
    final now = _nextTs();

    if (event.isPing) return;

    // 会话过滤：事件带 session_id（非默认会话）时，与本端当前会话不符则丢弃。
    // 默认会话/老服务器不带 session_id 时一律接受（映射为 default）。
    if (event.sessionId != null) {
      final esid = (event.sessionId!.isEmpty) ? kDefaultSessionId : event.sessionId!;
      if (esid != state.currentSessionId) return; // 其它会话事件丢弃
    }

    if (event.isError) {
      if (event.code == 'SESSION_KICKED') {
        // 管理员强制断开：停止自动重连，等用户检查/重连。
        await _conn.disposeCurrent();
        if (!_conn.isCurrent(intent)) return;
        state = state.copyWith(
            connectionState: ConnState.disconnected,
            errorMessage: event.message ?? '会话已被管理员断开');
      } else {
        if (_inflightTextCreatedAt != null) {
          final inflight = _inflightTextCreatedAt!;
          _inflightTextCreatedAt = null;
          final msgs = _markOutboundError(state.messages, inflight);
          for (final m in msgs) {
            if (m.createdAt == inflight && m.isFromMe) {
              _cache.upsert(m, accountId: _cacheKey);
            }
          }
          state = state.copyWith(messages: msgs);
        }
        state = state.copyWith(errorMessage: event.message ?? '未知错误');
      }
      return;
    }

    if (event.isThinking) {
      final cur = state.streamingThinking ?? '';
      state = state.copyWith(streamingThinking: cur + (event.content ?? ''));
      return;
    }

    if (event.isMessage) {
      if (event.isToolStatus) {
        // 工具状态持久化为独立系统消息(与历史回放一致),final 后不清空。
        final msg = LocalMessage(
          msgType: 'tool_status',
          content: event.content ?? '',
          isFromMe: false,
          status: MessageStatus.sent,
          createdAt: now,
        );
        // 仅当 DB 真正插入才入内存列表,避免重复处理致双行(与 _commitBotText 一致)。
        final inserted = await _cache.upsertBotText(msg, accountId: _cacheKey);
        if (inserted && _conn.isCurrent(intent)) {
          state = state.copyWith(messages: [...state.messages, msg]);
        }
        return;
      }
      if (event.isMedia) {
        _handleMedia(event, now);
        return;
      }
      if (event.isStreamingText) {
        final cur = state.streamingText ?? '';
        state = state.copyWith(streamingText: accumulateStreamText(cur, event));
        return;
      }
      if (event.isFinalText) {
        final full = event.content ?? '';
        await _commitBotText(full, now);
        return;
      }
      // message text 非 streaming 非 final（罕见，按完整处理）
      if (event.type == 'text' && (event.content ?? '').isNotEmpty) {
        await _commitBotText(event.content!, now);
      }
    }
  }

  Future<void> _handleMedia(BotApiEvent event, int now) async {
    final type = event.type!;
    String? url;
    String? label;
    if (type == 'file') {
      try {
        final obj = (event.content != null && event.content!.isNotEmpty)
            ? Map<String, dynamic>.from(jsonDecode(event.content!) as Map)
            : <String, dynamic>{};
        url = obj['url'] as String?;
        label = obj['name'] as String?;
      } catch (_) {}
    } else {
      url = event.content;
    }
    final cat = _mediaCategory(type);
    final placeholder = LocalMessage(
      msgType: type,
      content: label,
      attachmentId: url, // 存 URL 供按需下载
      isFromMe: false,
      status: MessageStatus.sent,
      createdAt: now,
    );
    state = state.copyWith(messages: [...state.messages, placeholder]);
    _cache.upsert(placeholder, accountId: _cacheKey);
    if (url != null && url.isNotEmpty) {
      final intent = _conn.intent;
      final localPath = await _downloadMedia(url);
      if (localPath != null && _conn.isCurrent(intent)) {
        final msgs = [...state.messages];
        for (int i = msgs.length - 1; i >= 0; i--) {
          if (!msgs[i].isFromMe &&
              msgs[i].createdAt == now &&
              msgs[i].msgType == type) {
            msgs[i] = msgs[i].copyWith(localPath: localPath);
            state = state.copyWith(messages: msgs);
            _cache.upsert(msgs[i], accountId: _cacheKey);
            if (cat == 'audio' &&
                _playback != null &&
                _config.autoPlayVoice) {
              _playback!.enqueue(msgs[i]);
            }
            break;
          }
        }
      }
    }
  }

  Future<String?> _downloadMedia(String url) async {
    final http = _http;
    if (http == null) return null;
    final f = await http.downloadByUrl(url);
    return f?.path;
  }

  /// 自动及手动下载共用 HTTP 层的同资源请求，回写仅限发起时的会话。
  Future<String?> downloadMedia(String url) async {
    final intent = _conn.intent;
    final path = await _downloadMedia(url);
    if (path == null || !_conn.isCurrent(intent)) return null;
    final msgs = [...state.messages];
    for (int i = 0; i < msgs.length; i++) {
      if (msgs[i].attachmentId == url && (msgs[i].localPath ?? '').isEmpty) {
        msgs[i] = msgs[i].copyWith(localPath: path);
        state = state.copyWith(messages: msgs);
        _cache.upsert(msgs[i], accountId: _cacheKey);
        break;
      }
    }
    return path;
  }

  Future<void> _commitBotText(String full, int now) async {
    // 先把本轮积累的思考落库为独立思考消息(与历史回放一致),再落答案。
    final thinking = state.streamingThinking;
    final intent = _conn.intent;
    final key = _cacheKey;
    // 当前段已结束。先清空缓冲，再等数据库，保留随后到达的 delta。
    state = state.copyWith(streamingText: null, streamingThinking: null);
    final added = <LocalMessage>[];
    if (thinking != null && thinking.isNotEmpty) {
      final thinkMsg = LocalMessage(
        msgType: 'thinking',
        content: thinking,
        isFromMe: false,
        status: MessageStatus.sent,
        createdAt: now,
      );
      final tInserted = await _cache.upsertBotText(thinkMsg, accountId: key);
      if (!_conn.isCurrent(intent)) return;
      if (tInserted) added.add(thinkMsg);
    }
    final botMsg = LocalMessage(
      msgType: 'text',
      content: full,
      isFromMe: false,
      status: MessageStatus.sent,
      createdAt: now,
    );
    // 仅当 DB 真正插入(非重复)才入内存列表:upsertBotText 已按内容+5min 窗去重,
    // 若本回合已 commit 过(如 final 被重复处理),此处不再追加,使内存与 DB 一致,
    // 避免 UI 出现「两条一模一样→2s 历史刷新回一条」的闪烁。
    final inserted = await _cache.upsertBotText(botMsg, accountId: key);
    if (inserted) added.add(botMsg);
    await _cache.reconcileInterruptedPlaceholders(accountId: key);
    if (!_conn.isCurrent(intent)) return;
    final list = state.messages
        .where((m) => !(m.msgType == 'text' &&
            !m.isFromMe &&
            interruptedPlaceholderCoveredBy(m.content, full)))
        .toList();
    for (final m in added) {
      final index = list.lastIndexWhere((old) => old.createdAt <= now);
      list.insert(index + 1, m);
    }
    state = state.copyWith(messages: list);
    // 收到 bot 回复 → 触发增量对齐,把触发此回复的用户消息(从其它设备发出,
    // SSE 不回显)尽快同步过来。
    _scheduleReplyCatchup();
  }

  /// 去抖：2s 内多次回复只对齐一次。
  void _scheduleReplyCatchup() {
    _replyCatchupTimer?.cancel();
    _replyCatchupTimer = Timer(const Duration(seconds: 2), _catchupHistory);
  }

  void _flushInterruptedStream() {
    final interrupted = state.streamingText;
    final thinking = state.streamingThinking;
    if ((interrupted == null || interrupted.trim().isEmpty) &&
        (thinking == null || thinking.trim().isEmpty)) {
      return;
    }
    final now = _nextTs();
    final list = [...state.messages];
    if (thinking != null && thinking.trim().isNotEmpty) {
      final thinkMsg = LocalMessage(
        msgType: 'thinking',
        content: thinking,
        isFromMe: false,
        status: MessageStatus.sent,
        createdAt: now,
      );
      _cache.upsertBotText(thinkMsg, accountId: _cacheKey);
      list.add(thinkMsg);
    }
    if (interrupted != null && interrupted.trim().isNotEmpty) {
      final botMsg = LocalMessage(
        msgType: 'text',
        content: '$interrupted$kInterruptedSuffix',
        isFromMe: false,
        status: MessageStatus.sent,
        createdAt: now,
      );
      _cache.upsertBotText(botMsg, accountId: _cacheKey);
      list.add(botMsg);
    }
    state = state.copyWith(messages: list, streamingText: null, streamingThinking: null);
  }

  // ── 账户管理 ──

  Future<bool> addAccount({
    required String serverUrl,
    required String token,
    String? label,
  }) async {
    await _ensureAccountsLoaded();
    final a = await _accounts.add(serverUrl: serverUrl, token: token, label: label);
    if (a == null) return false;
    await _config.setConfigured(true);
    await connect();
    return true;
  }

  Future<void> selectAccount(String id) async {
    await _accounts.select(id);
    await connect();
  }

  Future<void> renameAccount(String id, String? label) async {
    await _accounts.rename(id, label);
    _syncAccountState();
  }

  Future<void> updateAccountCredentials(String id,
      {required String serverUrl, required String token}) async {
    await _accounts.updateCredentials(id, serverUrl: serverUrl, token: token);
    if (id == _accounts.currentId) {
      await connect();
    } else {
      _syncAccountState();
    }
  }

  Future<void> deleteAccount(String id) async {
    final wasCurrent = _accounts.currentId == id;
    await _accounts.delete(id, deleteMessages: (aid) => _cache.clearSession(aid));
    await _ensureSessionStoreLoaded();
    await _sessionStore.clearForAccount(id);
    if (_accounts.accounts.isEmpty) {
      await _config.setConfigured(false);
    }
    if (wasCurrent) {
      await connect();
    } else {
      _syncAccountState();
    }
  }

  // ── 会话管理 ──

  /// 切换当前会话：写 SessionStore 当前会话 → 更新 state → 重连（换带新
  /// session_id 的 http/client，消息分区切到新会话）。
  Future<void> selectSession(String sid) async {
    final acc = _currentAccount;
    if (acc == null) return;
    await _ensureSessionStoreLoaded();
    // 默认会话是隐式回退，本地不持久化 current（须清掉旧记录，否则下次
    // connect 恢复镜像时会还原成旧的 current 而非默认）。
    if (sid == kDefaultSessionId) {
      await _sessionStore.clearCurrent(acc.id);
    } else {
      await _sessionStore.setCurrent(acc.id, sid);
    }
    if (!mounted || acc.id != _currentAccount?.id) return;
    state = state.copyWith(currentSessionId: sid, sessionsError: null);
    await connect();
  }

  /// 新建会话。成功返回新会话（null=服务器拒绝：重名/上限/网络）。
  Future<ChatSession?> createSession(String name) async {
    final acc = _currentAccount;
    final http = _http;
    if (acc == null || http == null) return null;
    final s = await http.createSession(name);
    if (s == null || !mounted || acc.id != _currentAccount?.id) return null;
    await _ensureSessionStoreLoaded();
    final list = [...state.sessions, s];
    await _sessionStore.replaceAll(acc.id, list);
    if (!mounted || acc.id != _currentAccount?.id) return null;
    state = state.copyWith(sessions: list, sessionsError: null);
    return s;
  }

  /// 重命名会话。成功返回 true。
  Future<bool> renameSession(String sid, String name) async {
    final acc = _currentAccount;
    final http = _http;
    if (acc == null || http == null) return false;
    final ok = await http.renameSession(sid, name);
    if (!ok) return false;
    await _ensureSessionStoreLoaded();
    await _sessionStore.rename(acc.id, sid, name);
    if (!mounted || acc.id != _currentAccount?.id) return true;
    state = state.copyWith(
      sessions: state.sessions
          .map((s) => s.id == sid ? s.copyWith(name: name) : s)
          .toList(),
      sessionsError: null,
    );
    return true;
  }

  /// 删除会话。成功返回 true；若删的是当前会话，自动切回 default 并重连。
  Future<bool> deleteSession(String sid) async {
    final acc = _currentAccount;
    final http = _http;
    if (acc == null || http == null) return false;
    final ok = await http.deleteSession(sid);
    if (!ok) return false;
    await _ensureSessionStoreLoaded();
    await _sessionStore.delete(acc.id, sid);
    await _cache.clearSession('${acc.id}:$sid');
    if (!mounted || acc.id != _currentAccount?.id) return true;
    state = state.copyWith(
      sessions: state.sessions.where((s) => s.id != sid).toList(),
      sessionsError: null,
    );
    if (sid == state.currentSessionId) {
      // 切回默认：默认会话隐式，不 setCurrent（避免把 'default' 写进 current 键）；
      // SessionStore.delete 已移除该账户的 current 记录。
      state = state.copyWith(currentSessionId: kDefaultSessionId);
      await connect();
    }
    return true;
  }

  /// 加载更早的历史消息（向上滚动触发）。返回是否有新消息被加载。
  Future<bool> loadMoreHistory() async {
    if (!_hasMoreHistory) return false;
    final acc = _currentAccount;
    if (acc == null) return false;
    final intent = _conn.intent;
    final currentCount = state.messages.length;
    final older = await _cache.getMessages(
        accountId: _cacheKey, limit: _pageSize, offset: currentCount);
    if (!_conn.isCurrent(intent)) return false;
    if (older.isEmpty) {
      _hasMoreHistory = false;
      return false;
    }
    // 汇总当前已加载的 server_id 用于去重（避免 mergeHistory 后 offset 窗口
    // 移动导致与当前列表重叠）。
    final seenIds = state.messages
        .where((m) => m.serverId != null)
        .map((m) => m.serverId!)
        .toSet();
    final deduped = older.where((m) {
      if (m.serverId != null && seenIds.contains(m.serverId)) return false;
      return true;
    }).toList();
    if (deduped.isEmpty) {
      _hasMoreHistory = false;
      return false;
    }
    _hasMoreHistory = older.length >= _pageSize;
    state = state.copyWith(messages: [...deduped, ...state.messages]);
    return true;
  }

  void clearError() => state = state.copyWith(errorMessage: null);

  List<LocalMessage> _markOutboundError(List<LocalMessage> msgs, int createdAt) =>
      msgs
          .map((m) => (m.isFromMe && m.createdAt == createdAt)
              ? m.copyWith(status: MessageStatus.error)
              : m)
          .toList();

  List<LocalMessage> _setMessagePending(List<LocalMessage> msgs, int createdAt) =>
      msgs
          .map((m) => (m.createdAt == createdAt)
              ? m.copyWith(status: MessageStatus.pending)
              : m)
          .toList();

  @override
  void dispose() {
    _conn.beginIntent();
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _alignTimer?.cancel();
    _replyCatchupTimer?.cancel();
    // _eventSub/_stateSub/_client 的释放统一由 ActiveConnection 负责。
    _conn.disposeCurrent(); // async，fire-and-forget（与旧 _client?.dispose() 同语义）
    super.dispose();
  }

  /// 测试 seam：仅执行「选账户 → 拉权威会话 → 同步状态」的 connect 最小流程,
  /// 不触碰 SSE 连接生命周期（ActiveConnection）,供加载时序类 widget 测试
  /// 在 FakeAsync 下驱动账户切换而不悬挂。生产路径仍走完整 [connect]。
  @visibleForTesting
  Future<void> runAuthoritativeOnlyConnect() async {
    await _ensureAccountsLoaded();
    final acc = _currentAccount;
    if (acc == null) {
      _syncAccountState();
      return;
    }
    await _ensureSessionStoreLoaded();
    _http = buildHttp(acc);
    await _loadAuthoritativeSessions(acc);
    _syncAccountState();
  }
}

class _PendingSend {
  final int createdAt;
  final String? text;
  final List<String>? fileIds;
  // 消息排队时的 DB 分区键（账户id:会话id）。重连/切换后 _cacheKey 已指向
  // 新会话，置 error 时必须回写排队时的分区，否则旧行永远停在 pending。
  final String partitionKey;
  bool get isText => text != null;
  _PendingSend(
      {required this.createdAt, this.text, this.fileIds, required this.partitionKey});
}
