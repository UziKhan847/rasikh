// Shared constants for the mushaf binary manifest (MUSF versions 2 to 4).
//
// Version 3 = version 2 + one byte per page sprite: its LAYER (0 black ink,
// 1..8 a tajwīd rule, 9..11 the sūrah header's green, gold and labels).
// Version 4 = version 3 with turned instances, each with its group (below).
// Readers accept all three.
//
// One file per quality tier: <tier>/mushaf_manifest.bin. It describes
//   * the SHARED atlas (<tier>/shared.webp): shapes that repeat across the
//     mushaf, stored once — surah border, basmala, the word سورة, the ayah
//     frame, and the digits ٠-٩;
//   * every PAGE atlas (<tier>/pages/<n>.webp): everything else on that page;
//   * per page: page-sprite records (1:1, as in v1) and shared-sprite
//     INSTANCES (sprite + uniform scale + position).
//
// FILE LAYOUT (little-endian)
//
//   HEADER — 32 bytes
//      0  u32  magic 'MUSF'
//      4  u8   version (2)
//      5  u8   flags  bit0 ids · bit1 page size · bit2 shared instances
//                     bit3 layers (v3) · bit4 page groups · bit5 colour shared atlas
//      6  u16  page-table entry size        (24)
//      8  u32  pageCount
//     12  u32  recordCount     (page sprites, all pages)
//     16  u32  instanceCount   (shared-sprite instances, all pages)
//     20  u16  sharedCount     (sprites in the shared atlas)
//     22  u16  shared-table entry size      (12)
//     24  u16  instance size                (12)
//     26  u16  record size                  (16)
//     28  u16  sharedAtlasWidth
//     30  u16  sharedAtlasHeight
//
//   SHARED TABLE — sharedCount x 12
//      +0 u16 sprX  +2 u16 sprY  +4 u16 W  +6 u16 H
//      +8 u8 kind (0 border, 1 basmala, 2 surahWord, 3 ayahFrame, 4 digit,
//                  5 hizb ۞, 6 sajdah sign, 7 a whole āyah number,
//                  8 a piece of the page's frame or a rule)
//      +9 u8 value (the digit for kind 4, else 0)
//      +10 u8 atlas (flag bit5: 1 shared_colour.webp, RGBA as it is; else 0
//             shared.webp, alpha, tinted)   +11 u8 reserved
//
//   PAGE TABLE — pageCount x 24
//      +0  u32 firstRecord   +4  u16 recordCount  +6  u16 pageNum
//      +8  u16 atlasWidth    +10 u16 atlasHeight
//      +12 u16 pageWidth     +14 u16 pageHeight   (px at this tier's scale)
//      +16 u32 firstInstance +20 u16 instanceCount +22 u16 reserved
//
//   RECORDS — recordCount x 16 (v2) or x 18 (v3); drawn 1:1
//      +0 u32 id  +4 u16 L  +6 u16 T  +8 u16 W  +10 u16 H  +12 u16 sprX  +14 u16 sprY
//      v3 only: +16 u8 layer  +17 u8 group (flag bit4; else reserved, 0)
//   An element with tajwīd colours is several records with the same id: its
//   black part (layer 0, if it has one) and one part per colour, after it.
//
//   INSTANCES — instanceCount x 12
//      +0  u32 id       packed id of the element this belongs to (an ayah
//                       marker = 1 frame + 1-3 digit instances, same id)
//      +4  u16 shared   index into the shared table
//      +6  u16 scale    uniform scale = value / 32768 (sprite px -> page px)
//      +8  i16 x        top-left of the sprite on the page, in 1/4 px
//      +10 i16 y
//   Draw with RSTransform(scos: scale, ssin: 0, tx: x/4, ty: y/4).
//
//   v4: SHARED TABLE — sharedCount x 20 (its rects to a fraction of a
//   texel: a rule is a long line's rect cut to its length, a frame's piece
//   its exact part)
//      +0 f32 sprX  +4 f32 sprY  +8 f32 W  +12 f32 H
//      +16 u8 kind  +17 u8 value  +18 u8 atlas  +19 u8 reserved
//
//   v4: INSTANCES — instanceCount x 16 (instance size says which)
//      +0  u32 id       +4 u16 shared
//      +6  i16 scos     +8 i16 ssin      (value / 16384: a turn and a scale)
//      +10 i16 x        +12 i16 y        (where the sprite's top-left corner
//                                         goes, in 1/4 px)
//      +14 u8 group     ([PageGroup]: a v3 set's are text, its page frame's
//                        border)          +15 u8 reserved
//   Draw with RSTransform(scos, ssin, x/4, y/4).

import 'dart:typed_data';

const int kMushafManifestMagic = 0x4D555346; // 'MUSF'
/// The versions read.
const Set<int> kMushafManifestVersions = {2, 3, 4};

const int kHeaderSize = 32;
const int kSharedEntrySize = 12;
const int kPageEntrySize = 24;
const int kRecordSize = 16; // v2
const int kRecordSizeV3 = 18; // + layer + reserved
const int kInstanceSize = 12;
const int kInstanceSizeV4 = 16; // turned, with its group

const int kFlagHasIds = 1 << 0;
const int kFlagHasPageSize = 1 << 1;
const int kFlagHasShared = 1 << 2;
const int kFlagHasLayers = 1 << 3; // v3
const int kFlagHasGroups = 1 << 4; // v3: whole pages, each record's group
/// The set has shared_colour.webp: a shared sprite whose byte +10 is 1 is
/// in it (RGBA, drawn as it is; the Bahrainy set's markers and frames).
const int kFlagHasColourShared = 1 << 5;

const double kInstanceScaleOne = 32768;
const double kInstancePosUnits = 4;
const int kSharedEntrySizeV4 = 20; // its rect in f32

/// v4: scos and ssin's 1.
const double kInstanceTurnOne = 16384;

const Endian kMushafManifestEndian = Endian.little;

/// What a shared sprite is.
/// [ayahNumber]: a whole āyah number in its circle (the Indo-Pak print's,
/// handwritten); [pageFrame]: a piece of a whole page's frame, or a rule
/// between two lines (shown only with the page's margins).
enum SharedKind { border, basmala, surahWord, ayahFrame, digit, hizb, sajdah, ayahNumber, pageFrame }

/// A page sprite's layer (v3; v2's are all [ink]).
abstract final class SpriteLayer {
  static const ink = 0;

  /// 1..8: the tajwīd rules, in [kPrintTajwidColours]' order.
  static const firstRule = 1, lastRule = 8;
  static const headerGreen = 9, headerGold = 10, headerLabel = 11;
}

/// A page sprite's part of the page (sets with [kFlagHasGroups]; the others
/// are all [text]). Drawn in the order border, surah, text, margin, header,
/// footer, as stored.
abstract final class PageGroup {
  /// Words, āyah ends, waqf and rukūʿ signs in the lines.
  static const text = 0;

  /// The sūrah banner, its name and the basmala, in the lines.
  static const surah = 1;

  /// Margin notes, rukūʿ, juzʼ and quarter words, sajdah marks.
  static const margin = 2;
  static const header = 3, footer = 4;

  /// The frame, its rules between the lines, decoration.
  static const border = 5;

  /// In the lines: what's shown without the margins.
  static bool inLines(int g) => g == text || g == surah;
}
