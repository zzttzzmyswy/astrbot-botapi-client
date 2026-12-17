import 'package:astrbot_app/screens/chat/bubbles/streaming_bubble.dart';
import 'package:astrbot_app/screens/setup_screen.dart';
import 'package:astrbot_app/design/theme.dart';
import 'package:astrbot_app/design/tokens.dart';
import 'package:astrbot_app/models/message.dart';
import 'package:astrbot_app/screens/chat/app_bar.dart';
import 'package:astrbot_app/screens/chat/bubbles/message_bubble.dart';
import 'package:astrbot_app/screens/chat/input_bar.dart';
import 'package:astrbot_app/screens/chat/markdown/code_block.dart';
import 'package:astrbot_app/screens/chat/voice_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget narrow(Widget body, {PreferredSizeWidget? bar}) => ProviderScope(
    child: MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Center(
            child: SizedBox(
                width: 360,
                child: MediaQuery(
                    data: const MediaQueryData(
                        size: Size(360, 600),
                        textScaler: TextScaler.linear(1.8)),
                    child: Scaffold(appBar: bar, body: body))))));

void main() {
  for (final c in [AppColors.light, AppColors.dark]) {
    test('小字、主按钮与气泡文字对比度至少 4.5（${c.background}）', () {
      for (final (text, bg) in [
        (c.textTertiary, c.background),
        (c.textTertiary, c.surfaceMuted),
        (c.primary, c.primarySoft),
        (c.onPrimary, c.primary),
        (c.error, c.surface),
        for (final stop in c.bubbleMineGradient) (c.bubbleMineText, stop)
      ]) {
        final l = [text.computeLuminance(), bg.computeLuminance()]..sort();
        expect((l.last + 0.05) / (l.first + 0.05), greaterThanOrEqualTo(4.5),
            reason: '$text on $bg');
      }
    });
  }
  testWidgets('失败图片仅显示一条重试提示，时间仍可见', (t) async {
    const msg = LocalMessage(
        msgType: 'image',
        isFromMe: true,
        status: MessageStatus.error,
        createdAt: 1000);
    await t.pumpWidget(
        narrow(const MessageBubble(m: msg, maxWidth: 316, isDark: true)));
    expect(find.textContaining('发送失败'), findsOneWidget);
    expect(find.text(hhmm(msg.createdAt)), findsOneWidget);
  });
  testWidgets('窄屏放大文字时长会话标题和流式状态不溢出', (t) async {
    await t.pumpWidget(narrow(const SizedBox(),
        bar: ChatAppBar(
            connected: true,
            isDark: true,
            accountName: '研究笔记' * 20,
            sessionName: '会话' * 30,
            streaming: true,
            onToggleAutoPlay: () {})));
    expect(t.takeException(), isNull);
  });
  testWidgets('窄屏录音与上划取消提示不溢出', (t) async {
    for (final cancel in [false, true]) {
      await t.pumpWidget(
          narrow(VoiceOverlay(amplitude: .9, isCancel: cancel, isDark: true)));
      expect(t.takeException(), isNull);
    }
  });
  testWidgets('麦克风 48dp 热区边缘长按并移动仍可录音', (t) async {
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);
    final events = <String>[];
    await t.pumpWidget(narrow(ChatInputBar(
        send: () {},
        showAttachment: () {},
        controller: ctrl,
        focusNode: focus,
        isDark: true,
        hasText: false,
        onVoiceStart: () => events.add('start'),
        onVoiceMove: (_) => events.add('move'),
        onVoiceEnd: () => events.add('end'),
        onPickSlash: (_) {})));
    final g = await t.startGesture(
        t.getCenter(find.byIcon(Icons.mic_none_rounded)) + const Offset(23, 0));
    await t.pump(const Duration(milliseconds: 700));
    await g.moveBy(const Offset(0, -90));
    await g.up();
    expect(events, containsAllInOrder(['start', 'move', 'end']));
  });
  testWidgets('窄屏长代码复制原文且反馈在切换代码后清除', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    Widget block(String code) => narrow(CodeBlockView(
        code: code,
        language: 'python' * 8,
        fg: AppColors.dark.textPrimary,
        isDark: true));
    final source = 'print("示例")' * 100;
    await t.pumpWidget(block(source));
    await t.tap(find.text('复制'));
    await t.pumpAndSettle();
    expect(copied, source);
    expect(find.text('已复制'), findsOneWidget);
    await t.pumpWidget(block('pass'));
    await t.pumpAndSettle();
    expect(find.text('已复制'), findsNothing);
    await t.pump(const Duration(seconds: 2));
  });
  testWidgets('未闭合公式块保留换行，补齐后长公式可以横向滚动', (t) async {
    final pending = r'$$' '\n${"a+" * 40}b';
    Widget message(String text) => narrow(StreamingBubble(
          text: text,
          bw: 320,
          isDark: true,
        ));
    await t.pumpWidget(message(pending));
    expect(find.text(pending), findsOneWidget);
    await t.pumpWidget(message('$pending\n' r'$$'));
    expect(find.text(pending), findsNothing);
    final scroll = t.stateList<ScrollableState>(find.byType(Scrollable));
    expect(
        scroll.any((s) =>
            axisDirectionToAxis(s.position.axisDirection) == Axis.horizontal &&
            s.position.maxScrollExtent > 0),
        isTrue);
  });

  testWidgets('360dp 长地址和长文件名在大字号下不挤掉分享入口', (t) async {
    final url = 'https://example.org/${"query" * 80}';
    await t.pumpWidget(narrow(SingleChildScrollView(
        child: Column(children: [
      for (final type in ['text', 'file'])
        MessageBubble(
            m: LocalMessage(
                msgType: type,
                content: type == 'file' ? '$url.docx' : url,
                createdAt: 1,
                isFromMe: false),
            maxWidth: 320,
            isDark: true),
    ]))));
    expect(t.takeException(), isNull);
    expect(find.text('DOCX'), findsOneWidget);
    expect(find.text('点击打开 / 分享'), findsOneWidget);
  });

  testWidgets('软键盘打开时首启表单仍能滚动到校验信息', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 700);
    t.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: const SetupScreen())));
    await t.showKeyboard(find.byType(TextField).last);
    final submit = find.text('开始聊天');
    await t.ensureVisible(submit);
    await t.pumpAndSettle();
    await t.tap(submit);
    await t.pumpAndSettle();
    final error = find.text('服务器地址与 Token 必填');
    await t.ensureVisible(error);
    await t.pumpAndSettle();
    expect(error.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
