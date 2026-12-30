/// What the graphics processor does, in its own language. The numbers have to be the same as where `Swift` uses them, too.
enum Programs {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // TableScene.tone: brightness in doublings.
    inline float3 tone(float3 v) { return log2(max(v, 0.0f) + 0.08f); }
    inline float light(float3 c) { return dot(c, float3(0.3f, 0.59f, 0.11f)); }

    // MARK: The picture, seen from straight above

    struct Turn { float3x3 back; float2 corner, middle; float focal, photoFocal; uint photoWidth, photoHeight, width; };

    kernel void straighten(device const uchar4* photo [[buffer(0)]], device uchar4* out [[buffer(1)]], constant Turn& t [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        float3 v = t.back * float3((float2(g) + 0.5f + t.corner) / t.focal, 1);
        // Outside the photo everything goes on as at its rim.
        float2 q = clamp(v.xy / v.z * t.photoFocal + t.middle - 0.5f, float2(0), float2(float(t.photoWidth) - 1.001f, float(t.photoHeight) - 1.001f));
        uint2 i = uint2(q);
        float2 f = q - float2(i);
        uint k = i.y * t.photoWidth + i.x;
        float4 top = mix(float4(photo[k]), float4(photo[k + 1]), f.x), bottom = mix(float4(photo[k + t.photoWidth]), float4(photo[k + t.photoWidth + 1]), f.x);
        out[g.y * t.width + g.x] = uchar4(mix(top, bottom, f.y) + 0.5f);
    }

    // MARK: Even light

    struct Cells { uint width, height, columns, rows, size; };

    // What the table may look like in every cell: neither the glare nor the bricks, but a little below the brightest.
    kernel void cells(device const uchar4* photo [[buffer(0)]], device float4* out [[buffer(1)]], constant Cells& c [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        float level[144];
        ushort order[144];
        uint n = 0, x0 = g.x * c.size, y0 = g.y * c.size, across = c.size / 2;
        for (uint y = y0; y < min(c.height, y0 + c.size); y += 2) for (uint x = x0; x < min(c.width, x0 + c.size); x += 2) {
            float v = light(float3(photo[y * c.width + x].xyz) / 255);
            uint k = n++;
            while (k > 0 && level[k - 1] > v) { level[k] = level[k - 1]; order[k] = order[k - 1]; k--; }
            level[k] = v;
            order[k] = ushort((y - y0) / 2 * across + (x - x0) / 2);
        }
        float3 sum = 0;
        uint first = n * 80 / 100, last = n * 95 / 100;
        for (uint k = first; k < last; k++) sum += float3(photo[(y0 + order[k] / across * 2) * c.width + x0 + order[k] % across * 2].xyz) / 255;
        out[g.y * c.columns + g.x] = float4(sum / float(max(1u, last - first)), 0);
    }

    // Every pixel relative to the table around it, with its brightness in doublings, and what kind of colour that is.
    kernel void even(device const uchar4* photo [[buffer(0)]], device const float4* table [[buffer(1)]], device half4* colors [[buffer(2)]], device ushort* kinds [[buffer(3)]], constant Cells& c [[buffer(4)]],
                     constant float2& scale [[buffer(5)]], uint2 g [[thread_position_in_grid]]) {
        float2 q = min(float2(c.columns, c.rows) - 1.001f, max(0.0f, (float2(g) + 0.5f) / float(c.size) - 0.5f));
        uint2 i = uint2(q);
        float2 f = q - float2(i);
        uint k = i.y * c.columns + i.x, at = g.y * c.width + g.x;
        float3 white = mix(mix(table[k].xyz, table[k + 1].xyz, f.x), mix(table[k + c.columns].xyz, table[k + c.columns + 1].xyz, f.x), f.y);
        float3 color = float3(photo[at].xyz) / 255 / max(white, 0.02f);
        colors[at] = half4(float4(color, log2(max(light(color), 0.0f) + 0.08f)));
        // Plastic.index
        int3 bin = clamp(int3((tone(color) - scale.x) * scale.y), 0, 31);
        kinds[at] = ushort((bin.x * 32 + bin.y) * 32 + bin.z);
    }

    // MARK: Edges

    // Brightness in doublings, because dark plastic shows its edges by small differences, and a little softer against the noise of the camera.
    kernel void soften(device const half4* a [[buffer(0)]], device float4* out [[buffer(1)]], constant uint2& size [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        uint left = g.x == 0 ? 0 : g.x - 1, right = min(size.x - 1, g.x + 1), up = (g.y == 0 ? 0 : g.y - 1) * size.x, mid = g.y * size.x, down = min(size.y - 1, g.y + 1) * size.x, x = g.x;
        #define T(i) tone(float3(a[i].xyz))
        float3 top = T(up + left) + 2 * T(up + x) + T(up + right), bottom = T(down + left) + 2 * T(down + x) + T(down + right), middle = T(mid + left) + 2 * T(mid + x) + T(mid + right);
        out[mid + x] = float4((top + bottom + 2 * middle) / 16, 0);
    }

    // How much the colour that changes most does so, and the direction towards its brighter side.
    kernel void edges(device const float4* a [[buffer(0)]], device float2* direction [[buffer(1)]], device float* strength [[buffer(2)]], constant uint2& size [[buffer(3)]], uint2 g [[thread_position_in_grid]]) {
        uint left = g.x == 0 ? 0 : g.x - 1, right = min(size.x - 1, g.x + 1), up = (g.y == 0 ? 0 : g.y - 1) * size.x, mid = g.y * size.x, down = min(size.y - 1, g.y + 1) * size.x, x = g.x;
        float3 dx = (a[mid + right].xyz - a[mid + left].xyz) * 0.5f, dy = (a[down + x].xyz - a[up + x].xyz) * 0.5f, m = dx * dx + dy * dy;
        int k = m.x >= m.y ? (m.x >= m.z ? 0 : 2) : (m.y >= m.z ? 1 : 2);
        float s = sqrt(m[k]);
        direction[mid + x] = s > 1e-6f ? float2(dx[k], dy[k]) / s : float2(1, 0);
        strength[mid + x] = s > 1e-6f ? s : 0;
    }

    // The crest of every edge, by how clear it is.
    kernel void lines(device const float2* direction [[buffer(0)]], device const float* strength [[buffer(1)]], device float* out [[buffer(2)]], constant uint2& size [[buffer(3)]], constant float2& range [[buffer(4)]],
                      uint2 g [[thread_position_in_grid]]) {
        int i = int(g.y * size.x + g.x);
        float v = strength[i], clarity = 0;
        if (g.x > 1 && g.y > 1 && g.x < size.x - 2 && g.y < size.y - 2 && v > range.x) {
            int step = int(round(direction[i].x)) + int(round(direction[i].y)) * int(size.x);
            if (v >= strength[i + step] && v > strength[i - step]) clarity = min(1.0f, log2(v / range.x) / log2(range.y / range.x));
        }
        out[i] = clarity;
    }

    // MARK: The plain table

    // Lines that another picture shows as well, within two pixels. They may be a little fainter there.
    kernel void common(device const float* own [[buffer(0)]], device const float* other [[buffer(1)]], device float* out [[buffer(2)]], constant uint2& size [[buffer(3)]], uint2 g [[thread_position_in_grid]]) {
        uint i = g.y * size.x + g.x;
        float most = 0;
        for (uint y = max(g.y, 2u) - 2; own[i] > 0 && y < min(g.y + 3, size.y); y++) for (uint x = max(g.x, 2u) - 2; x < min(g.x + 3, size.x); x++) most = max(most, other[y * size.x + x]);
        out[i] = min(own[i], 1.5f * most);
    }

    kernel void bare(device const half4* colors [[buffer(0)]], device uchar* out [[buffer(1)]], constant uint2& size [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        uint i = g.y * size.x + g.x;
        float3 q = float3(colors[i].xyz);
        float low = min3(q.x, q.y, q.z), high = max3(q.x, q.y, q.z);
        out[i] = low > 0.86f && high < 1.16f && high - low < 0.1f;
    }

    struct Spread { uint width, height; int dx, dy, wanted; };

    // Whether all of five pixels in a row are as wanted, or with 0, whether any is not.
    kernel void spread(device const uchar* in [[buffer(0)]], device uchar* out [[buffer(1)]], constant Spread& s [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        int i = int(g.y * s.width + g.x), step = s.dx + s.dy * int(s.width);
        bool hasRoom = s.dx != 0 ? g.x >= 2 && g.x < s.width - 2 : g.y >= 2 && g.y < s.height - 2, isAll = true;
        for (int k = -2; k <= 2 && hasRoom; k++) isAll = isAll && in[i + k * step] == s.wanted;
        out[i] = hasRoom && isAll == (s.wanted == 1);
    }

    // MARK: Laid out for the comparison

    // `width` pixels of the picture in a row; then cells of 2 x 2 pixels at half the size, each of the four in a plane of its own, with room around.
    struct Bank { uint width, columns, rows, stride, plane, pad; };

    // Strongest line of each of eight directions in every block of 2 x 2 pixels. `share` is what a line counts by the cosine of the angle between.
    kernel void directions(device const float* lines [[buffer(0)]], device const float2* direction [[buffer(1)]], device uchar4* out [[buffer(2)]], device const float* share [[buffer(3)]], constant Bank& b [[buffer(4)]],
                           uint2 g [[thread_position_in_grid]]) {
        const float4 c = float4(1, 0.92387953f, 0.70710678f, 0.38268343f), s = float4(0, 0.38268343f, 0.70710678f, 0.92387953f);
        float4 first = 0, second = 0;
        for (uint k = 0; k < 4; k++) {
            uint i = (2 * g.y + k / 2) * b.width + 2 * g.x + k % 2;
            float v = lines[i];
            if (v <= 0) continue;
            float2 d = direction[i];
            // The second four are square to the first four.
            uint4 m = min(256u, uint4(abs(d.x * c + d.y * s) * 256)), n = min(256u, uint4(abs(d.y * c - d.x * s) * 256));
            first = max(first, v * float4(share[m.x], share[m.y], share[m.z], share[m.w]));
            second = max(second, v * float4(share[n.x], share[n.y], share[n.z], share[n.w]));
        }
        uint i = 2 * (g.y * b.columns * 2 + g.x);
        out[i] = uchar4(first * 255);
        out[i + 1] = uchar4(second * 255);
    }

    // The largest value around each pixel, and in the last map how calm it is there.
    kernel void bank(device const uchar4* in [[buffer(0)]], device uchar* out [[buffer(1)]], constant Bank& b [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        int w = int(b.columns) * 2, h = int(b.rows) * 2, x = int(g.x) - 2 * int(b.pad), y = int(g.y) - 2 * int(b.pad);
        uchar4 first = 0, second = 0;
        bool isIn = x >= 0 && y >= 0 && x < w && y < h;
        if (isIn) for (int v = max(0, y - 1); v <= min(h - 1, y + 1); v++) for (int u = max(0, x - 1); u <= min(w - 1, x + 1); u++) { int i = 2 * (v * w + u); first = max(first, in[i]); second = max(second, in[i + 1]); }
        uint at = (2 * (g.y & 1) + (g.x & 1)) * b.plane + (g.y >> 1) * b.stride + (g.x >> 1);
        uchar4 m = max(first, second);
        for (uint k = 0; k < 4; k++) { out[at + 4 * k * b.plane] = first[k]; out[at + 4 * (k + 4) * b.plane] = second[k]; }
        out[at + 32 * b.plane] = isIn ? 255 - max(max(m.x, m.y), max(m.z, m.w)) : 0;
    }

    // MARK: Colours

    struct Mirror { float2 middle; float reach; uint width; int isTwofold; };

    // What every pixel says about a colour, by its kind in one or two pictures; near the mirrored flash they count differently.
    kernel void evidence(device const ushort* kinds [[buffer(0)]], device const ushort* others [[buffer(1)]], device const char* first [[buffer(2)]], device const char* second [[buffer(3)]],
                         device const char* firstMirrored [[buffer(4)]], device const char* secondMirrored [[buffer(5)]], device char* out [[buffer(6)]], constant Mirror& m [[buffer(7)]], uint2 g [[thread_position_in_grid]]) {
        uint i = g.y * m.width + g.x;
        if (!m.isTwofold) { out[i] = first[kinds[i]]; return; }
        bool isMirrored = distance(float2(g) + 0.5f, m.middle) < m.reach;
        out[i] = char(int((isMirrored ? firstMirrored : first)[kinds[i]]) + int((isMirrored ? secondMirrored : second)[others[i]]));
    }

    // The same at half the size, as bytes, laid out like the lines.
    kernel void layOut(device const char* in [[buffer(0)]], device uchar* out [[buffer(1)]], constant Bank& b [[buffer(2)]], constant int2& range [[buffer(3)]], uint2 g [[thread_position_in_grid]]) {
        int x = int(g.x) - 2 * int(b.pad), y = int(g.y) - 2 * int(b.pad), sum = 0;
        bool isIn = x >= 0 && y >= 0 && x < int(b.columns) * 2 && y < int(b.rows) * 2;
        if (isIn) for (int k = 0; k < 4; k++) sum += clamp(int(in[(2 * y + k / 2) * int(b.width) + 2 * x + k % 2]), range.x, range.y) - range.x;
        out[(2 * (g.y & 1) + (g.x & 1)) * b.plane + (g.y >> 1) * b.stride + (g.x >> 1)] = uchar(float(sum) * (255.0f / float(4 * (range.y - range.x))));
    }

    // MARK: Comparing a piece with every place

    struct Sample { short x, y, turn; uchar map; };
    struct Turned { int first, count; float angle; };
    struct Spot { uint column, row, ring; float azimuth; };
    struct Scan { uint stride, plane, known, turns, tops; };

    // One group of 32 threads for each tile and turn: every thread adds up what the pattern meets in one row of 32 places. `tops` gets the highest
    // sum, and the place where it was, the first of equal ones.
    kernel void compare(device const uchar* bank [[buffer(0)]], device const uchar* colors [[buffer(1)]], device const Sample* samples [[buffer(2)]], device const Turned* known [[buffer(3)]], device const Spot* spots [[buffer(4)]],
                        device uint* tops [[buffer(5)]], constant Scan& s [[buffer(6)]], uint3 g [[threadgroup_position_in_grid]], uint3 all [[threadgroups_per_grid]], uint row [[thread_index_in_threadgroup]]) {
        Spot t = spots[g.x];
        Turned d = known[s.known + t.ring * s.turns + g.y];
        uint job = s.tops + g.y * all.x + g.x;
        if (d.count == 0) { if (row == 0) tops[job] = 0; return; }
        // Counter-clockwise on the table; y points down in the picture.
        float a = t.azimuth + d.angle, c = cos(a), n = sin(a);
        int start = int((t.row + row) * s.stride + t.column);
        ushort4 sum[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
        for (int k = 0; k < d.count; k++) {
            Sample q = samples[d.first + k];
            float2 at = float2(q.x, q.y) / 16;
            int x = int(round(at.x * c + at.y * n)), y = int(round(-at.x * n + at.y * c)), map = q.map;
            if (map == 0) { map = int(round((float(q.turn) / 1000 - a) / (M_PI_F / 8))) % 8; if (map < 0) map += 8; }
            bool isColor = map == 9;
            int from = (4 * (isColor ? 0 : map) + 2 * (y & 1) + (x & 1)) * int(s.plane) + (y >> 1) * int(s.stride) + (x >> 1) + start;
            // Four bytes at once, which have to begin at a multiple of four.
            device const uint* w = (device const uint*)((isColor ? colors : bank) + (from & ~3));
            uint shift = uint(from & 3) * 8, last = w[0];
            for (uint i = 0; i < 8; i++) {
                uint next = w[i + 1];
                sum[i] += ushort4(as_type<uchar4>(shift ? (last >> shift) | (next << (32 - shift)) : last));
                last = next;
            }
        }
        ushort top = 0;
        uint where = 0;
        for (uint i = 0; i < 8; i++) for (uint j = 0; j < 4; j++) if (sum[i][j] > top) { top = sum[i][j]; where = i * 4 + j; }
        uint most = simd_max((uint(top) << 16) | ((31 - row) << 8) | where);
        if (row == 0) tops[job] = most;
    }
    """
}
