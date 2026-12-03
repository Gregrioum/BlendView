#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 viewProjMatrix;
    float4 cameraPos;       // xyz = world pos, w = envIntensity
    float4 renderFlags;     // x = shadingMode (0=wire,1=solid,2=pbr), y = matCapPreset (0..3), z = wireOpacity, w = time
};

struct ObjectUniforms {
    float4x4 modelMatrix;
    float4x4 normalMatrix;
    float4 baseColor;
    float4 pbrParams;       // x = metallic, y = roughness, z = hasTexture (0/1), w = isSelected (0/1)
    float4 emissive;        // xyz = emissive color, w = unused
};

struct VertexIn {
    float3 position [[attribute(0)]];
    half4  normal   [[attribute(1)]];
    half2  uv       [[attribute(2)]];
};

struct MeshVarying {
    float4 clipPos [[position]];
    float3 worldPos;
    float3 worldNormal;
    float2 uv;
};

// MARK: - 1. Neutral Monochrome Studio Backdrop (Zero Blue / Zero Navy)

struct QuadOut {
    float4 pos [[position]];
    float2 uv;
};

vertex QuadOut backdropVertex(uint vid [[vertex_id]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    QuadOut out;
    out.pos = float4(positions[vid], 0.9999, 1.0);
    out.uv  = positions[vid] * 0.5 + 0.5;
    return out;
}

fragment float4 backdropFragment(QuadOut in [[stage_in]]) {
    float2 center = float2(0.46, 0.54);
    float dist = length((in.uv - center) * float2(1.25, 1.0));
    float3 innerCol = float3(0.168, 0.168, 0.174); // Neutral studio graphite
    float3 midCol   = float3(0.098, 0.098, 0.103); // Deep charcoal
    float3 outerCol = float3(0.052, 0.052, 0.056); // Obsidian edge

    float3 col = mix(innerCol, midCol, smoothstep(0.0, 0.58, dist));
    col = mix(col, outerCol, smoothstep(0.50, 1.15, dist));
    return float4(col, 1.0);
}

// MARK: - 2. Floor Grid & World Axes

struct GridVertex {
    float3 pos;
    float4 color;
};

struct GridOut {
    float4 clipPos [[position]];
    float4 color;
};

vertex GridOut gridVertex(
    uint vid [[vertex_id]],
    constant GridVertex *verts [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]]
) {
    GridOut out;
    out.clipPos = frame.viewProjMatrix * float4(verts[vid].pos, 1.0);
    out.color   = verts[vid].color;
    return out;
}

fragment float4 gridFragment(GridOut in [[stage_in]]) {
    return in.color;
}

// MARK: - 3. Main 3D Mesh Shader (MatCap / PBR / Wireframe + Blender Orange Selection Rim)

vertex MeshVarying meshVertex(
    VertexIn in [[stage_in]],
    constant FrameUniforms &frame [[buffer(1)]],
    constant ObjectUniforms &obj [[buffer(2)]]
) {
    MeshVarying out;
    float4 worldPos4 = obj.modelMatrix * float4(in.position, 1.0);
    out.worldPos = worldPos4.xyz;
    out.clipPos  = frame.viewProjMatrix * worldPos4;
    float3 n = normalize((obj.normalMatrix * float4(float3(in.normal.xyz), 0.0)).xyz);
    out.worldNormal = n;
    out.uv = float2(in.uv);
    return out;
}

static float3 evaluateMonochromeMatCap(int preset, float3 N, float3 V, float envIntensity) {
    float ndv = saturate(dot(N, V));
    float3 L1 = normalize(float3(-0.55, -0.48, 0.68));
    float3 L2 = normalize(float3( 0.72, -0.58, 0.36));
    float ndl1 = saturate(dot(N, L1));
    float ndl2 = saturate(dot(N, L2));

    float3 H1 = normalize(L1 + V);
    float ndh1 = saturate(dot(N, H1));
    float fresnel = pow(1.0 - ndv, 3.0);

    if (preset == 0) {
        // Matte Sculpt Clay (neutral warm-stone monochrome)
        float3 base = float3(0.58, 0.56, 0.55);
        float diff = 0.24 + ndl1 * 0.72 + ndl2 * 0.22;
        float spec = pow(ndh1, 18.0) * 0.14;
        return base * diff * envIntensity + float3(spec) + float3(fresnel * 0.12);
    } else if (preset == 1) {
        // Studio Silver (brushed monochrome aluminum)
        float3 base = float3(0.76, 0.76, 0.78);
        float envBand = pow(saturate(1.0 - abs(N.z * 0.5 + 0.5 - 0.72) * 3.0), 2.0) * 0.52;
        float spec = pow(ndh1, 64.0) * 0.85;
        float diff = 0.22 + ndl1 * 0.64 + ndl2 * 0.28;
        return (base * (diff + envBand) + float3(spec) + float3(fresnel * 0.45)) * envIntensity;
    } else if (preset == 2) {
        // Obsidian (glossy dark studio carbon)
        float3 base = float3(0.14, 0.14, 0.15);
        float spec = pow(ndh1, 96.0) * 1.05;
        float diff = 0.18 + ndl1 * 0.55 + ndl2 * 0.22;
        return (base * diff + float3(spec) + float3(fresnel * 0.52)) * envIntensity;
    } else {
        // Zebra Surface Curvature Check
        float3 R = reflect(-V, N);
        float stripe = sin((R.z * 14.0 + R.x * 6.0) * 3.14159);
        float band = smoothstep(-0.15, 0.15, stripe);
        float3 col = mix(float3(0.10, 0.10, 0.11), float3(0.92, 0.92, 0.94), band);
        return col * (0.55 + 0.45 * ndv);
    }
}

fragment float4 meshFragment(
    MeshVarying in [[stage_in]],
    constant FrameUniforms &frame [[buffer(1)]],
    constant ObjectUniforms &obj [[buffer(2)]],
    texture2d<float> baseTex [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 V = normalize(frame.cameraPos.xyz - in.worldPos);
    if (dot(N, V) < 0.0) { N = -N; } // Two-sided fallback when backface culling is off

    float envIntensity = frame.cameraPos.w;
    int shadingMode = int(round(frame.renderFlags.x));
    int matCapPreset = int(round(frame.renderFlags.y));

    float3 color;
    if (shadingMode == 0) {
        // Pure Wireframe Shading
        color = (obj.pbrParams.w > 0.5) ? float3(0.92, 0.46, 0.0) : float3(0.78, 0.78, 0.80);
        return float4(color, 0.92);
    } else if (shadingMode == 1) {
        // Solid Monochrome MatCap
        color = evaluateMonochromeMatCap(matCapPreset, N, V, envIntensity);
    } else {
        // Material Preview (Studio Metallic-Roughness PBR)
        float3 albedo = obj.baseColor.rgb;
        if (obj.pbrParams.z > 0.5) {
            albedo *= baseTex.sample(texSampler, in.uv).rgb;
        }
        float metallic = saturate(obj.pbrParams.x);
        float roughness = clamp(obj.pbrParams.y, 0.06, 1.0);

        float3 L1 = normalize(float3(-0.55, -0.48, 0.68));
        float3 L2 = normalize(float3( 0.75, -0.50, 0.35));
        float3 L3 = normalize(float3( 0.05,  0.65, -0.55));

        float ndv = saturate(dot(N, V));
        float ndl1 = saturate(dot(N, L1));
        float ndl2 = saturate(dot(N, L2));
        float ndl3 = saturate(dot(N, L3));

        float3 H1 = normalize(L1 + V);
        float3 H2 = normalize(L2 + V);
        float shininess = mix(128.0, 12.0, roughness);
        float spec1 = pow(saturate(dot(N, H1)), shininess) * mix(0.35, 1.25, metallic);
        float spec2 = pow(saturate(dot(N, H2)), shininess * 0.6) * 0.35;

        float envBand = pow(saturate(1.0 - abs(N.z * 0.5 + 0.5 - 0.72) * 3.2), 2.0) * 0.55 * (1.0 - roughness * 0.65);
        float fresnel = pow(1.0 - ndv, 3.2);

        float3 F0 = mix(float3(0.04), albedo, metallic);
        float3 diffuseTerm = albedo * (1.0 - metallic * 0.62) * (0.20 + ndl1 * 0.78 + ndl2 * 0.28 + ndl3 * 0.14);
        float3 specTerm = F0 * (envBand + fresnel * 0.65) + mix(float3(1.0), albedo, metallic) * (spec1 + spec2);

        color = (diffuseTerm + specTerm) * envIntensity + obj.emissive.rgb;
    }

    // Subtle Blender Logo Orange (#EA7600) Fresnel rim highlight on selected object
    if (obj.pbrParams.w > 0.5) {
        float rim = pow(1.0 - saturate(dot(N, V)), 3.2);
        float3 blenderOrange = float3(0.918, 0.463, 0.0);
        color = mix(color, blenderOrange, rim * 0.58);
    }

    // Soft ACES-like filmic tone mapping
    color = (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
    return float4(saturate(color), 1.0);
}

fragment float4 wireOverlayFragment(
    MeshVarying in [[stage_in]],
    constant FrameUniforms &frame [[buffer(1)]],
    constant ObjectUniforms &obj [[buffer(2)]]
) {
    float opacity = frame.renderFlags.z;
    float3 col = (obj.pbrParams.w > 0.5) ? float3(0.918, 0.463, 0.0) : float3(0.86, 0.86, 0.88);
    return float4(col, opacity);
}
