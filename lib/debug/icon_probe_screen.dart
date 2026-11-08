import 'package:flutter/material.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

/// 图标对形探针页:LEXINEMA_ICON_PROBE=1 时替代主页启动,
/// 用真实字体管线渲染候选图标,供与原版截图逐形比对。
class IconProbeScreen extends StatelessWidget {
  const IconProbeScreen({super.key});

  static const candidates = <String, List<IconData>>{
    'play': [
      IconsaxPlusLinear.play,
      IconsaxPlusBold.play,
      IconsaxPlusLinear.play_circle,
      IconsaxPlusBold.play_circle,
    ],
    'server': [
      IconsaxPlusLinear.driver,
      IconsaxPlusBold.driver,
      IconsaxPlusLinear.driver_2,
      IconsaxPlusBold.driver_2,
      IconsaxPlusLinear.element_3,
      IconsaxPlusBold.element_3,
      IconsaxPlusLinear.category,
      IconsaxPlusLinear.category_2,
      IconsaxPlusLinear.save_2,
      IconsaxPlusLinear.box,
      IconsaxPlusLinear.grid_8,
      IconsaxPlusLinear.status,
      IconsaxPlusLinear.hierarchy,
    ],
    'arrow': [
      IconsaxPlusLinear.arrow_down_1,
      IconsaxPlusLinear.arrow_down_2,
      IconsaxPlusLinear.arrow_circle_down,
      IconsaxPlusLinear.arrow_square_down,
    ],
    'misc': [
      IconsaxPlusLinear.heart,
      IconsaxPlusLinear.search_normal,
      IconsaxPlusLinear.setting_2,
      IconsaxPlusLinear.folder_2,
      IconsaxPlusLinear.folder,
    ],
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2A2928),
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final e in candidates.entries) ...[
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(e.key,
                    style: const TextStyle(
                        fontSize: 16,
                        color: Colors.amber,
                        fontWeight: FontWeight.bold)),
              ),
              Wrap(
                children: [
                  for (final icon in e.value)
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Icon(icon, size: 30, color: Colors.white),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
