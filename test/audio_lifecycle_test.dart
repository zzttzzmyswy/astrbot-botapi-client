import 'dart:async';
import 'dart:io';
import 'package:astrbot_app/providers/config_provider.dart';
import 'package:astrbot_app/providers/platform_providers.dart';
import 'package:astrbot_app/services/config_service.dart';
import 'package:astrbot_app/screens/chat_screen.dart';
import 'package:astrbot_app/screens/chat/voice_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:astrbot_app/models/message.dart';
import 'package:astrbot_app/services/audio_playback_service.dart';
import 'package:astrbot_app/services/audio_service.dart';
import 'package:astrbot_app/services/platform/permission_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Permission extends Fake implements PermissionService {
  @override
  Future<bool> hasMic() async => true;
  bool granted = true;
  @override
  Future<bool> requestMic() async => granted;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  void accept(String name) => messenger.setMockMethodCallHandler(
      MethodChannel(name), (call) async => null);
  setUp(() {
    accept('xyz.luan/audioplayers.global');
    accept('xyz.luan/audioplayers.global/events');
    messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers'), (call) async {
      if (call.method == 'create') {
        accept('xyz.luan/audioplayers/events/${call.arguments["playerId"]}');
      }
      return null;
    });
  });

  test('连续录制不会改写上一条语音的播放及重试文件', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    PathProviderPlatform.instance = _Paths(dir.path);
    var path = '';
    var count = 0;
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'), (call) async {
      if (call.method == 'create') {
        accept('com.llfbandit.record/events/${call.arguments["recorderId"]}');
      }
      if (call.method == 'start') {
        path = call.arguments['path'];
        File(path).writeAsStringSync('${++count}');
      }
      if (call.method == 'stop') return path;
      return null;
    });
    final service = AudioService(_Permission());
    addTearDown(service.dispose);
    await service.startRecording();
    final first = await service.stopRecording();
    await service.startRecording();
    final second = await service.stopRecording();
    expect(first!.readAsStringSync(), '1');
    expect(second!.readAsStringSync(), '2');
  });

  test('语音文件不可用时清空播放键并回到空闲', () async {
    final player = AudioPlaybackNotifier();
    addTearDown(player.dispose);
    await player.enqueue(
        const LocalMessage(msgType: 'audio', isFromMe: false, createdAt: 1));
    expect(player.state.currentKey, isNull);
    expect(player.state.playerState, isNull);
  });

  test('系统中断录音导致 stop 失败时丢弃本次录音', () async {
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'), (call) async {
      if (call.method == 'stop') throw PlatformException(code: 'interrupted');
      return null;
    });
    final service = AudioService(_Permission());
    addTearDown(service.dispose);
    expect(await service.stopRecording(), isNull);
  });

  for (final scenario in ['denied', 'cancel', 'dispose']) {
    testWidgets('长按录音 $scenario 不保留错误录制状态或临时文件', (t) async {
      SharedPreferences.setMockInitialValues({'prefs_version': 3});
      final config = ConfigService();
      await config.init();
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      PathProviderPlatform.instance = _Paths(dir.path);
      final stop = Completer<String?>();
      File? recording;
      messenger.setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.record/messages'), (call) async {
        if (call.method == 'create') {
          accept('com.llfbandit.record/events/${call.arguments["recorderId"]}');
        }
        if (call.method == 'start') {
          recording = File(call.arguments['path'])..writeAsStringSync('voice');
        }
        if (call.method == 'stop') return stop.future;
        return null;
      });
      await t.pumpWidget(ProviderScope(overrides: [
        configServiceProvider.overrideWithValue(config),
        permissionProvider
            .overrideWithValue(_Permission()..granted = scenario != 'denied'),
      ], child: const MaterialApp(home: ChatScreen())));
      await t.pump();
      final g = await t
          .startGesture(t.getCenter(find.byIcon(Icons.mic_none_rounded)));
      await t.pump(const Duration(milliseconds: 550));
      await t.pump();
      if (scenario == 'denied') {
        expect(find.byType(VoiceOverlay), findsNothing);
        await g.up();
        await t.pumpWidget(const SizedBox());
        await t.pump();
        return;
      }
      expect(find.byType(VoiceOverlay), findsOneWidget);
      await g.moveBy(const Offset(0, -100));
      await g.up();
      await t.pump();
      if (scenario == 'dispose') await t.pumpWidget(const SizedBox());
      stop.complete(recording!.path);
      await t.pump();
      expect(t.takeException(), isNull);
      expect(recording!.existsSync(), isFalse);
      expect(find.byType(VoiceOverlay), findsNothing);
      await t.pumpWidget(const SizedBox());
      // record 的 EventChannel 注销经过真实事件队列，待其释放全局录音锁。
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
    });
  }
}
