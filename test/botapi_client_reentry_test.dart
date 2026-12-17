// test/botapi_client_reentry_test.dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:astrbot_app/services/botapi_client.dart';

http.StreamedResponse _resp(Stream<List<int>> s) => http.StreamedResponse(
      http.ByteStream(s),
      200,
      headers: {'content-type': 'text/event-stream'},
    );

List<int> _bytes(String s) => utf8.encode(s);

const _delta = 'event: message\n'
    'data: {"message_id":"m","type":"text","content":"A","streaming":true}\n\n';

/// 通过覆写 sendRequest 注入两条假流，模拟同 client 两次 connect() 重叠。
class _SpyClient extends BotApiClient {
  final Future<http.StreamedResponse> Function() _send;
  _SpyClient({required Future<http.StreamedResponse> Function() send})
      : _send = send,
        super(serverUrl: 'http://x', token: 't');

  @override
  Future<http.StreamedResponse> sendRequest(
      http.Client client, http.Request request) async {
    client.close(); // 测试不真正用 client，关掉避免资源告警
    return _send();
  }
}

void main() {
  test('重叠 connect() 不重复投递事件：旧 parse 被世代号超越而退出', () async {
    final ctrlA = StreamController<List<int>>();
    final ctrlB = StreamController<List<int>>();
    final sends = <StreamController<List<int>>>[ctrlA, ctrlB];
    var i = 0;
    final client = _SpyClient(send: () async => _resp(sends[i++].stream));
    final recv = <String>[];
    final sub = client.events.listen((e) {
      if (e.content != null) recv.add(e.content!);
    });

    final c1 = client.connect(); // 第一轮，消费 ctrlA
    await Future.delayed(const Duration(milliseconds: 30)); // 让 _parseStream 启动
    final c2 = client.connect(); // 第二轮超越（gen=2），令第一轮 parse 退出
    await Future.delayed(const Duration(milliseconds: 30));

    // 两条流都投同一条 delta（模拟服务端对两条连接各自投递一份）
    ctrlA.add(_bytes(_delta));
    ctrlB.add(_bytes(_delta));
    await Future.delayed(const Duration(milliseconds: 60));

    await ctrlA.close();
    await ctrlB.close();
    await c1;
    await c2;
    await sub.cancel();

    // 修复后：第一轮 parse 已被超越退出，仅第二轮投递一次 → 'A' 恰好 1 个。
    // 修复前会 2 个（两个 parse 都把 'A' add 进同一 controller）。
    expect(recv.where((c) => c == 'A').length, 1,
        reason: '重叠 connect 不得让同一条 delta 被投递多次');
  });

  test('分字节 UTF8、无 event、坏帧、多 data、注释和 CRLF 均按事件边界隔离', () async {
    final bytes = utf8.encode('data: {"content":"中文"}\r\n\r\n'
        'event: message\ndata: {"content":1\ndata: 2}\n\n'
        'bad: ignore\nevent: message\ndata: {"type":"text",\n: comment\ndata: "content":"好"}\n\n'
        'event: ping\n\n');
    final c = _SpyClient(
        send: () async => _resp(Stream.fromIterable(bytes.map((b) => [b]))));
    final events = c.events.map((e) => [e.event, e.content]).toList();
    await c.connect();
    await Future<void>.delayed(Duration.zero);
    await c.dispose();
    expect(await events, [
      ['message', '中文'],
      ['message', '好'],
      ['ping', null]
    ]);
  });

  test('503 退避重连，401 停止，响应流被取消', () async {
    for (final code in [503, 401]) {
      var cancelled = false;
      final body = StreamController<List<int>>(onCancel: () {
        cancelled = true;
      });
      final c = _SpyClient(
          send: () async => http.StreamedResponse(body.stream, code));
      final states = c.state.map((s) => s.name).toList();
      await c.connect();
      await c.dispose();
      expect(
          (await states).last, code == 503 ? 'reconnecting' : 'disconnected');
      expect(cancelled, isTrue);
    }
  });

  test('dispose 期间晚到的握手不再启动流', () async {
    final gate = Completer<http.StreamedResponse>();
    final c = _SpyClient(send: () => gate.future);
    final attempt = c.connect();
    await c.dispose();
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () {
      cancelled = true;
    });
    gate.complete(_resp(body.stream));
    await attempt;
    expect(cancelled, isTrue);
  });

  testWidgets('握手失败后新一轮接管，旧重试不会再占用新连接', (tester) async {
    var calls = 0;
    final stream = StreamController<List<int>>.broadcast();
    final c = _SpyClient(send: () async {
      if (++calls == 1) throw http.ClientException('offline');
      return _resp(stream.stream);
    });
    final first = c.connect();
    await tester.pump();
    await c.connect();
    await tester.pump(const Duration(seconds: 4));
    await first;
    await c.dispose();
    await stream.close();
    expect(calls, 2);
  });
}
