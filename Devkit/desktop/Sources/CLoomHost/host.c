#include "loom_host.h"

#ifdef __ANDROID__
void loom_shadow(float x, float y, float w, float h, float radius, float dx, float dy, float blur, float spread, bool inset, uint32_t color) { }
void loom_cursor(uint32_t kind) { }
uint32_t loom_image_open(const char *_Nonnull path) { return 0; }
uint32_t loom_image_state(uint32_t id) { return 0; }
uint32_t loom_image_width(uint32_t id) { return 0; }
uint32_t loom_image_height(uint32_t id) { return 0; }
double loom_image_duration(uint32_t id) { return 0; }
bool loom_image_paint(uint32_t id, double time, float x, float y, float w, float h, float ix, float iy, float iw, float ih, float tl, float tr, float br, float bl, uint32_t tint, float opacity) { return 0; }
void loom_host_field(uint32_t session, const char *_Nonnull text, bool secure, uint32_t anchor, uint32_t caret, uint32_t marked_start, uint32_t marked_end, float x, float y, float w, float h) { }
void loom_host_copy(const char *_Nonnull text) { }
void loom_host_open_url(const char *_Nonnull url) { }
bool loom_access_active(void) { return 0; }
void loom_access_node(uint64_t id, uint32_t part, LoomAccessNode node, const char *_Nonnull label, const char *_Nonnull value, const char *_Nonnull help) { }
void loom_access_action(const char *_Nonnull name) { }
#endif
