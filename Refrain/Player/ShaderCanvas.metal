#include <metal_stdlib>
using namespace metal;

/// One triangle covering the drawable, for `ShaderCanvas`'s fragment functions.
vertex float4 backgroundVertex(uint id [[vertex_id]]) {
    float2 corner = float2((id << 1) & 2, id & 2);
    return float4(corner * 2.0 - 1.0, 0.0, 1.0);
}
