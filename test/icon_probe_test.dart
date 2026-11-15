import 'dart:io';
import 'dart:ui' show loadFontFromList;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

/// 图标对形探针:flutter test --update-goldens 渲染候选图标网格。
/// Flutter SDK 里 material 字体的绝对路径。
///
/// `flutter test` 会把自己导出的 `FLUTTER_ROOT` 传进测试进程；缺该变量时按
/// `Platform.resolvedExecutable`（引擎 dart）回退两级。**不写死绝对路径**：
/// 目录搬家/换机器时路径失效，golden 会整块花成黑块（P21 本机实测）。
String _materialFontPath(String fileName) {
  final root = Platform.environment['FLUTTER_ROOT'];
  final sdkRoot = (root != null && root.isNotEmpty)
      ? root
      : File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.path;
  return '$sdkRoot/bin/cache/artifacts/material_fonts/$fileName';
}

void main() {
  const iconFontDir =
      '/Users/liimyauk/.pub-cache/hosted/pub.dev/iconsax_plus-1.0.0/fonts';
  // 字体路径按 **SDK 相对**求（不写死机器上的绝对路径：目录搬过家
  // 就找不到文件，golden 会整块花掉——P21 本机实测踩坑）。
  final roboto = _materialFontPath('Roboto-Regular.ttf');

  const candidates = <String, IconData>{
      // 视频 图标候选
      'L.play': IconsaxPlusLinear.play,
      'B.play': IconsaxPlusBold.play,
      'L.playCricle': IconsaxPlusLinear.play_circle,
      'B.playCricle': IconsaxPlusBold.play_circle,
      // 服务器(双横条机架)候选
      'L.driver': IconsaxPlusLinear.driver,
      'B.driver': IconsaxPlusBold.driver,
      'L.driver_2': IconsaxPlusLinear.driver_2,
      'B.driver_2': IconsaxPlusBold.driver_2,
      'L.element_3': IconsaxPlusLinear.element_3,
      'B.element_3': IconsaxPlusBold.element_3,
      'L.category': IconsaxPlusLinear.category,
      'L.category2': IconsaxPlusLinear.category_2,
      'L.save2': IconsaxPlusLinear.save_2,
      'L.box': IconsaxPlusLinear.box,
      'L.grid8': IconsaxPlusLinear.grid_8,
      'L.status': IconsaxPlusLinear.status,
      'L.hierarchy': IconsaxPlusLinear.hierarchy,
      // 分组箭头候选
      'L.arrow_down_1': IconsaxPlusLinear.arrow_down_1,
      'L.arrow_down_2': IconsaxPlusLinear.arrow_down_2,
      'L.arrowCircleDown': IconsaxPlusLinear.arrow_circle_down,
      'L.arrowSquareDown': IconsaxPlusLinear.arrow_square_down,
      // 其余核对
      'L.heart': IconsaxPlusLinear.heart,
      'L.search_normal': IconsaxPlusLinear.search_normal,
      'L.setting_2': IconsaxPlusLinear.setting_2,
      'L.folder_2': IconsaxPlusLinear.folder_2,
      'L.folder': IconsaxPlusLinear.folder,
    };
    final widget = MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF2A2928),
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 130 * 7.0,
            child: Wrap(
              children: [
                for (final e in candidates.entries)
                  SizedBox(
                    width: 130,
                    height: 90,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(e.value, size: 30, color: Colors.white),
                        const SizedBox(height: 8),
                        Text(e.key,
                            style: const TextStyle(
                                fontSize: 11, color: Colors.white)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    testWidgets('render icon probe grid', (tester) async {
    // TTF 内部 family 名为 IconsaxLinear/Bold;包 pubspec 又以 IconsaxPlus* 暴露,
    // 两个名字都注册;字体加载必须跑在 runAsync(真实异步)里,否则测试区不生效。
    await tester.runAsync(() async {
      final linear =
          File('$iconFontDir/IconsaxPlusLinear.ttf').readAsBytesSync();
      final bold = File('$iconFontDir/IconsaxPlusBold.ttf').readAsBytesSync();
      await loadFontFromList(linear, fontFamily: 'IconsaxLinear');
      await loadFontFromList(linear, fontFamily: 'IconsaxPlusLinear');
      await loadFontFromList(bold, fontFamily: 'IconsaxBold');
      await loadFontFromList(bold, fontFamily: 'IconsaxPlusBold');
      await loadFontFromList(File(roboto).readAsBytesSync(),
          fontFamily: 'Roboto');
    });
    await tester.pumpWidget(widget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/icon_probe.png'),
    );
  });
}
