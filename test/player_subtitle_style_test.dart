import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/player_subtitle_style.dart';

/// 播放器字幕样式（原版 1.2.0 `settings.player.subtitleStyle` 的单键 JSON）。
///
/// 钉住四件事：默认值、往返编码、坏值回落、以及两个夹取（不透明度 0–1、
/// 位置 0–40%）。字段名属 D5（AOT 无法恢复键序），因此这里也顺便锁定我们
/// 自己写下去的键序，避免以后改动悄悄破坏已落盘的偏好。
void main() {
  test('默认值与原版样式同源（浅灰字 / 黑底 55% / 贴底 8%）', () {
    const f = PlayerSubtitleStyle.fallback;
    expect(f.fontColor, 0xFFD8D8D8);
    expect(f.backgroundColor, 0xFF000000);
    expect(f.backgroundOpacity, 0.55);
    expect(f.positionPercent, 8);
  });

  test('编码是固定键序的单键 JSON', () {
    const style = PlayerSubtitleStyle(
      fontColor: 0xFFFFFFFF,
      backgroundColor: 0xFF000000,
      backgroundOpacity: 0.4,
      positionPercent: 12,
    );
    expect(
      style.encode(),
      '{"fontColor":4294967295,"backgroundColor":4278190080,'
      '"backgroundOpacity":0.4,"positionPercent":12.0}',
    );
    // 键序即 Dart Map 字面量顺序（原版逐字节对账依赖它）。
    expect(jsonDecode(style.encode()).keys.toList(),
        <String>['fontColor', 'backgroundColor', 'backgroundOpacity', 'positionPercent']);
  });

  test('往返：encode → decode 完全还原', () {
    const style = PlayerSubtitleStyle(
      fontColor: 0xFFFFD60A,
      backgroundColor: 0xFF1B1B1D,
      backgroundOpacity: 0.25,
      positionPercent: 24,
    );
    expect(PlayerSubtitleStyle.decode(style.encode()), style);
  });

  test('空值与损坏值回落默认（不抛错）', () {
    for (final raw in <String?>[null, '', '   ', 'not json', '[]', '{"a":1}']) {
      expect(PlayerSubtitleStyle.decode(raw), PlayerSubtitleStyle.fallback,
          reason: 'raw=$raw');
    }
  });

  test('缺字段按默认补齐；类型宽容（String / num / double 都可）', () {
    final partial = PlayerSubtitleStyle.fromJson(<String, Object?>{
      'fontColor': '4292401368',
      'backgroundOpacity': 1,
    });
    expect(partial.fontColor, 0xFFD8D8D8);
    expect(partial.backgroundOpacity, 1.0);
    expect(partial.positionPercent, PlayerSubtitleStyle.fallback.positionPercent);
  });

  test('越界夹取：不透明度 0–1、位置 0–40%', () {
    final tooMuch = PlayerSubtitleStyle.fromJson(<String, Object?>{
      'backgroundOpacity': 3.5,
      'positionPercent': 90,
    });
    expect(tooMuch.backgroundOpacity, 1.0);
    expect(tooMuch.positionPercent, PlayerSubtitleStyle.maxPositionPercent);

    final negative = PlayerSubtitleStyle.fromJson(<String, Object?>{
      'backgroundOpacity': -1,
      'positionPercent': -20,
    });
    expect(negative.backgroundOpacity, 0.0);
    expect(negative.positionPercent, PlayerSubtitleStyle.minPositionPercent);
  });

  test('copyWith 只改指定字段，其余保持；等值语义按值比较', () {
    const base = PlayerSubtitleStyle.fallback;
    final moved = base.copyWith(positionPercent: 30);
    expect(moved.positionPercent, 30);
    expect(moved.fontColor, base.fontColor);
    expect(moved.backgroundOpacity, base.backgroundOpacity);
    expect(base.copyWith(), base);
    expect(base.copyWith().hashCode, base.hashCode);
    expect(moved == base, isFalse);
  });

  test('字号缩放常量（`settings.player.subtitleScale` 的范围）', () {
    expect(PlayerSubtitleStyle.minScale, 0.5);
    expect(PlayerSubtitleStyle.maxScale, 2.0);
    expect(PlayerSubtitleStyle.scaleStep, 0.05);
    // 档数能被 divisions 整除（滑杆步进不抖）。
    final divisions = ((PlayerSubtitleStyle.maxScale - PlayerSubtitleStyle.minScale) /
            PlayerSubtitleStyle.scaleStep)
        .round();
    expect(divisions, 30);
  });
}
