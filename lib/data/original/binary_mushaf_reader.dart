// READ SIDE ONLY (MUSF versions 2 to 4 — see mushaf_manifest_format.dart).
//
//   MushafReader            LAZY — recommended. Holds the raw bytes and decodes
//                            one page on demand.
//   decodeMushafManifest()  EAGER — whole book at once, tooling/debug only.
//
// RENDERING a page (two drawRawAtlas calls, see mushaf_atlas_page.dart):
//   page sprites  (page atlas):   source = (sprX, sprY, W, H), placed 1:1 at (L, T)
//   instances     (shared atlas): source = shared[i] rect,
//                                 RSTransform(scos, ssin, x, y)
//   identity of either = unpackSpriteId(id) -> surah / verse / index / type

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'mushaf_manifest_format.dart';

// ===========================================================================
// TYPES
// ===========================================================================

/// A sprite in the page atlas, drawn 1:1.
class SpriteRecord {
  const SpriteRecord({
    required this.id,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.sprX,
    required this.sprY,
    this.layer = SpriteLayer.ink,
    this.group = PageGroup.text,
  });

  final int id; // packed — unpackSpriteId(id) for surah/verse/index/type
  final int left; // page destination (px at this tier's scale)
  final int top;
  final int width; // also the atlas source width
  final int height; // also the atlas source height
  final int sprX; // atlas position
  final int sprY;

  /// v3: what colour it takes ([SpriteLayer]); v2: always ink.
  final int layer;

  /// What part of the page it is ([PageGroup]): a set with groups (Indo-Pak)
  /// has its border, margins, header and footer too; others only text.
  final int group;
}

/// One sprite of the shared atlas.
class SharedSprite {
  const SharedSprite({
    required this.sprX,
    required this.sprY,
    required this.width,
    required this.height,
    required this.kind,
    required this.value,
    this.colour = false,
  });

  /// Its rect in the shared atlas (v4: to a quarter texel, a rule cut to
  /// its length from a long line).
  final double sprX;
  final double sprY;
  final double width;
  final double height;
  final SharedKind kind;
  final int value; // the digit for SharedKind.digit

  /// In shared_colour.webp (RGBA, drawn as it is), not shared.webp (alpha,
  /// tinted): the Bahrainy set's āyah markers and banner frames.
  final bool colour;
}

/// One placement of a shared sprite on a page.
class SpriteInstance {
  const SpriteInstance({
    required this.id,
    required this.shared,
    required double scale,
    required this.x,
    required this.y,
    this.ssin = 0,
    this.group = PageGroup.text,
  }) : scos = scale;

  final int id; // packed id of the element (ayah marker: frame + digits share it)
  final int shared; // index into MushafReader.shared

  /// The turn and scale, sprite px -> page px, as an RSTransform's: an
  /// unturned one's [scos] is its scale.
  final double scos, ssin;
  final double x; // where the sprite's top-left corner goes on the page (px)
  final double y;

  /// What part of the page it is ([PageGroup]): v4 says; a v3 set's page
  /// frame and rules are the border, the rest the lines' text.
  final int group;

  /// Sprite px -> page px.
  double get scale => ssin == 0 ? scos.abs() : math.sqrt(scos * scos + ssin * ssin);

  /// Its box on the page, turned or not: left, top, right, bottom.
  (double, double, double, double) bounds(SharedSprite s) {
    if (ssin == 0 && scos > 0) {
      return (x, y, x + s.width * scos, y + s.height * scos);
    }
    final w = s.width, h = s.height;
    var x0 = x, y0 = y, x1 = x, y1 = y;
    for (final (u, v) in [(w, 0.0), (0.0, h), (w, h)]) {
      final px = x + scos * u - ssin * v, py = y + ssin * u + scos * v;
      x0 = math.min(x0, px);
      x1 = math.max(x1, px);
      y0 = math.min(y0, py);
      y1 = math.max(y1, py);
    }
    return (x0, y0, x1, y1);
  }
}

/// One page: its page-atlas sprites, its shared instances, sizes.
class PageManifest {
  const PageManifest({
    required this.pageNum,
    required this.atlasWidth,
    required this.atlasHeight,
    required this.pageWidth,
    required this.pageHeight,
    required this.sprites,
    required this.instances,
  });

  final int pageNum;
  final int atlasWidth;
  final int atlasHeight;
  final int pageWidth; // px at this tier's scale
  final int pageHeight;
  final List<SpriteRecord> sprites;
  final List<SpriteInstance> instances;
}

// ===========================================================================
// LAZY READER
// ===========================================================================

class MushafReader {
  MushafReader(this._data) : _bytes = ByteData.sublistView(_data) {
    const e = kMushafManifestEndian;
    if (_bytes.getUint32(0, e) != kMushafManifestMagic) {
      throw const FormatException('Not a mushaf binary manifest');
    }
    final version = _bytes.getUint8(4);
    if (!kMushafManifestVersions.contains(version)) {
      throw FormatException('Unsupported manifest version: $version');
    }
    _pageEntry = _bytes.getUint16(6, e);
    _pageCount = _bytes.getUint32(8, e);
    final recordCount = _bytes.getUint32(12, e);
    _sharedCount = _bytes.getUint16(20, e);
    _sharedEntry = _bytes.getUint16(22, e);
    _instanceSize = _bytes.getUint16(24, e);
    _recordSize = _bytes.getUint16(26, e);
    sharedAtlasWidth = _bytes.getUint16(28, e);
    sharedAtlasHeight = _bytes.getUint16(30, e);
    _hasLayers = _recordSize >= kRecordSizeV3 && _bytes.getUint8(5) & kFlagHasLayers != 0;
    _hasGroups = _recordSize >= kRecordSizeV3 && _bytes.getUint8(5) & kFlagHasGroups != 0;
    final colourShared = _bytes.getUint8(5) & kFlagHasColourShared != 0;

    _pageTable = kHeaderSize + _sharedCount * _sharedEntry;
    _records = _pageTable + _pageCount * _pageEntry;
    _instances = _records + recordCount * _recordSize;

    final floats = _sharedEntry >= kSharedEntrySizeV4;
    shared = List<SharedSprite>.generate(_sharedCount, (i) {
      final o = kHeaderSize + i * _sharedEntry;
      // (v4: the rect in f32, then the rest as v3's.)
      final m = floats ? o + 8 : o;
      return SharedSprite(
        sprX: floats ? _bytes.getFloat32(o, e) : _bytes.getUint16(o, e).toDouble(),
        sprY: floats ? _bytes.getFloat32(o + 4, e) : _bytes.getUint16(o + 2, e).toDouble(),
        width: floats ? _bytes.getFloat32(o + 8, e) : _bytes.getUint16(o + 4, e).toDouble(),
        height: floats ? _bytes.getFloat32(o + 12, e) : _bytes.getUint16(o + 6, e).toDouble(),
        // (A kind from a newer set: drawn, as a border would be.)
        kind: SharedKind.values.elementAtOrNull(_bytes.getUint8(m + 8)) ?? SharedKind.border,
        value: _bytes.getUint8(m + 9),
        colour: colourShared && _bytes.getUint8(m + 10) == 1,
      );
    }, growable: false);

    _indexByPageNum = HashMap<int, int>();
    for (var i = 0; i < _pageCount; i++) {
      _indexByPageNum[_bytes.getUint16(_pageTable + i * _pageEntry + 6, e)] = i;
    }
  }

  // ignore: unused_field
  final Uint8List _data; // kept alive so _bytes stays valid
  final ByteData _bytes;
  late final int _pageEntry, _pageCount, _sharedCount, _sharedEntry;
  late final int _instanceSize, _recordSize;
  late final bool _hasLayers, _hasGroups;

  /// Whether the page sprites carry layers (a v3 set: tajwīd colours).
  bool get hasLayers => _hasLayers;

  /// Whether the pages are whole, their sprites in groups ([PageGroup]):
  /// the text can be shown alone, or with the page's border and margins.
  bool get hasGroups => _hasGroups;
  late final int _pageTable, _records, _instances;
  late final Map<int, int> _indexByPageNum;

  /// The shared atlas' sprites (border, basmala, سورة, ayah frame, ٠-٩).
  late final List<SharedSprite> shared;
  late final int sharedAtlasWidth;
  late final int sharedAtlasHeight;

  int get pageCount => _pageCount;
  Iterable<int> get pageNumbers => _indexByPageNum.keys;

  /// Page canvas size in px at this tier's scale, without decoding.
  (int width, int height) pageSize(int pageNum) {
    final t = _tableOffset(pageNum);
    return (
      _bytes.getUint16(t + 12, kMushafManifestEndian),
      _bytes.getUint16(t + 14, kMushafManifestEndian),
    );
  }

  /// Decodes ONE page on demand. Hold the result while the page is on
  /// screen; don't call this every frame.
  PageManifest page(int pageNum) {
    const e = kMushafManifestEndian;
    final t = _tableOffset(pageNum);
    final firstRec = _bytes.getUint32(t, e);
    final recCount = _bytes.getUint16(t + 4, e);
    final firstInst = _bytes.getUint32(t + 16, e);
    final instCount = _bytes.getUint16(t + 20, e);

    // (An element drawn all in colour can come with an empty black part: a
    // 1 x 1 record at the page's corner. Nothing to draw, and it isn't
    // where the element is: left out.)
    final sprites = <SpriteRecord>[
      for (var k = 0; k < recCount; k++)
        if (!_empty(_records + (firstRec + k) * _recordSize)) _record(_records + (firstRec + k) * _recordSize),
    ];

    final turned = _instanceSize >= kInstanceSizeV4;
    final instances = List<SpriteInstance>.generate(instCount, (k) {
      final o = _instances + (firstInst + k) * _instanceSize;
      final id = _bytes.getUint32(o, e), sh = _bytes.getUint16(o + 4, e);
      if (turned) {
        return SpriteInstance(
          id: id,
          shared: sh,
          scale: _bytes.getInt16(o + 6, e) / kInstanceTurnOne,
          ssin: _bytes.getInt16(o + 8, e) / kInstanceTurnOne,
          x: _bytes.getInt16(o + 10, e) / kInstancePosUnits,
          y: _bytes.getInt16(o + 12, e) / kInstancePosUnits,
          group: _bytes.getUint8(o + 14),
        );
      }
      return SpriteInstance(
        id: id,
        shared: sh,
        scale: _bytes.getUint16(o + 6, e) / kInstanceScaleOne,
        x: _bytes.getInt16(o + 8, e) / kInstancePosUnits,
        y: _bytes.getInt16(o + 10, e) / kInstancePosUnits,
        group: sh < shared.length && shared[sh].kind == SharedKind.pageFrame
            ? PageGroup.border
            : PageGroup.text,
      );
    }, growable: false);

    return PageManifest(
      pageNum: pageNum,
      atlasWidth: _bytes.getUint16(t + 8, e),
      atlasHeight: _bytes.getUint16(t + 10, e),
      pageWidth: _bytes.getUint16(t + 12, e),
      pageHeight: _bytes.getUint16(t + 14, e),
      sprites: sprites,
      instances: instances,
    );
  }

  /// A record with nothing in it: 1 x 1 or less, at the page's corner.
  bool _empty(int o) {
    const e = kMushafManifestEndian;
    return _bytes.getUint16(o + 4, e) == 0 &&
        _bytes.getUint16(o + 6, e) == 0 &&
        _bytes.getUint16(o + 8, e) <= 1 &&
        _bytes.getUint16(o + 10, e) <= 1;
  }

  SpriteRecord _record(int o) {
    const e = kMushafManifestEndian;
    return SpriteRecord(
      id: _bytes.getUint32(o, e),
      left: _bytes.getUint16(o + 4, e),
      top: _bytes.getUint16(o + 6, e),
      width: _bytes.getUint16(o + 8, e),
      height: _bytes.getUint16(o + 10, e),
      sprX: _bytes.getUint16(o + 12, e),
      sprY: _bytes.getUint16(o + 14, e),
      layer: _hasLayers ? _bytes.getUint8(o + 16) : SpriteLayer.ink,
      group: _hasGroups ? _bytes.getUint8(o + 17) : PageGroup.text,
    );
  }

  int _tableOffset(int pageNum) {
    final i = _indexByPageNum[pageNum];
    if (i == null) throw RangeError('No page $pageNum in this manifest');
    return _pageTable + i * _pageEntry;
  }
}

// ===========================================================================
// EAGER DECODE (tooling/debug)
// ===========================================================================

class MushafManifest {
  MushafManifest(this.shared, this.pages);

  final List<SharedSprite> shared;

  /// In page order — `pages[0]` is page 1.
  final List<PageManifest> pages;

  PageManifest page(int pageNum) => pages[pageNum - 1];
}

MushafManifest decodeMushafManifest(Uint8List data) {
  final reader = MushafReader(data);
  final nums = reader.pageNumbers.toList()..sort();
  return MushafManifest(reader.shared, [for (final n in nums) reader.page(n)]);
}
