import 'package:astrbot_app/design/theme.dart';
import 'package:astrbot_app/models/message.dart';
import 'package:astrbot_app/providers/chat_provider.dart';
import 'package:astrbot_app/providers/config_provider.dart';
import 'package:astrbot_app/screens/chat_screen.dart';
import 'package:astrbot_app/services/config_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class OfflineChat extends ChatNotifier {
  OfflineChat(super.config, ChatState initial) {
    state = initial;
  }

  @override
  Future<void> connect() async {}

  void show(ChatState next) => state = next;
}

Future<OfflineChat> showChat(WidgetTester t, ChatState initial,
    {Brightness brightness = Brightness.light, double scale = 1}) async {
  final messenger = t.binding.defaultBinaryMessenger;
  void accept(String name) => messenger.setMockMethodCallHandler(
      MethodChannel(name), (call) async => null);
  accept('xyz.luan/audioplayers.global');
  accept('xyz.luan/audioplayers.global/events');
  for (final (channel, id) in [
    ('xyz.luan/audioplayers', 'playerId'),
    ('com.llfbandit.record', 'recorderId'),
  ]) {
    messenger.setMockMethodCallHandler(
        MethodChannel(id == 'playerId' ? channel : '$channel/messages'),
        (call) async {
      if (call.method == 'create') {
        accept('$channel/events/${call.arguments[id]}');
      }
      return null;
    });
  }
  SharedPreferences.setMockInitialValues({'prefs_version': 3});
  final config = ConfigService();
  await config.init();
  final chat = OfflineChat(config, initial);
  await t.pumpWidget(ProviderScope(
      overrides: [
        configServiceProvider.overrideWithValue(config),
        chatProvider.overrideWith((ref) => chat),
      ],
      child: MaterialApp(
        theme: buildAppTheme(brightness),
        home: Builder(
            builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: const ChatScreen(),
                )),
      )));
  await t.pump();
  return chat;
}

LocalMessage msg(String type, String text, int time, {bool mine = false}) =>
    LocalMessage(
        msgType: type,
        content: text,
        isFromMe: mine,
        status: MessageStatus.sent,
        createdAt: time);

void main() {
  final now = DateTime.now().millisecondsSinceEpoch;
  testWidgets('交错记录按类型独立收起，显示各自条数和最新摘要，展开保留原文', (t) async {
    await showChat(
        t,
        ChatState(currentAccountId: 'a', messages: [
          msg('thinking', '初步分析', 1),
          msg('tool_status', '🔨 调用工具: search', 2),
          msg('thinking', '核对\n  日期', 3),
          msg('tool_status', '🔨 调用工具: web_scrape\n📎 返回结果: 已找到', 4),
          msg('text', '结论', 5),
        ]));
    expect(find.text('初步分析'), findsNothing);
    expect(find.textContaining('search'), findsNothing);
    expect(find.text('思考过程 · 2 条'), findsOneWidget);
    expect(find.text('工具调用 · 2 条'), findsOneWidget);
    expect(find.text('核对 日期'), findsOneWidget);
    expect(find.text('web_scrape · 已找到'), findsOneWidget);
    expect(find.text('结论', findRichText: true), findsOneWidget);
    await t.tap(find.textContaining('思考过程'));
    await t.pumpAndSettle();
    expect(find.text('初步分析'), findsOneWidget);
    expect(find.text('核对\n  日期'), findsOneWidget);
    expect(find.textContaining('search'), findsNothing);
    await t.tap(find.textContaining('工具调用'));
    await t.pumpAndSettle();
    expect(find.textContaining('search'), findsOneWidget);
    expect(find.text('初步分析'), findsOneWidget);
    await t.tap(find.textContaining('思考过程'));
    await t.pumpAndSettle();
    expect(find.text('初步分析'), findsNothing);
    expect(find.textContaining('search'), findsOneWidget);
  });

  testWidgets('普通消息和跨日分隔工具组，切换会话不继承展开状态', (t) async {
    final initial = ChatState(currentAccountId: 'a', messages: [
      msg('tool_status', '昨天', 1),
      msg('tool_status', '今天第一次', now),
      msg('text', '新问题', now, mine: true),
      msg('tool_status', '第二次', now),
      msg('tool_status', '第三次', now),
    ]);
    final chat = await showChat(t, initial);
    expect(find.text('工具调用 · 1 条'), findsNWidgets(2));
    expect(find.text('第二次'), findsNothing);
    await t.tap(find.text('工具调用 · 2 条'));
    await t.pumpAndSettle();
    expect(find.text('第二次'), findsOneWidget);
    chat.show(initial.copyWith(currentSessionId: 'other'));
    await t.pumpAndSettle();
    expect(find.text('第二次'), findsNothing);
  });

  testWidgets('思考流增量仅更新最新一条，追加工具不收起已展开组', (t) async {
    final initial = ChatState(
        currentAccountId: 'a',
        messages: [
          msg('thinking', '历史思考', now),
          msg('tool_status', '一次检索', now),
        ],
        streamingThinking: '');
    final chat = await showChat(t, initial);
    chat.show(initial.copyWith(streamingThinking: '检查'));
    await t.pump();
    expect(find.text('正在思考 · 2 条'), findsOneWidget);
    expect(find.text('检查'), findsOneWidget);
    chat.show(initial.copyWith(streamingThinking: '检查引用'));
    await t.pump();
    expect(find.text('检查引用'), findsOneWidget);
    await t.tap(find.textContaining('正在思考'));
    await t.pump();
    chat.show(initial.copyWith(
        messages: [...initial.messages, msg('tool_status', '二次检索', now)],
        streamingThinking: '检查引用',
        streamingText: '答案'));
    await t.pump();
    expect(find.text('历史思考'), findsOneWidget);
    expect(find.text('思考过程 · 2 条'), findsOneWidget);
    expect(find.text('工具调用 · 2 条'), findsOneWidget);
    expect(find.text('一次检索'), findsNothing);
    expect(find.text('二次检索'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('单独的实时思考在首个工具到达后保持展开，结束后不重复计数', (t) async {
    const initial =
        ChatState(currentAccountId: 'a', streamingThinking: '分析\n问题');
    final chat = await showChat(t, initial);
    expect(find.text('正在思考 · 1 条'), findsOneWidget);
    expect(find.text('分析 问题'), findsOneWidget);
    await t.tap(find.textContaining('正在思考'));
    await t.pump();
    final tool = msg('tool_status', '调用工具：检索', now);
    chat.show(initial.copyWith(messages: [tool]));
    await t.pump();
    expect(find.text('分析\n问题'), findsOneWidget);
    expect(find.text('检索'), findsOneWidget);
    chat.show(initial.copyWith(streamingThinking: null, messages: [
      tool,
      msg('thinking', '分析\n问题', now),
      msg('text', '完成', now)
    ]));
    await t.pumpAndSettle();
    expect(find.text('思考过程 · 1 条'), findsOneWidget);
    expect(find.textContaining('正在思考'), findsNothing);
    expect(find.text('分析\n问题'), findsOneWidget);
  });

  testWidgets('360dp 深色大字下长摘要只占一行，展开可查看完整记录', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 820);
    addTearDown(t.view.reset);
    final long = '📚资料' * 100;
    await showChat(
        t,
        ChatState(currentAccountId: 'a', messages: [
          msg('tool_status', long, now),
        ]),
        brightness: Brightness.dark,
        scale: 1.8);
    final preview = t.widget<Text>(find.textContaining('📚'));
    expect(preview.data!.characters.length, lessThan(long.characters.length));
    expect(preview.data, endsWith('…'));
    expect(preview.maxLines, 1);
    expect(preview.overflow, TextOverflow.ellipsis);
    await t.tap(find.textContaining('工具调用'));
    await t.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
