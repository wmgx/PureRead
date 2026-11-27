#include <metal_stdlib>
using namespace metal;

struct PageCurlUniforms {
    float2 viewportSize;   // in points
    float2 axisOrigin;     // fold axis anchor in points
    float2 axisNormal;     // unit vector pointing from curled-open side toward uncurled front side (Wait: points toward revealed under-page)
    float radius;          // cylinder curl radius in points
    float fraction;        // 0 = closed front, 1 = fully turned
    float isDarkPaper;     // 1.0 for dark themes, 0.0 for light/parchment
    float padding;
    float4 paperBackColor; // RGBA backside tint matching active paper color
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut pageCurlVertex(uint vid [[vertex_id]]) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    constexpr float2 uvs[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.uv = uvs[vid];
    return out;
}

static inline bool inUnitRect(float2 uv) {
    return uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0;
}

fragment float4 pageCurlFragment(
    VertexOut in [[stage_in]],
    constant PageCurlUniforms &u [[buffer(0)]],
    texture2d<float> frontTex [[texture(0)]],
    texture2d<float> underTex [[texture(1)]]
) {
    constexpr sampler texSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = max(u.viewportSize, float2(1.0));
    float2 p = in.uv * size;

    // Signed distance from fold axis along axisNormal (points toward the peeled/revealed under-page side).
    // d < 0 : left of fold axis (front page or back flap lying flat)
    // 0 <= d <= R : cylindrical curl region
    // d > R : revealed underlying page
    float d = dot(p - u.axisOrigin, u.axisNormal);
    float R = max(u.radius, 8.0);
    float piR = 3.14159265 * R;
    float arcLift = sin(clamp(u.fraction, 0.0, 1.0) * 3.14159265);
    float edgeTaper = smoothstep(0.0, 0.04, u.fraction) * smoothstep(1.0, 0.96, u.fraction);
    float shadowScale = mix(1.0, 1.45, u.isDarkPaper);

    float4 underSample = underTex.sample(texSampler, in.uv);

    // 1. Beyond the cylinder crest: pure revealed next page with soft directional cast shadow.
    if (d > R) {
        float distPast = d - R;
        float castWidth = max(28.0, R * 1.9);
        float castAlpha = exp(-distPast / (castWidth * 0.42)) * 0.28 * shadowScale * edgeTaper * (0.45 + 0.55 * arcLift);
        float aoAlpha = exp(-distPast / max(6.0, R * 0.25)) * 0.26 * shadowScale * edgeTaper;
        float shade = clamp(1.0 - castAlpha - aoAlpha, 0.22, 1.0);
        return float4(underSample.rgb * shade, 1.0);
    }

    // 2. Inside the curved cylinder lip [0, R]: check back-side upper arc first, then front-side lower arc.
    if (d >= 0.0) {
        float sinA = clamp(d / R, 0.0, 1.0);
        float alpha = asin(sinA);              // [0, pi/2]
        float cosA = sqrt(max(0.0, 1.0 - sinA * sinA));

        // Upper half of cylinder (back side of curled page facing viewer)
        float backArcDist = (3.14159265 - alpha) * R;
        float2 pBack = p + u.axisNormal * (backArcDist - d);
        float2 uvBack = pBack / size;

        if (inUnitRect(uvBack)) {
            float4 frontAtBack = frontTex.sample(texSampler, uvBack);
            // Realistic paper bleed-through: muted reverse print tinted with paper base
            float bleedStrength = mix(0.24, 0.34, u.isDarkPaper);
            float3 backRGB = mix(u.paperBackColor.rgb, frontAtBack.rgb, bleedStrength);
            // Physical cylindrical Lambertian shading + subtle crease specular highlight
            float light = 0.78 + 0.26 * cosA;
            float spec = pow(max(0.0, sin(alpha * 1.45)), 6.0) * mix(0.14, 0.06, u.isDarkPaper) * edgeTaper;
            float3 shaded = clamp(backRGB * light + float3(spec), 0.0, 1.0);
            return float4(shaded, 1.0);
        }

        // Lower half of cylinder (front side curving up into the roll)
        float frontArcDist = alpha * R;
        float2 pFront = p + u.axisNormal * (frontArcDist - d);
        float2 uvFront = pFront / size;

        if (inUnitRect(uvFront)) {
            float4 frontSample = frontTex.sample(texSampler, uvFront);
            // Gentle cylindrical darkening approaching the fold crease
            float bendShade = mix(1.0, 0.78 + 0.22 * cosA, edgeTaper);
            return float4(frontSample.rgb * bendShade, 1.0);
        }

        // Revealed under-page peeking beneath the curved lip
        float lipAO = exp(-d / max(8.0, R * 0.35)) * 0.38 * shadowScale * edgeTaper;
        return float4(underSample.rgb * clamp(1.0 - lipAO, 0.25, 1.0), 1.0);
    }

    // 3. Left of the fold axis (d < 0): check if the curled-over flat back flap covers this pixel.
    float flatBackDist = piR - d; // since d < 0, flatBackDist > piR
    float2 pFlatBack = p + u.axisNormal * (flatBackDist - d);
    float2 uvFlatBack = pFlatBack / size;

    if (inUnitRect(uvFlatBack)) {
        float4 frontAtBack = frontTex.sample(texSampler, uvFlatBack);
        float bleedStrength = mix(0.22, 0.32, u.isDarkPaper);
        float3 backRGB = mix(u.paperBackColor.rgb, frontAtBack.rgb, bleedStrength);
        // Subtle gradient near the cylinder exit crease (d near 0)
        float creaseShade = 1.0 - exp(d / max(10.0, R * 0.45)) * 0.14 * edgeTaper;
        return float4(backRGB * creaseShade, 1.0);
    }

    // 4. Uncurled flat front page with soft shadow cast by the turned-over back flap edge.
    float4 frontSample = frontTex.sample(texSampler, in.uv);
    // Compute distance from the flat back flap's leading edge onto the uncurled front page
    float edgeOvershoot = max(0.0, (-d) - max(0.0, (size.x - u.axisOrigin.x) - piR));
    float flapShadow = exp(-abs(d) / max(16.0, R * 0.7)) * 0.16 * shadowScale * edgeTaper * (0.4 + 0.6 * arcLift);
    float leadingShadow = exp(-edgeOvershoot / 14.0) * 0.10 * shadowScale * edgeTaper * arcLift;
    float frontShade = clamp(1.0 - max(flapShadow, leadingShadow), 0.55, 1.0);
    return float4(frontSample.rgb * frontShade, 1.0);
}
