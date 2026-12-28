/// The ribbon's Metal source, compiled when it is first needed, as the particles' is. The vertex stage lays each point
/// out from its row (`Ribbon.point`) and takes the normal from its neighbors. The fragment stage mixes the mark's own
/// shade, one texture slice for each surface, with a live one where the ribbon moves.
enum RibbonShaders {
  static let source = """
  #include <metal_stdlib>
  using namespace metal;

  struct Row { float4 center, forward, across, face; };  // w: outline share, place, free width, settle
  struct Extra { float4 values; };                       // fold, width at rest
  struct Vertex { ushort row, column, surface, unused; };
  struct Uniforms { float4 view; float4 shade; };        // scale and offset to clip space; cover, perspective, pixel
  struct Varying {
    float4 position [[position]];
    float3 normal;
    float2 paint;
    float4 ribbon;                                       // place, across, settle, light
    ushort surface [[flat]];
  };
  constant int kLast = 26;
  constant float kKeep[6] = { 0.5, 0.35, 0.8, 0.45, 0.45, 1.0 };   // the rest shade a face keeps while it moves
  constant float kLight[6] = { 0.9, 0.5, 0.86, 1.0, 1.0, 1.0 };

  static float3 place(int row, int column, constant Row *rows, constant packed_float3 *local,
                      constant packed_float3 *rest, float perspective) {
    Row r = rows[row];
    int index = row * (kLast + 1) + column;
    float3 own = float3(local[index]);
    float share = r.center.w;
    float3 p = r.center.xyz + r.forward.xyz * (own.x * share)
      + r.across.xyz * mix((float(column) / kLast - 0.5) * r.across.w, own.y, share) + r.face.xyz * (own.z * share);
    float nearer = clamp((p.z - rest[index][2]) * perspective, -2.0, 0.6);
    p.xy = float2(228, 240) + (p.xy - float2(228, 240)) / (1 - nearer);
    return p;
  }

  vertex Varying ribbonVertex(uint id [[vertex_id]], constant Vertex *vertices [[buffer(0)]],
                              constant packed_float3 *local [[buffer(1)]], constant packed_float3 *rest [[buffer(2)]],
                              constant Row *rows [[buffer(3)]], constant Extra *extras [[buffer(4)]],
                              constant Uniforms &u [[buffer(5)]], constant int &rowCount [[buffer(6)]]) {
    Vertex v = vertices[id];
    int row = v.row, column = v.column;
    float3 p = place(row, column, rows, local, rest, u.shade.y);
    float3 ahead = place(min(rowCount - 1, row + 1), column, rows, local, rest, u.shade.y)
      - place(max(0, row - 1), column, rows, local, rest, u.shade.y);
    float3 aside = place(row, min(kLast, column + 1), rows, local, rest, u.shade.y)
      - place(row, max(0, column - 1), rows, local, rest, u.shade.y);
    float restDepth = rest[row * (kLast + 1) + column][2];
    // A curling tip may bend down, but never sinks under the layer it will lie on.
    float depth = p.z < restDepth ? restDepth - (restDepth - p.z) * 0.03 : p.z;
    float fold = extras[row].values.x;
    float hold = smoothstep(0.62, 1.0, fold);
    float width = mix(rows[row].across.w, extras[row].values.y, hold);
    Varying out;
    out.position = float4(p.xy * u.view.xy + u.view.zw, 0.5 - depth / 3000, 1);
    out.normal = normalize(cross(ahead, aside));
    out.paint = float2(rest[row * (kLast + 1) + column].xy) / 456;
    out.ribbon = float4(rows[row].forward.w, (float(column) / kLast - 0.5) * width, rows[row].face.w,
                        mix(1.0, kLight[v.surface], 0.8 * smoothstep(0.45, 1.0, fold)));
    out.surface = v.surface;
    return out;
  }

  static float3 gold(float x) {
    float3 a = float3(0.33, 0.16, 0), b = float3(0.62, 0.35, 0.02), c = float3(0.90, 0.65, 0.07),
      d = float3(0.99, 0.78, 0.18), e = float3(1, 0.90, 0.42);
    return x < 0.3 ? mix(a, b, x / 0.3) : x < 0.62 ? mix(b, c, (x - 0.3) / 0.32)
      : x < 0.82 ? mix(c, d, (x - 0.62) / 0.2) : mix(d, e, clamp((x - 0.82) / 0.18, 0.0, 1.0));
  }

  fragment float4 ribbonFragment(Varying in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                                 constant float &halfWidth [[buffer(1)]],
                                 texture2d_array<float> paint [[texture(0)]]) {
    // The ribbon's start, behind the stem, has round corners of 14.
    float2 corner = float2(14 - in.ribbon.x, abs(in.ribbon.y) - (halfWidth - 14));
    float outside = length(max(corner, 0.0)) - 14, pixel = u.shade.z;
    float alpha = corner.x > 0 ? 1 - smoothstep(-pixel, pixel, outside) : 1;
    if (alpha < 0.004) discard_fragment();
    float3 n = normalize(in.normal);
    if (n.z < 0) n = -n;
    float light = max(dot(n, normalize(float3(-0.42, -0.62, 0.72))), 0.0);
    float3 live = gold(max(0.10 + 0.86 * light - 0.16 * (1 - n.z), 0.24) * in.ribbon.w);
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float3 own = paint.sample(smooth, in.paint, in.surface).rgb;
    float3 color = mix(live, own, in.ribbon.z * mix(kKeep[in.surface], 1.0, u.shade.x));
    return float4(color * alpha, alpha);
  }
  """
}
