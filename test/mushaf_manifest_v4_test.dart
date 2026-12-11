import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/data/original/binary_mushaf_reader.dart';
import 'package:rasikh/data/original/mushaf_manifest_format.dart';

/// A one-page manifest: one record, and [instances] of 12 (v3) or 16 (v4)
/// bytes each, over two shared sprites (a ring, and a strip of the frame).
Uint8List _manifest(int version, List<List<num>> instances) {
  final v4 = version == 4;
  final isz = v4 ? kInstanceSizeV4 : kInstanceSize;
  final se = v4 ? kSharedEntrySizeV4 : kSharedEntrySize;
  final b = ByteData(kHeaderSize + 2 * se + 24 + 18 + instances.length * isz);
  const e = Endian.little;
  var o = 0;
  b
    ..setUint32(0, kMushafManifestMagic, e)
    ..setUint8(4, version)
    ..setUint8(5, kFlagHasIds | kFlagHasPageSize | kFlagHasShared | kFlagHasLayers | kFlagHasGroups)
    ..setUint16(6, 24, e)
    ..setUint32(8, 1, e)
    ..setUint32(12, 1, e)
    ..setUint32(16, instances.length, e)
    ..setUint16(20, 2, e)
    ..setUint16(22, se, e)
    ..setUint16(24, isz, e)
    ..setUint16(26, kRecordSizeV3, e)
    ..setUint16(28, 64, e)
    ..setUint16(30, 64, e);
  o = kHeaderSize;
  // (v4's rects in f32: a frame piece's to a fraction of a texel.)
  for (final (num x, num w, int h, kind) in [(0, 20, 20, SharedKind.ayahFrame), (20.5, 36.962, 4, SharedKind.pageFrame)]) {
    if (v4) {
      b
        ..setFloat32(o, x.toDouble(), e)
        ..setFloat32(o + 8, w.toDouble(), e)
        ..setFloat32(o + 12, h.toDouble(), e)
        ..setUint8(o + 16, kind.index);
    } else {
      b
        ..setUint16(o, x.floor(), e)
        ..setUint16(o + 4, w.round(), e)
        ..setUint16(o + 6, h, e)
        ..setUint8(o + 8, kind.index);
    }
    o += se;
  }
  b
    ..setUint32(o, 0, e)
    ..setUint16(o + 4, 1, e)
    ..setUint16(o + 6, 1, e)
    ..setUint16(o + 12, 100, e)
    ..setUint16(o + 14, 200, e)
    ..setUint32(o + 16, 0, e)
    ..setUint16(o + 20, instances.length, e);
  o += 24;
  b
    ..setUint32(o, 7, e)
    ..setUint16(o + 4, 10, e)
    ..setUint16(o + 6, 10, e)
    ..setUint16(o + 8, 5, e)
    ..setUint16(o + 10, 5, e)
    ..setUint8(o + 17, PageGroup.surah);
  o += 18;
  for (final q in instances) {
    b
      ..setUint32(o, q[0].toInt(), e)
      ..setUint16(o + 4, q[1].toInt(), e);
    if (v4) {
      b
        ..setInt16(o + 6, (q[2] * kInstanceTurnOne).round(), e)
        ..setInt16(o + 8, (q[3] * kInstanceTurnOne).round(), e)
        ..setInt16(o + 10, (q[4] * 4).round(), e)
        ..setInt16(o + 12, (q[5] * 4).round(), e)
        ..setUint8(o + 14, q[6].toInt());
    } else {
      b
        ..setUint16(o + 6, (q[2] * kInstanceScaleOne).round(), e)
        ..setInt16(o + 8, (q[4] * 4).round(), e)
        ..setInt16(o + 10, (q[5] * 4).round(), e);
    }
    o += isz;
  }
  return b.buffer.asUint8List();
}

void main() {
  test('v4: a turned instance, its group and its box', () {
    final r = MushafReader(_manifest(4, [
      [1, 0, 1, 0, 30.25, 40.5, PageGroup.text],
      // A strip turned a quarter: it runs down from (90, 10), to its left.
      [2, 1, 0, 1, 90, 10, PageGroup.border],
      [3, 1, -.72, 0, 50, 60, PageGroup.footer],
    ]));
    final p = r.page(1);
    expect(p.sprites.single.group, PageGroup.surah);
    final [ring, side, half] = p.instances;
    expect((ring.scos, ring.ssin, ring.x, ring.y, ring.group), (1, 0, 30.25, 40.5, PageGroup.text));
    expect(ring.bounds(r.shared[0]), (30.25, 40.5, 50.25, 60.5));
    expect(side.group, PageGroup.border);
    expect((side.scos, side.ssin, side.scale), (0, 1, 1));
    expect(r.shared[1].sprX, 20.5);
    expect(r.shared[1].width, closeTo(36.962, 1e-4));
    expect(r.shared[1].kind, SharedKind.pageFrame);
    final (sx0, sy0, sx1, sy1) = side.bounds(r.shared[1]);
    expect([sx0, sy0, sx1, sy1], [86, 10, 90, closeTo(46.962, 1e-4)]);
    // Half a turn at 0.72: back and up from where it's put.
    expect(half.scale, closeTo(.72, 1e-4));
    final (x0, y0, x1, y1) = half.bounds(r.shared[1]);
    expect([x0, y0, x1, y1], [for (final v in [50 - 36.962 * .72, 60 - 4 * .72, 50, 60]) closeTo(v, 1e-2)]);
  });

  test('v3: unturned, the page frame the border\'s, the rest the text\'s', () {
    final r = MushafReader(_manifest(3, [
      [1, 0, .5, 0, 30, 40, 0],
      [2, 1, 1, 0, 90, 10, 0],
    ]));
    final [ring, strip] = r.page(1).instances;
    expect((ring.scos, ring.ssin, ring.scale, ring.group), (.5, 0, .5, PageGroup.text));
    expect(ring.bounds(r.shared[0]), (30, 40, 40, 50));
    expect(strip.group, PageGroup.border);
  });
}
