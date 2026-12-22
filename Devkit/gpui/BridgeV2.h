#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#define LOOM_GPUI_V2_MAJOR 2
#define LOOM_GPUI_V2_MINOR 1

typedef uint64_t LoomSurface;
typedef struct { const uint8_t *data; size_t length; } LoomBytes;
LoomSurface loom_gpui_v2_create(uintptr_t metalLayer, uint32_t widthPx, uint32_t heightPx, float scale);
bool loom_gpui_v2_resize(LoomSurface surface, uint32_t widthPx, uint32_t heightPx, float scale);
void loom_gpui_v2_destroy(LoomSurface surface);
bool loom_gpui_v2(LoomSurface surface, LoomBytes frame);

enum LoomOpcode {
    LoomBegin = 1, LoomEnd = 2, LoomQuad = 3, LoomLinearGradient = 4, LoomImage = 5, LoomPath = 6,
    LoomPushClip = 7, LoomPopClip = 8, LoomPushOpacity = 9, LoomPopOpacity = 10,
    LoomPushTransform = 11, LoomPopTransform = 12, LoomRegisterImage = 13, LoomReleaseImage = 14,
    LoomRegisterPath = 15, LoomReleasePath = 16, LoomKeep = 32
};

#pragma pack(push, 1)
typedef struct { uint32_t opcode, totalBytesIncludingHeader; } LoomRecord;
typedef struct { uint32_t major, minor; uint64_t sequence; double seconds; } LoomBeginPayload;
typedef struct { float x, y, width, height; } LoomRect;
typedef struct { float topLeft, topRight, bottomRight, bottomLeft; } LoomRadii;
typedef struct { uint64_t sequence; uint32_t first, count; } LoomKeepPayload;
typedef struct { LoomRect rect; LoomRadii radii; } LoomClipPayload;
typedef struct { float opacity; } LoomOpacityPayload;
typedef struct { float a, b, c, d, tx, ty; } LoomTransformPayload;
typedef uint32_t LoomRRGGBBAA;
typedef struct {
    LoomRect rect;
    LoomRadii radii;
    LoomRRGGBBAA fill;
    float borderWidth;
    LoomRRGGBBAA border;
    float shadowX, shadowY, blur, spread;
    LoomRRGGBBAA shadow;
} LoomQuadPayload;

typedef struct { float location; LoomRRGGBBAA color; } LoomStop;
typedef struct {
    LoomRect rect;
    LoomRadii radii;
    float unitStartX, unitStartY, unitEndX, unitEndY;
    uint32_t stopCount;
    LoomStop stops[];
} LoomGradientPayload;

typedef struct { uint64_t handle, generation; } LoomResource;
typedef struct {
    LoomResource key;
    uint32_t widthPx, heightPx, bytesPerRow;
    uint8_t premultipliedBGRA8[];
} LoomRegisterImagePayload;
typedef struct {
    LoomResource key;
    LoomRect rect;
    LoomRadii radii;
    LoomRect unitContentsRect;
    float opacity;
} LoomImagePayload;
typedef LoomResource LoomReleasePayload;

enum LoomPathVerb { LoomMove = 0, LoomLine = 1, LoomQuadratic = 2, LoomCubic = 3, LoomClose = 4 };
typedef struct { uint32_t verb; float x1, y1, x2, y2, x3, y3; } LoomCommand;
typedef struct { LoomResource key; uint32_t count; LoomCommand commands[]; } LoomRegisterPathPayload;
enum LoomPaint { LoomFill = 0, LoomStroke = 1 };
enum LoomCap { LoomButt = 0, LoomRoundCap = 1, LoomSquare = 2 };
enum LoomJoin { LoomMiter = 0, LoomRoundJoin = 1, LoomBevel = 2 };
typedef struct {
    LoomResource key;
    uint32_t paint;
    LoomRRGGBBAA color;
    float width;
    uint32_t cap, join, evenOdd;
    float miterLimit, trimStart, trimEnd, dashPhase;
    uint32_t dashCount;
    float dashes[];
} LoomPathPayload;

enum LoomShapesOpcode {
    LoomRadialGradient = 64, LoomSweepGradient = 65,
    LoomBeginMask = 66, LoomMaskContent = 67, LoomEndMask = 68
};
typedef LoomGradientPayload LoomRadialPayload;
typedef LoomGradientPayload LoomSweepPayload;

enum LoomEffectsOpcode {
    LoomBackdrop = 69, LoomBeginShadow = 70, LoomEndShadow = 71,
    LoomPushBlend = 72, LoomPopBlend = 73, LoomPushLayer = 74, LoomPopLayer = 75
};
typedef struct {
    LoomRect rect;
    LoomRadii radii;
    float blur, saturation, level, slope, bend;
    LoomRRGGBBAA tint, fallback;
    uint32_t inLinearLight;
    float rim;
} LoomBackdropPayload;
typedef struct { float x, y, blur; LoomRRGGBBAA color; uint32_t hidesContent; } LoomShadowPayload;
enum LoomBlend { LoomSoftLight = 0, LoomImageSoftLight = 1 };
typedef struct { uint32_t mode; float opacity; } LoomBlendPayload;
#pragma pack(pop)

typedef struct { uint8_t *data; size_t length; } LoomOutput;
bool loom_gpui_v2_render(uint32_t widthPx, uint32_t heightPx, float scale, LoomBytes frame, LoomOutput bgra);
static inline bool loom_gpui_v2_readback(uint32_t widthPx, uint32_t heightPx, float scale,
                                         const uint8_t *bytes, size_t length, uint8_t *bgra, size_t capacity) {
    return loom_gpui_v2_render(widthPx, heightPx, scale, (LoomBytes){bytes, length}, (LoomOutput){bgra, capacity});
}

typedef struct { double *data; size_t length; } LoomNumbers;
bool loom_gpui_v2_statistics(LoomSurface surface, LoomNumbers values);
static inline bool loom_gpui_v2_statistics_read(LoomSurface surface, double *values, size_t count) {
    return loom_gpui_v2_statistics(surface, (LoomNumbers){values, count});
}
