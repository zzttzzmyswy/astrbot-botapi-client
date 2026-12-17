// lib/widgets/oem_whitelist_dialog.dart
//
// 后台白名单引导对话框:展示原因 + 步骤 + 「去设置」按钮(打开系统后台管理页)。
// 用于荣耀/华为等机型 —— 其默认会冻结/杀死后台应用,是「切后台就断连、消息丢失」根因。
import 'package:flutter/material.dart';
import '../design/tokens.dart';
import '../services/device_oem_service.dart';
import '../util/oem_whitelist.dart';

class OemWhitelistDialog extends StatefulWidget {
  final OemWhitelistGuide guide;
  const OemWhitelistDialog({super.key, required this.guide});

  @override
  State<OemWhitelistDialog> createState() => _OemWhitelistDialogState();
}

class _OemWhitelistDialogState extends State<OemWhitelistDialog> {
  final _oem = const DeviceOemService();

  @override
  Widget build(BuildContext context) {
    final g = widget.guide;
    final c = AppColors.of(context);
    return AlertDialog(
      scrollable: true,
      icon: Icon(Icons.battery_saver_outlined, color: c.primary, size: 32),
      title: Text(g.title),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(g.reason, style: const TextStyle(fontSize: 14, height: 1.4)),
          const SizedBox(height: 12),
          const Text('操作步骤',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          ...g.steps.asMap().entries.map(
                (e) => Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                          radius: 11,
                          backgroundColor: c.primarySoft,
                          child: Text('${e.key + 1}',
                              style: TextStyle(
                                  color: c.primary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700))),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(e.value,
                            style: const TextStyle(fontSize: 14, height: 1.55)),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.settings, size: 18),
          label: const Text('去设置'),
          onPressed: () async {
            await _oem.openAppLaunchSettings();
            if (context.mounted) Navigator.pop(context, true);
          },
        ),
      ],
    );
  }
}
