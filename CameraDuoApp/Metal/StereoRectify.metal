#include <metal_stdlib>
using namespace metal;

struct StereoRectifyUniforms {
    float cropScale;
    float verticalOffset;
    float horizontalShift;
    float cosRoll;
    float sinRoll;
    float k1;
    float k2;
    float p1;
    float p2;
    int previewMode;
    float eisScale;
    float eisCosRoll;
    float eisSinRoll;
    float eisShiftX;
    float eisShiftY;
};

/// Shared stereo-locked dynamic EIS homography centered around each eye's rectified optical principal point (0, 0).
/// Uses isotropic aspect-ratio scaling (`x * aspect` -> rotate -> `/ aspect`) so 16:9 roll compensation
/// produces pure rigid rotation with ZERO parallelogram shear!
inline float2 applyStereoLockedEIS(float2 centered, float aspect, constant StereoRectifyUniforms& u) {
    float invEIS = 1.0 / max(u.eisScale, 1.0);
    float2 zoomed = centered * invEIS;
    float2 iso = float2(zoomed.x * aspect, zoomed.y);
    float2 rotatedIso = float2(
        iso.x * u.eisCosRoll - iso.y * u.eisSinRoll,
        iso.x * u.eisSinRoll + iso.y * u.eisCosRoll
    );
    float2 stabilized = float2(rotatedIso.x / max(aspect, 0.1), rotatedIso.y);
    stabilized.x += u.eisShiftX;
    stabilized.y += u.eisShiftY;
    return stabilized;
}

/// Applies the exact same stereo-locked dynamic EIS homography to the Left (Main Wide 1x) camera.
/// Works seamlessly on BGRA (`bgra8Unorm`), 10-bit HLG HDR YCbCr (`r16Unorm` Y + `rg16Unorm` UV),
/// and 8-bit YCbCr (`r8Unorm` Y + `rg8Unorm` UV) planes with zero color-space loss!
kernel void stabilizeLeftEye(
    texture2d<float, access::sample> wideTexture [[texture(0)]],
    texture2d<float, access::write> stabilizedLeft [[texture(1)]],
    constant StereoRectifyUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= stabilizedLeft.get_width() || gid.y >= stabilizedLeft.get_height()) {
        return;
    }

    constexpr sampler linearClamp(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );

    float2 size = float2(stabilizedLeft.get_width(), stabilizedLeft.get_height());
    float aspect = size.x / max(size.y, 1.0);
    float2 uv = (float2(gid) + 0.5) / size;
    float2 centered = (uv - 0.5) * 2.0;
    float2 stabilized = applyStereoLockedEIS(centered, aspect, u);
    float2 sampleUV = stabilized * 0.5 + 0.5;
    stabilizedLeft.write(wideTexture.sample(linearClamp, sampleUV), gid);
}

/// Rectifies the Ultra-Wide (0.5x) sensor frame to match the Main Wide (1x) camera AND applies the
/// exact same stereo-locked dynamic EIS homography in ONE single GPU pass (zero extra bandwidth!):
/// 1. Applies shared stereo-locked EIS principal-point zoom + gyro roll/shift compensation
/// 2. Applies horizontal convergence shift & vertical disparity removal
/// 3. Applies roll leveling rotation
/// 4. Applies optical crop zoom (`1.0 / cropScale`)
/// 5. Evaluates inverse Brown-Conrady radial/tangential distortion
kernel void rectifyRightEye(
    texture2d<float, access::sample> ultraWideTexture [[texture(0)]],
    texture2d<float, access::write> rectifiedRight [[texture(1)]],
    constant StereoRectifyUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= rectifiedRight.get_width() || gid.y >= rectifiedRight.get_height()) {
        return;
    }

    constexpr sampler linearClamp(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );

    float2 size = float2(rectifiedRight.get_width(), rectifiedRight.get_height());
    float aspect = size.x / max(size.y, 1.0);
    float2 uv = (float2(gid) + 0.5) / size;

    // Centered normalized coordinates [-1, 1] -> aspect-safe shared stereo-locked EIS first!
    float2 centered = applyStereoLockedEIS((uv - 0.5) * 2.0, aspect, u);

    // Apply stereo convergence and vertical rectification offset
    centered.x += u.horizontalShift;
    centered.y += u.verticalOffset;

    // Apply aspect-safe static lens roll calibration
    float2 calIso = float2(centered.x * aspect, centered.y);
    float2 rotCalIso = float2(
        calIso.x * u.cosRoll - calIso.y * u.sinRoll,
        calIso.x * u.sinRoll + calIso.y * u.cosRoll
    );
    float2 rotated = float2(rotCalIso.x / max(aspect, 0.1), rotCalIso.y);

    // Zoom crop from Ultra-Wide FOV to match Wide 1x FOV
    float invScale = 1.0 / max(u.cropScale, 1.0);
    float2 cropped = rotated * invScale;

    // Inverse Brown-Conrady distortion lookup
    float r2 = dot(cropped, cropped);
    float r4 = r2 * r2;
    float radial = 1.0 + u.k1 * r2 + u.k2 * r4;
    float2 distorted = float2(
        cropped.x * radial + 2.0 * u.p1 * cropped.x * cropped.y + u.p2 * (r2 + 2.0 * cropped.x * cropped.x),
        cropped.y * radial + u.p1 * (r2 + 2.0 * cropped.y * cropped.y) + 2.0 * u.p2 * cropped.x * cropped.y
    );

    float2 sampleUV = distorted * 0.5 + 0.5;
    float4 color = ultraWideTexture.sample(linearClamp, sampleUV);
    rectifiedRight.write(color, gid);
}

/// Composites left (Wide) and rectified right (Ultra-Wide) frames into a real-time viewfinder preview.
/// previewMode: 0 = SBS, 1 = Red-Cyan Anaglyph, 2 = Left Only, 3 = Right Only, 4 = Split Compare
kernel void composeStereoPreview(
    texture2d<float, access::sample> leftEye [[texture(0)]],
    texture2d<float, access::sample> rightEye [[texture(1)]],
    texture2d<float, access::write> output [[texture(2)]],
    constant StereoRectifyUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }

    constexpr sampler linearClamp(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );

    float2 size = float2(output.get_width(), output.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float4 outColor;

    if (u.previewMode == 0) {
        // Side-by-Side
        if (uv.x < 0.5) {
            outColor = leftEye.sample(linearClamp, float2(uv.x * 2.0, uv.y));
        } else {
            outColor = rightEye.sample(linearClamp, float2((uv.x - 0.5) * 2.0, uv.y));
        }
    } else if (u.previewMode == 1) {
        // Red-Cyan Anaglyph for quick disparity inspection without Vision Pro
        float4 l = leftEye.sample(linearClamp, uv);
        float4 r = rightEye.sample(linearClamp, uv);
        outColor = float4(l.r, r.g, r.b, 1.0);
    } else if (u.previewMode == 2) {
        outColor = leftEye.sample(linearClamp, uv);
    } else if (u.previewMode == 3) {
        outColor = rightEye.sample(linearClamp, uv);
    } else {
        // Split Compare with center divider
        if (abs(uv.x - 0.5) < 0.002) {
            outColor = float4(1.0, 0.85, 0.2, 1.0);
        } else if (uv.x < 0.5) {
            outColor = leftEye.sample(linearClamp, uv);
        } else {
            outColor = rightEye.sample(linearClamp, uv);
        }
    }

    output.write(outColor, gid);
}
