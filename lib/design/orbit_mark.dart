import 'package:flutter/material.dart';
import 'tokens.dart';

/// 空会话与首次连接共用的星轨标记。
class OrbitMark extends StatelessWidget {
  const OrbitMark({super.key, this.icon = Icons.auto_awesome_rounded});
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return SizedBox(
      width: 148,
      height: 112,
      child: Stack(alignment: Alignment.center, children: [
        DecoratedBox(
          decoration:
              BoxDecoration(shape: BoxShape.circle, color: c.primarySoft),
          child: const SizedBox.square(dimension: 98),
        ),
        Transform.rotate(
          angle: -.38,
          child: Container(
            width: 144,
            height: 62,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(72),
              border: Border.all(color: c.primary.withValues(alpha: .42)),
            ),
          ),
        ),
        Container(
          width: 66,
          height: 66,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: c.bubbleMineGradient),
            boxShadow: AppShadows.mine(c.primary),
          ),
          child: Icon(icon, size: 34, color: c.bubbleMineText),
        ),
        Positioned(
            top: 11,
            right: 24,
            child: Icon(Icons.star_rounded, color: c.warning, size: 19)),
        Positioned(
            bottom: 17,
            left: 12,
            child: Icon(Icons.circle, color: c.primary, size: 9)),
      ]),
    );
  }
}
