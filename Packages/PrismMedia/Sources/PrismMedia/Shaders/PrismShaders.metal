#include <metal_stdlib>
using namespace metal;

struct PrismVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct PrismYUVUniforms {
    float3x3 matrix;
    float3 offset;
    float2 uvScale;
    float2 uvOffset;
    float2 texelSize;
    int transferMode; // 0 = SDR sRGB/709, 1 = HDR10 PQ (BT.2020), 2 = HLG (BT.2020)
    float edrHeadroom;
    float sharpness;
    float vibrance;
    float brightness;
    float contrast;
    float edgeFeather;
    float cornerRadius;
    float aspect;
    float pad;
};

struct PrismRGBUniforms {
    float2 uvScale;
    float2 uvOffset;
    float2 texelSize;
    float sharpness;
    float vibrance;
    float brightness;
    float contrast;
    float edgeFeather;
    float cornerRadius;
    float aspect;
    float pad;
};

struct PrismSelfTestUniforms {
    float time;
    float edrHeadroom;
    float aspect;
    float edgeFeather;
    float cornerRadius;
    float pad0;
    float pad1;
    float pad2;
};

vertex PrismVertexOut prismVertex(uint vid [[vertex_id]]) {
    float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    PrismVertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.uv = float2((positions[vid].x + 1.0) * 0.5, 1.0 - (positions[vid].y + 1.0) * 0.5);
    return out;
}

static inline float3 pqToLinear(float3 pq) {
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float3 p = pow(clamp(pq, 0.0, 1.0), float3(1.0 / m2));
    float3 num = max(p - c1, 0.0);
    float3 den = max(c2 - c3 * p, 1e-6);
    float3 nitsNorm = pow(num / den, float3(1.0 / m1));
    // Map 10,000 nits normalized so 203 nits reference diffuse white = 1.0 linear.
    return nitsNorm * (10000.0 / 203.0);
}

static inline float3 hlgToLinear(float3 hlg) {
    const float a = 0.17883277;
    const float b = 0.28466892;
    const float c = 0.55991073;
    float3 linear;
    for (int i = 0; i < 3; ++i) {
        float v = clamp(hlg[i], 0.0, 1.0);
        linear[i] = (v <= 0.5) ? ((v * v) / 3.0) : ((exp((v - c) / a) + b) / 12.0);
    }
    return linear * 4.0;
}

static inline float3 bt709ToLinear(float3 srgb) {
    float3 v = clamp(srgb, 0.0, 1.0);
    return select(pow((v + 0.055) / 1.055, float3(2.4)), v / 12.92, v <= 0.04045);
}

static inline float3 bt2020ToDisplayP3(float3 c) {
    const float3x3 m = float3x3(
        float3( 1.343578, -0.065297,  0.002821),
        float3(-0.282179,  1.075788, -0.019598),
        float3(-0.061399, -0.010490,  1.016776)
    );
    return m * c;
}

static inline float3 bt709ToDisplayP3(float3 c) {
    const float3x3 m = float3x3(
        float3(0.822462, 0.033194, 0.017083),
        float3(0.177538, 0.966806, 0.072397),
        float3(0.000000, 0.000000, 0.910520)
    );
    return m * c;
}

static inline float3 applyPictureTuning(float3 rgb, float vibrance, float brightness, float contrast, float maxVal) {
    float3 c = (rgb - 0.5) * contrast + 0.5 + brightness;
    c = max(c, 0.0);
    if (abs(vibrance - 1.0) > 0.001) {
        float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
        float maxC = max(c.r, max(c.g, c.b));
        float minC = min(c.r, min(c.g, c.b));
        float sat = (maxC > 1e-4) ? ((maxC - minC) / maxC) : 0.0;
        float boost = mix(vibrance, 1.0, sat * 0.65);
        c = mix(float3(luma), c, boost);
    }
    return clamp(c, 0.0, maxVal);
}

static inline float computeSpatialEdgeAlpha(float2 uv, float feather, float cornerRadius, float aspect) {
    if (feather <= 0.0005 && cornerRadius <= 0.0005) {
        return 1.0;
    }
    float safeAspect = max(aspect, 0.25);
    float2 halfSize = float2(safeAspect * 0.5, 0.5);
    float2 p = (uv - 0.5) * float2(safeAspect, 1.0);
    float r = clamp(cornerRadius, 0.0, min(halfSize.x, halfSize.y) * 0.9);
    float2 q = abs(p) - (halfSize - r);
    float dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    float smoothWidth = max(feather, 0.0025);
    return clamp(smoothstep(0.0, smoothWidth, -dist), 0.0, 1.0);
}

fragment float4 prismYUVFragment(
    PrismVertexOut in [[stage_in]],
    texture2d<float> luma [[texture(0)]],
    texture2d<float> chroma [[texture(1)]],
    constant PrismYUVUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 sampleUV = in.uv * u.uvScale + u.uvOffset;
    float y = luma.sample(s, sampleUV).r;

    // Lightweight 5-tap luma contrast-adaptive sharpening in Y space before YUV->RGB
    if (u.sharpness > 0.001 && u.texelSize.x > 0.0 && u.texelSize.y > 0.0) {
        float yN = luma.sample(s, sampleUV + float2(0.0, -u.texelSize.y)).r;
        float yS = luma.sample(s, sampleUV + float2(0.0,  u.texelSize.y)).r;
        float yW = luma.sample(s, sampleUV + float2(-u.texelSize.x, 0.0)).r;
        float yE = luma.sample(s, sampleUV + float2( u.texelSize.x, 0.0)).r;
        float avg = 0.25 * (yN + yS + yW + yE);
        y = clamp(y + (y - avg) * (u.sharpness * 0.9), 0.0, 1.0);
    }

    float2 cbcr = chroma.sample(s, sampleUV).rg;
    float3 rgbPrime = u.matrix * (float3(y, cbcr) - u.offset);

    float maxVal = (u.transferMode == 0) ? 1.0 : max(u.edrHeadroom, 1.0);
    float3 linearP3;
    if (u.transferMode == 1) {
        float3 linear2020 = pqToLinear(rgbPrime);
        linearP3 = bt2020ToDisplayP3(linear2020);
    } else if (u.transferMode == 2) {
        float3 linear2020 = hlgToLinear(rgbPrime);
        linearP3 = bt2020ToDisplayP3(linear2020);
    } else {
        linearP3 = bt709ToDisplayP3(bt709ToLinear(rgbPrime));
    }

    linearP3 = applyPictureTuning(linearP3, u.vibrance, u.brightness, u.contrast, maxVal);
    float alpha = computeSpatialEdgeAlpha(in.uv, u.edgeFeather, u.cornerRadius, u.aspect);
    return float4(max(linearP3, 0.0) * alpha, alpha);
}

fragment float4 prismRGBFragment(
    PrismVertexOut in [[stage_in]],
    texture2d<float> source [[texture(0)]],
    constant PrismRGBUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 sampleUV = in.uv * u.uvScale + u.uvOffset;
    float3 c = source.sample(s, sampleUV).rgb;
    if (u.sharpness > 0.001 && u.texelSize.x > 0.0 && u.texelSize.y > 0.0) {
        float3 n = source.sample(s, sampleUV + float2(0.0, -u.texelSize.y)).rgb;
        float3 sPix = source.sample(s, sampleUV + float2(0.0,  u.texelSize.y)).rgb;
        float3 w = source.sample(s, sampleUV + float2(-u.texelSize.x, 0.0)).rgb;
        float3 e = source.sample(s, sampleUV + float2( u.texelSize.x, 0.0)).rgb;
        float3 avg = 0.25 * (n + sPix + w + e);
        c = max(c + (c - avg) * (u.sharpness * 0.9), 0.0);
    }
    c = applyPictureTuning(c, u.vibrance, u.brightness, u.contrast, 16.0);
    float alpha = computeSpatialEdgeAlpha(in.uv, u.edgeFeather, u.cornerRadius, u.aspect);
    return float4(max(c, 0.0) * alpha, alpha);
}

fragment float4 prismSelfTestFragment(
    PrismVertexOut in [[stage_in]],
    constant PrismSelfTestUniforms &u [[buffer(0)]]
) {
    float2 uv = in.uv;
    // Deep studio backdrop
    float3 color = float3(0.015, 0.018, 0.028);

    // Subtle 120Hz motion sweep bars across the top band to visually reveal frame pacing
    if (uv.y < 0.28) {
        float phase = fract(uv.x - u.time * 0.45);
        float bar = smoothstep(0.0, 0.015, phase) * (1.0 - smoothstep(0.05, 0.065, phase));
        float fineGrid = 0.06 * step(0.92, fract(uv.x * 60.0));
        color += float3(0.15, 0.72, 1.0) * bar * max(u.edrHeadroom * 0.85, 1.0) + fineGrid;
    }

    // 10-bit smooth gradient band (middle) to verify zero banding
    if (uv.y >= 0.32 && uv.y < 0.58) {
        float t = uv.x;
        float3 ramp = mix(float3(0.02, 0.04, 0.14), float3(0.1, 0.85, 0.95), t);
        color = pow(ramp, float3(2.2));
    }

    // Extended Dynamic Range HDR peak luminance swatches (bottom band)
    if (uv.y >= 0.64 && uv.y < 0.90) {
        float seg = floor(uv.x * 5.0);
        float boost = mix(0.4, max(u.edrHeadroom, 1.0), seg / 4.0);
        float3 swatch = (seg == 4.0) ? float3(1.0, 0.96, 0.88) : float3(0.25, 0.78, 1.0);
        float pulse = 0.85 + 0.15 * sin(u.time * 4.0 + seg);
        color = swatch * boost * pulse;
    }

    float alpha = computeSpatialEdgeAlpha(uv, u.edgeFeather, u.cornerRadius, u.aspect);
    return float4(max(color, 0.0) * alpha, alpha);
}
