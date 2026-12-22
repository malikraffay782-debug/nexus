/// Immutable snapshot of the additive draw-statistics keys that
/// `SceneGlPlugin.status` returns on the `com.nexus/gl_scene` channel
/// (published by the native renderer alongside frustum culling).
///
/// Parsing is deliberately defensive: native builds that predate the keys
/// simply report no stats, and a wrong-typed or negative value degrades to
/// the default instead of throwing — the stats are debug-only and must
/// never break the preview.
class GlDrawStats {
  const GlDrawStats({
    this.drawnOpaque = 0,
    this.drawnTransparent = 0,
    this.culled = 0,
    this.drawVertices = 0,
    this.drawIndices = 0,
    this.frameNodes = 0,
    this.meshCache = 0,
    this.textureCache = 0,
  });

  /// Parses the additive `status` keys from [map].
  ///
  /// Returns null when [map] is null or contains none of the known keys (an
  /// older native build), so callers can tell "no stats" apart from "all
  /// zeros". A present-but-wrong-typed value is treated as missing; a
  /// negative count is clamped to zero.
  static GlDrawStats? tryParse(Map<Object?, Object?>? map) {
    if (map == null) return null;
    var seen = false;
    int read(String key) {
      final value = map[key];
      if (value is int) {
        seen = true;
        return value < 0 ? 0 : value;
      }
      return 0;
    }

    final stats = GlDrawStats(
      drawnOpaque: read('drawnOpaque'),
      drawnTransparent: read('drawnTransparent'),
      culled: read('culled'),
      drawVertices: read('drawVertices'),
      drawIndices: read('drawIndices'),
      frameNodes: read('frameNodes'),
      meshCache: read('meshCache'),
      textureCache: read('textureCache'),
    );
    return seen ? stats : null;
  }

  final int drawnOpaque;
  final int drawnTransparent;
  final int culled;
  final int drawVertices;
  final int drawIndices;
  final int frameNodes;
  final int meshCache;
  final int textureCache;

  /// Compact single-line summary for the stage-mode tooltip.
  String summary() => 'nodes $frameNodes · drawn $drawnOpaque+$drawnTransparent'
      ' · culled $culled · ${drawVertices}v ${drawIndices}i'
      ' · mesh $meshCache · tex $textureCache';

  @override
  bool operator ==(Object other) =>
      other is GlDrawStats &&
      other.drawnOpaque == drawnOpaque &&
      other.drawnTransparent == drawnTransparent &&
      other.culled == culled &&
      other.drawVertices == drawVertices &&
      other.drawIndices == drawIndices &&
      other.frameNodes == frameNodes &&
      other.meshCache == meshCache &&
      other.textureCache == textureCache;

  @override
  int get hashCode => Object.hash(
        drawnOpaque,
        drawnTransparent,
        culled,
        drawVertices,
        drawIndices,
        frameNodes,
        meshCache,
        textureCache,
      );

  @override
  String toString() => 'GlDrawStats(${summary()})';
}
