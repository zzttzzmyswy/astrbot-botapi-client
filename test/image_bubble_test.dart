import 'package:astrbot_app/models/message.dart';
import 'package:astrbot_app/screens/chat/bubbles/image_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget bubble(int id, {String? path, bool failed = false}) => ImageBubble(
    m: LocalMessage(
        msgType: 'image',
        createdAt: id,
        isFromMe: failed,
        localPath: path,
        status: failed ? MessageStatus.error : MessageStatus.sent),
    bw: 240,
    isMe: failed);

Widget page(Widget child) =>
    ProviderScope(child: MaterialApp(home: Scaffold(body: child)));

void main() {
  testWidgets('本地有预览的失败图片仍可点击重试', (t) async {
    await t.pumpWidget(page(bubble(1, path: 'draft.png', failed: true)));
    expect(find.text('发送失败，点击重试'), findsOneWidget);
  });
  testWidgets('列表槽位复用不沿用旧预览，重复图片各有独立 Hero', (t) async {
    await t.pumpWidget(page(
        Column(children: [bubble(1, path: 'one'), bubble(1, path: 'one')])));
    expect(t.widgetList<Hero>(find.byType(Hero)).map((h) => h.tag).toSet(),
        hasLength(2));
    await t.pumpWidget(page(Column(children: [bubble(2)])));
    expect(find.text('点击加载图片'), findsOneWidget);
  });
}
