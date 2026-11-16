// Adapted from GPUImage3 LookupFilter.metal (Brad Larson, BSD; see Vendor/GPUImage3).
// The 8x8 blue-slice lookup is unchanged; vertex plumbing and float precision
// integrate it into MetalPetal's lazy graph and preserve 16-bit export precision.
#include <metal_stdlib>
using namespace metal;
struct A7LookupVertex { float4 position [[position]]; float2 textureCoordinate; };
fragment float4 a7GPUImageLookup(A7LookupVertex in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                texture2d<float> lookup [[texture(1)]],
                                sampler sourceSampler [[sampler(0)]],
                                sampler lookupSampler [[sampler(1)]],
                                constant float & intensity [[buffer(0)]]) {
    float4 base = source.sample(sourceSampler, in.textureCoordinate);
    float blueColor = clamp(base.b, 0.0, 1.0) * 63.0;
    float2 q1, q2;
    q1.y = floor(floor(blueColor) / 8.0); q1.x = floor(blueColor) - q1.y*8.0;
    q2.y = floor(ceil(blueColor) / 8.0); q2.x = ceil(blueColor) - q2.y*8.0;
    float2 pos1 = q1*0.125 + 0.5/512.0 + (0.125-1.0/512.0)*clamp(base.rg,0.0,1.0);
    float2 pos2 = q2*0.125 + 0.5/512.0 + (0.125-1.0/512.0)*clamp(base.rg,0.0,1.0);
    float3 mapped = mix(lookup.sample(lookupSampler,pos1).rgb, lookup.sample(lookupSampler,pos2).rgb, fract(blueColor));
    return float4(mix(base.rgb,mapped,clamp(intensity,0.0,1.0)),base.a);
}
