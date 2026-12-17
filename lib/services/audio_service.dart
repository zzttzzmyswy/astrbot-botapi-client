// lib/services/audio_service.dart
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'platform/permission_service.dart';

class AudioService {
  final _recorder = AudioRecorder();
  String? _recordingPath;
  final PermissionService _permission;

  AudioService(this._permission);

  Future<bool> hasPermission() async => _permission.hasMic();

  Future<bool> startRecording() async {
    if (!await _permission.requestMic()) return false; // 未授权不录
    final dir = await getTemporaryDirectory();
    // AAC-LC(m4a)：Android 原生 MediaCodec 编码，体积约为同采样率 WAV 的 1/20，
    // 长录音不再动辄几十 MB。单声道 64kbps 对语音足够，上传/试听均正常。
    // 上传、重试和播放都持有此路径，下一次录音不得覆盖它。
    _recordingPath =
        '${dir.path}/voice_${DateTime.now().microsecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 64000,
        sampleRate: 44100,
        numChannels: 1,
      ),
      path: _recordingPath!,
    );
    return true;
  }

  Future<File?> stopRecording() async {
    final String? path;
    try {
      path = await _recorder.stop();
    } on PlatformException {
      return null; // 系统中断录音，无可发送的文件
    }
    if (path != null && File(path).existsSync()) {
      return File(path);
    }
    return null;
  }

  /// 复用内部单一 recorder 暴露振幅流,避免调用方再 new 一个 AudioRecorder。
  Stream<Amplitude> amplitudeStream(Duration interval) {
    return _recorder.onAmplitudeChanged(interval);
  }

  Future<void> dispose() => _recorder.dispose();
}
