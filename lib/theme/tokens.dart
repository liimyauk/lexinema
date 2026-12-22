import 'package:flutter/material.dart';

/// Lexinema 排版层级（6 级字号 + 衬线词头 + 等宽数字）。
abstract final class LexType {
  static const TextStyle caption = TextStyle(
    fontSize: 11,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  static const TextStyle footnote = TextStyle(
    fontSize: 12,
    height: 1.35,
  );
  static const TextStyle body = TextStyle(
    fontSize: 13,
    height: 1.45,
  );
  static const TextStyle headline = TextStyle(
    fontSize: 15,
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle title = TextStyle(
    fontSize: 20,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.2,
  );
  static const TextStyle display = TextStyle(
    fontSize: 30,
    height: 1.1,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
  );

  /// 时间码、评分与角标数字使用等宽数字，避免跳动。
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  /// 词典词头衬线体（macOS 实测存在 Georgia，回退 New York / Times New Roman）。
  static const String serifFontFamily = 'Georgia';
  static const List<String> serifFontFallback = [
    'New York',
    'Times New Roman',
    'serif',
  ];

  static const TextStyle serifHeadword = TextStyle(
    fontSize: 21,
    height: 1.2,
    fontWeight: FontWeight.w600,
    fontFamily: serifFontFamily,
    fontFamilyFallback: serifFontFallback,
  );
}

/// 4pt 间距网格。
abstract final class LexSpace {
  static const double xs = 4.0;
  static const double sm = 8.0;
  static const double md = 12.0;
  static const double lg = 16.0;
  static const double xl = 24.0;
  static const double xxl = 32.0;
  static const double gutter = 28.0;
}

/// 语义化动效节奏与缓动曲线。
abstract final class LexMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration base = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 360);
  static const Curve enter = Cubic(0.2, 0.8, 0.2, 1.0);
  static const Curve exit = Cubic(0.4, 0.0, 1.0, 1.0);
}
