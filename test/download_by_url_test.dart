// test/download_by_url_test.dart
//
// BotApiHttp.downloadByUrl 端到端（进程内 HttpServer + 假 path_provider）：
// 首次下载时 .part 尚不存在。旧实现一上来 `await part.length()`，对不存在的
// 文件抛 PathNotFoundException，被外层 catch 吞成 null —— 所有首次媒体下载
// 都失败，对方发来的图片/文件/语音永远停在占位态。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:astrbot_app/services/botapi_http.dart';

class _FakePaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  late HttpServer server;
  late Directory tmp;
  final payload = List<int>.generate(4096, (i) => i % 251);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dl_by_url');
    PathProviderPlatform.instance = _FakePaths(tmp.path);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(payload);
      req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  test('首次下载（无 .part）成功落盘并返回文件', () async {
    final base = 'http://127.0.0.1:${server.port}';
    final h = BotApiHttp(serverUrl: base, token: 't');
    final f = await h.downloadByUrl('$base/files/pic.png');
    expect(f, isNotNull);
    expect(await f!.readAsBytes(), payload);
    expect(File('${f.path}.part').existsSync(), isFalse);
  });

  Future<String> serve(void Function(HttpRequest) handler) async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => s.close(force: true));
    s.listen(handler);
    return 'http://127.0.0.1:${s.port}';
  }

  test('仅同源媒体发送 Bearer，跨端口和跳转不携带', () async {
    final auth = <String?>[];
    final external = await serve((r) {
      auth.add(r.headers.value('authorization'));
      r.response.add(payload);
      r.response.close();
    });
    final base = await serve((r) {
      auth.add(r.headers.value('authorization'));
      r.response.redirect(Uri.parse('$external/target'));
    });
    final h = BotApiHttp(serverUrl: base, token: 'local');
    expect(await h.downloadByUrl('$external/file'), isNotNull);
    expect(await h.downloadByUrl('/redirect'), isNotNull);
    expect(auth, [null, 'Bearer local', null]);
  });

  test('同名不同 URL/账户不命中旧文件，同一资源并发只请求一次', () async {
    var calls = 0;
    final base = await serve((r) {
      r.response.write(++calls);
      r.response.close();
    });
    final a = BotApiHttp(serverUrl: base, token: 'a');
    final b = BotApiHttp(serverUrl: base, token: 'b');
    final first = await a.downloadByUrl('/a/doc.pdf');
    final next = await a.downloadByUrl('/b/doc.pdf');
    final copies = await Future.wait(
        List.generate(10, (_) => b.downloadByUrl('/b/doc.pdf')));
    expect(calls, 3);
    expect(await first!.readAsString(), '1');
    expect(await next!.readAsString(), '2');
    expect(copies.every((f) => f?.readAsStringSync() == '3'), isTrue);
  });

  test('416 已收全可收尾，200 忽略 Range 时进度从零开始，错位 206 不拼接', () async {
    var mode = 200;
    final base = await serve((r) {
      final res = r.response;
      res.statusCode = mode;
      if (mode == 416) {
        res.headers.set('content-range', 'bytes */4');
      } else {
        if (mode == 206) res.headers.set('content-range', 'bytes 1-2/3');
        res.contentLength = 4;
        res.add([1, 2, 3, 4]);
      }
      res.close();
    });
    final h = BotApiHttp(serverUrl: base, token: 'a');
    final file = (await h.downloadByUrl('/file'))!;
    final part = await file.rename('${file.path}.part');
    mode = 416;
    expect((await h.downloadByUrl('/file'))?.readAsBytesSync(), [1, 2, 3, 4]);
    await file.rename(part.path);
    mode = 200;
    var progress = 0;
    await h.downloadByUrl('/file', onProgress: (n, t) => progress = n);
    expect(progress, 4);
    await file.rename(part.path);
    mode = 206;
    expect(await h.downloadByUrl('/file'), isNull);
    expect(part.readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('401 不触发额外鉴权或历史请求', () async {
    var calls = 0;
    final base = await serve((r) {
      calls++;
      r.response.statusCode = 401;
      r.response.close();
    });
    final h = BotApiHttp(serverUrl: base, token: 't');
    await Future.wait<Object>([h.auth(), h.fetchHistory()]);
    expect(calls, 2);
  });

  test('上传文件已被系统清理时返回可重试错误', () async {
    final h =
        BotApiHttp(serverUrl: 'http://127.0.0.1:${server.port}', token: 't');
    final result =
        await h.uploadFile(File('${tmp.path}/missing'), 'text/plain');
    expect(result.error, isNotEmpty);
  });

  test('分块确认偏移不一致立即停止，不提交错误合并', () async {
    var calls = 0;
    final base = await serve((r) async {
      await r.drain<void>();
      calls++;
      r.response.headers.contentType = ContentType.json;
      r.response.write('{"offset":20000000}');
      r.response.close();
    });
    final h = BotApiHttp(serverUrl: base, token: 't');
    final file = File('${tmp.path}/big.bin');
    file.openSync(mode: FileMode.write)
      ..truncateSync(11 * 1024 * 1024)
      ..closeSync();
    final progress = <int>[];
    final r = await h.uploadFile(file, 'application/octet-stream',
        onProgress: (n, t) => progress.add(n));
    expect(r.error, isNotNull);
    expect(calls, 1);
    expect(progress.every((n) => n <= 5 * 1024 * 1024), isTrue);
  });

  test('短生命周期 REST 请求完成后释放底层连接', () async {
    final sockets = <Socket>{};
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      for (final s in sockets) {
        s.destroy();
      }
      await server.close();
    });
    final closed = Completer<void>();
    var done = 0;
    server.listen((s) {
      sockets.add(s);
      var responded = false;
      s.listen((data) {
        if (responded) return;
        responded = true;
        s.write(
            'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}');
      }, onDone: () {
        s.destroy();
        if (++done == 6) closed.complete();
      });
    });
    final h =
        BotApiHttp(serverUrl: 'http://127.0.0.1:${server.port}', token: 't');
    await Future.wait<Object?>([
      h.auth(),
      h.fetchHistory(),
      h.createSession('s'),
      h.renameSession('s', 'new'),
      h.deleteSession('s'),
      h.sendMessage(text: 'x')
    ]);
    await closed.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    expect(done, 6);
  });
}
