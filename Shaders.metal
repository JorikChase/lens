#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float2 screenUV;
};

struct Lens {
    float2 position;
    float2 size;
    float borderRadius; 
    float _pad; // Alignment
};

struct Uniforms {
    float2 resolution;
    int lensCount;
    float time;
    float lensHeight;
    float edgeSoftness;
    float lensSlope;
    float minLevel;
    float maxLevel;
};

// Polynomial Smooth Max (for blending and shape smoothing)
// Returns approx max(a, b) but smooths the intersection.
float smax(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (a - b) / k, 0.0, 1.0);
    return mix(b, a, h) + k * h * (1.0 - h);
}

// Polynomial Smooth Min (for blending)
float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

// Smooth Rounded Rectangle Function with Seamless Distance Field Blending
float getLensHeight(float2 uv, constant Lens *lenses, int count, float aspect, constant Uniforms &u) {
    // Initialize with a large positive distance (far outside)
    float minD = 1000.0;
    
    // Parameters
    // k_shape is now controlled by lens.borderRadius
    float k_blend = 0.15; // Blending strength between lenses (Liquid merge)
    // float edge_softness = 0.025; // Controlled by Uniforms now

    for (int i = 0; i < count; i++) {
        float2 p = uv - lenses[i].position;
        p.x *= aspect; 
        
        float2 halfSize = max(float2(lenses[i].size.x * aspect, lenses[i].size.y), float2(0.001));

        // Signed Distance to Box Edges
        float dx = abs(p.x) - halfSize.x;
        float dy = abs(p.y) - halfSize.y;
        
        // Smooth Max of dimensions (Round Box Shape)
        float d = smax(dx, dy, lenses[i].borderRadius);
        
        // Union of shapes: smin(d1, d2)
        // We accumulate the SIGNED DISTANCE, not the height.
        if (i == 0) minD = d;
        else minD = smin(minD, d, k_blend);
    }
    
    // Convert Final Combined Distance to Height
    // Inside the union shape, minD is negative.
    // We want a flat plateau with soft edges.
    // We use the uniform edgeSoftness
    float h = smoothstep(0.0, u.edgeSoftness, -minD);
    
    // Make the profile "rounder" (convex)
    // smoothstep is S-shaped. pow(h, <1.0) pushes it up, making the "shoulder" rounder.
    h = pow(h, u.lensSlope);
    
    // Apply Levels (Min/Max Output)
    h = mix(u.minLevel, u.maxLevel, h);
    
    return h;
}

// Map determines coverage (for discarding fragments)
float map(float2 uv, constant Lens *lenses, int count, float aspect, constant Uniforms &u) {
    // If height is negligible, we are outside
    return (getLensHeight(uv, lenses, count, aspect, u) > 0.001) ? -1.0 : 1.0; 
}

float getHeight(float2 uv, constant Lens *lenses, int count, float aspect, constant Uniforms &u) {
    return getLensHeight(uv, lenses, count, aspect, u);
}

vertex VertexOut vertex_main(uint vertexID [[vertex_id]],
                             constant float4 *vertices [[buffer(0)]]) {
    VertexOut out;
    float4 v = vertices[vertexID];
    out.position = float4(v.x, v.y, 0.0, 1.0);
    out.uv = v.zw;
    out.screenUV = float2(v.z, v.w);
    return out;
}

fragment float4 fragment_main(VertexOut in [[stage_in]],
                              texture2d<float> screenTexture [[texture(0)]],
                              texture2d<float> heightMap [[texture(1)]], // New Height Map Texture
                              constant Uniforms &u [[buffer(0)]],
                              constant Lens *lenses [[buffer(1)]]) {
    
    float aspect = u.resolution.x / u.resolution.y;
    constexpr sampler s(mag_filter::linear, min_filter::linear);
    
    // 1. Basic Shape Check (Lenses + Paint)
    float d = map(in.uv, lenses, u.lensCount, aspect, u);
    float paintHeight = heightMap.sample(s, in.uv).r; // Sample Paint Height
    
    if (d > 0.001 && paintHeight <= 0.001) discard_fragment(); // Clip if outside both
    
    // 2. Coherent Normal Calculation (The Fix)
    // Instead of derived raw distance (which has X artifacts),
    // we derive the gradient of our smooth 'Height Map'.
    float2 eps = float2(0.002, 0.0);
    
    // Total Height = Lens Height + Paint Height
    float hC = getHeight(in.uv, lenses, u.lensCount, aspect, u) + paintHeight;
    float hX = (getHeight(in.uv + eps.xy, lenses, u.lensCount, aspect, u) + heightMap.sample(s, in.uv + eps.xy).r) - hC;
    float hY = (getHeight(in.uv + eps.yx, lenses, u.lensCount, aspect, u) + heightMap.sample(s, in.uv + eps.yx).r) - hC;
    
    // We do NOT normalize. We want the flat center to have (0,0) offset.
    // Use u.lensHeight for Normal Strength
    // For paint, we can use a fixed multiplier or uniform if we want.
    // Let's assume paintHeight 0..1 is roughly equivalent to lensHeight scale.
    float2 normal = float2(hX, hY) * u.lensHeight; 

    
    // 3. Optical Refraction (Coherent)
    // Only bend light where the normal exists (edges). Center is flat.
    float refractionStrength = 0.05; 
    float dispersionStrength = 0.015; 
    
    // Chromatic Aberration (Dispersion)
    float2 rUV = in.screenUV - normal * (refractionStrength + dispersionStrength);
    float2 gUV = in.screenUV - normal * refractionStrength;
    float2 bUV = in.screenUV - normal * (refractionStrength - dispersionStrength);
    
    float r = screenTexture.sample(s, rUV).r;
    float g = screenTexture.sample(s, gUV).g;
    float b = screenTexture.sample(s, bUV).b;
    
    // 4. Visual Polish
    float3 col = float3(r, g, b);
    
    // Add a very subtle glass gloss, but NO white border
    // This adds a tiny bit of "light" to the top-left of the bevels for 3D feel
    float light = dot(normal, normalize(float2(-1.0, -1.0)));
    col += float3(1.0) * smoothstep(0.0, 1.0, light) * 0.15;

    // Saturation Boost (Liquid Glass Look)
    float3 gray = dot(col, float3(0.299, 0.587, 0.114));
    col = mix(gray, col, 1.2);

    return float4(col, 1.0);
}
// --- Stroke Rendering ---

struct PointVertexOut {
    float4 position [[position]];
    float size [[point_size]];
    float intensity;
};

vertex PointVertexOut vertex_brush(uint vertexID [[vertex_id]],
                                   constant vector_float2 *points [[buffer(0)]],
                                   constant float *intensities [[buffer(1)]],
                                   constant float *sizes [[buffer(2)]],
                                   constant Uniforms &u [[buffer(3)]]) {
    PointVertexOut out;
    float2 p = points[vertexID];
    out.position = float4(p.x * 2.0 - 1.0, (1.0 - p.y) * 2.0 - 1.0, 0.0, 1.0);
    out.size = sizes[vertexID] * u.resolution.y; // Scale relative to screen height
    out.intensity = intensities[vertexID];
    return out;
}

fragment float4 fragment_brush(PointVertexOut in [[stage_in]],
                               float2 pointCoord [[point_coord]]) {
    float2 centered = pointCoord - 0.5;
    float dist = length(centered) * 2.0; 
    float falloff = smoothstep(1.0, 0.0, dist); 
    // Additive blending: alpha affects how much is added
    return float4(in.intensity * falloff, 0, 0, falloff * 0.1); 
}
