// CoreText Dynamic Type & Lossless UTF-8 Text Capture interposer for headless Mac Catalyst rendering.
// Loaded via DYLD_INSERT_LIBRARIES after retagging this dylib from iOS to Catalyst.
//
// 1. Dynamic Type interposition: requests platform 0 (iOS) so UIFont, UIFontMetrics, and SwiftUI
//    text styles follow genuine iPhone Dynamic Type curves under Mac Catalyst.
// 2. Lossless CoreText UTF-8 line capture WITH CFRelease eviction: intercepts CTLine/CTTypesetter/
//    CTFramesetter creation, evicts freed pointers immediately on CFRelease (zero stale-pointer
//    collisions), and records exact UTF-8 text + font weight/condensed width + truncation on CTLineDraw.

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern CTFontDescriptorRef CTFontDescriptorCreateWithTextStyleAndAttributes(
    CFStringRef style,
    CFStringRef size,
    CFDictionaryRef attributes
);
extern double CTFontDescriptorGetTextStyleSize(
    CFStringRef style,
    CFStringRef size,
    int platform,
    void *out
);
extern const CFStringRef kCTFontTextStylePlatformAttribute;

// MARK: - 1. iOS Dynamic Type Interposition

static int stebe_ios_dynamic_type_enabled(void) {
    const char *disabled = getenv("STEBE_DISABLE_IOS_DYNAMIC_TYPE");
    if (disabled != NULL && strcmp(disabled, "1") == 0) {
        return 0;
    }
    return 1;
}

static CTFontDescriptorRef stebe_ios_create_font_descriptor_with_text_style(
    CFStringRef style,
    CFStringRef size,
    CFDictionaryRef attributes
) {
    if (!stebe_ios_dynamic_type_enabled()) {
        return CTFontDescriptorCreateWithTextStyleAndAttributes(style, size, attributes);
    }

    CFMutableDictionaryRef mutable_attributes = attributes
        ? CFDictionaryCreateMutableCopy(NULL, 0, attributes)
        : CFDictionaryCreateMutable(
            NULL,
            0,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks
        );

    CFDictionaryRemoveValue(mutable_attributes, CFSTR("NSCTFontTargetEnvironmentAttribute"));

    if (!CFDictionaryContainsKey(mutable_attributes, kCTFontTextStylePlatformAttribute)) {
        int ios_platform = 0;
        CFNumberRef platform_number = CFNumberCreate(NULL, kCFNumberIntType, &ios_platform);
        CFDictionarySetValue(mutable_attributes, kCTFontTextStylePlatformAttribute, platform_number);
        CFRelease(platform_number);
    }

    CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithTextStyleAndAttributes(
        style,
        size,
        mutable_attributes
    );
    CFRelease(mutable_attributes);
    return descriptor;
}

static double stebe_ios_get_text_style_size(
    CFStringRef style,
    CFStringRef size,
    int platform,
    void *out
) {
    int effective_platform = (stebe_ios_dynamic_type_enabled() && platform == -1) ? 0 : platform;
    return CTFontDescriptorGetTextStyleSize(style, size, effective_platform, out);
}

// MARK: - 2. Lossless CoreText UTF-8 Line Capture (with CFRelease Eviction)

#define STEBE_CT_CACHE_SIZE 16384

typedef struct {
    const void *key_ptr;
    CFStringRef text;
    int is_truncated;
} stebe_ct_cache_entry_t;

static pthread_mutex_t g_ct_mutex = PTHREAD_MUTEX_INITIALIZER;
static stebe_ct_cache_entry_t g_ct_cache[STEBE_CT_CACHE_SIZE];

static int g_capture_active = 0;
static double g_capture_layer_height_px = 0.0;
static double g_capture_pixel_scale = 3.0;

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int count;
} stebe_json_buf_t;

static stebe_json_buf_t g_capture_buf = { NULL, 0, 0, 0 };

static size_t stebe_ptr_slot(const void *ptr) {
    uintptr_t v = (uintptr_t)ptr;
    v ^= v >> 16;
    v *= 0x45d9f3b;
    v ^= v >> 16;
    return (size_t)(v & (STEBE_CT_CACHE_SIZE - 1));
}

static void stebe_cache_store(const void *key_ptr, CFStringRef str, int is_truncated) {
    if (!key_ptr || !str) return;
    CFStringRef copy = CFStringCreateCopy(NULL, str);
    if (!copy) return;

    pthread_mutex_lock(&g_ct_mutex);
    size_t slot = stebe_ptr_slot(key_ptr);
    if (g_ct_cache[slot].text != NULL) {
        CFRelease(g_ct_cache[slot].text);
    }
    g_ct_cache[slot].key_ptr = key_ptr;
    g_ct_cache[slot].text = copy;
    g_ct_cache[slot].is_truncated = is_truncated;
    pthread_mutex_unlock(&g_ct_mutex);
}

static void stebe_cache_evict(const void *key_ptr) {
    if (!key_ptr) return;
    size_t slot = stebe_ptr_slot(key_ptr);
    // Fast lock-free pre-check to avoid mutex contention on millions of unrelated CFReleases.
    if (g_ct_cache[slot].key_ptr != key_ptr) return;

    pthread_mutex_lock(&g_ct_mutex);
    if (g_ct_cache[slot].key_ptr == key_ptr) {
        CFStringRef old = g_ct_cache[slot].text;
        g_ct_cache[slot].key_ptr = NULL;
        g_ct_cache[slot].text = NULL;
        g_ct_cache[slot].is_truncated = 0;
        pthread_mutex_unlock(&g_ct_mutex);
        if (old != NULL) {
            CFRelease(old);
        }
        return;
    }
    pthread_mutex_unlock(&g_ct_mutex);
}

static CFStringRef stebe_cache_lookup_copy(const void *key_ptr, int *out_truncated) {
    if (!key_ptr) return NULL;
    pthread_mutex_lock(&g_ct_mutex);
    size_t slot = stebe_ptr_slot(key_ptr);
    CFStringRef result = NULL;
    if (g_ct_cache[slot].key_ptr == key_ptr && g_ct_cache[slot].text != NULL) {
        result = CFRetain(g_ct_cache[slot].text);
        if (out_truncated) *out_truncated = g_ct_cache[slot].is_truncated;
    }
    pthread_mutex_unlock(&g_ct_mutex);
    return result;
}

static void stebe_buf_ensure(stebe_json_buf_t *b, size_t extra) {
    if (b->len + extra + 1 <= b->cap) return;
    size_t next_cap = b->cap == 0 ? 4096 : b->cap * 2;
    while (next_cap < b->len + extra + 1) next_cap *= 2;
    char *next = (char *)realloc(b->data, next_cap);
    if (!next) return;
    b->data = next;
    b->cap = next_cap;
}

static void stebe_buf_append_str(stebe_json_buf_t *b, const char *s) {
    size_t n = strlen(s);
    stebe_buf_ensure(b, n);
    if (!b->data) return;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static void stebe_buf_append_json_escaped(stebe_json_buf_t *b, const char *utf8) {
    stebe_buf_append_str(b, "\"");
    for (const unsigned char *p = (const unsigned char *)utf8; *p; p++) {
        unsigned char c = *p;
        if (c == '"') {
            stebe_buf_append_str(b, "\\\"");
        } else if (c == '\\') {
            stebe_buf_append_str(b, "\\\\");
        } else if (c == '\n') {
            stebe_buf_append_str(b, "\\n");
        } else if (c == '\r') {
            stebe_buf_append_str(b, "\\r");
        } else if (c == '\t') {
            stebe_buf_append_str(b, "\\t");
        } else if (c < 0x20) {
            char esc[8];
            snprintf(esc, sizeof(esc), "\\u%04x", c);
            stebe_buf_append_str(b, esc);
        } else {
            stebe_buf_ensure(b, 1);
            if (b->data) {
                b->data[b->len++] = (char)c;
                b->data[b->len] = '\0';
            }
        }
    }
    stebe_buf_append_str(b, "\"");
}

static char *stebe_cfstring_to_utf8(CFStringRef str) {
    if (!str) return NULL;
    CFIndex len = CFStringGetLength(str);
    CFIndex max_bytes = CFStringGetMaximumSizeForEncoding(len, kCFStringEncodingUTF8) + 1;
    char *buf = (char *)malloc((size_t)max_bytes);
    if (!buf) return NULL;
    if (!CFStringGetCString(str, buf, max_bytes, kCFStringEncodingUTF8)) {
        free(buf);
        return NULL;
    }
    return buf;
}

static double stebe_extract_css_weight(CTFontRef font) {
    if (!font) return 400.0;
    CFDictionaryRef traits = CTFontCopyTraits(font);
    double css_weight = 400.0;
    if (traits) {
        CFNumberRef weight_num = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontWeightTrait);
        double apple_w = 0.0;
        if (weight_num && CFNumberGetValue(weight_num, kCFNumberDoubleType, &apple_w)) {
            if (apple_w <= -0.6) css_weight = 100.0;
            else if (apple_w <= -0.45) css_weight = 200.0;
            else if (apple_w <= -0.2) css_weight = 300.0;
            else if (apple_w < 0.15) css_weight = 400.0;
            else if (apple_w < 0.27) css_weight = 500.0;
            else if (apple_w < 0.35) css_weight = 600.0;
            else if (apple_w < 0.50) css_weight = 700.0;
            else if (apple_w < 0.60) css_weight = 800.0;
            else css_weight = 900.0;
        }
        CFRelease(traits);
    }
    CTFontSymbolicTraits sym = CTFontGetSymbolicTraits(font);
    if ((sym & kCTFontTraitBold) && css_weight < 600.0) {
        css_weight = 700.0;
    }
    return css_weight;
}

static double stebe_extract_width_trait(CTFontRef font) {
    if (!font) return 0.0;
    double width_trait = 0.0;
    CFDictionaryRef traits = CTFontCopyTraits(font);
    if (traits) {
        CFNumberRef width_num = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontWidthTrait);
        if (width_num) {
            CFNumberGetValue(width_num, kCFNumberDoubleType, &width_trait);
        }
        CFRelease(traits);
    }
    CTFontSymbolicTraits sym = CTFontGetSymbolicTraits(font);
    if ((sym & kCTFontTraitCondensed) && width_trait >= -0.05) {
        width_trait = -0.25;
    }
    return width_trait;
}

static int stebe_extract_color_rgba(CGColorRef color, int *r, int *g, int *b, double *a) {
    if (!color) return 0;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef converted = srgb ? CGColorCreateCopyByMatchingToColorSpace(srgb, kCGRenderingIntentDefault, color, NULL) : NULL;
    if (srgb) CGColorSpaceRelease(srgb);
    CGColorRef src = converted ? converted : color;
    size_t n = CGColorGetNumberOfComponents(src);
    const CGFloat *comps = CGColorGetComponents(src);
    int ok = 0;
    if (comps && n >= 4) {
        *r = (int)(fmax(0.0, fmin(1.0, comps[0])) * 255.0 + 0.5);
        *g = (int)(fmax(0.0, fmin(1.0, comps[1])) * 255.0 + 0.5);
        *b = (int)(fmax(0.0, fmin(1.0, comps[2])) * 255.0 + 0.5);
        *a = (double)comps[3];
        ok = 1;
    } else if (comps && n == 2) {
        int v = (int)(fmax(0.0, fmin(1.0, comps[0])) * 255.0 + 0.5);
        *r = v; *g = v; *b = v;
        *a = (double)comps[1];
        ok = 1;
    }
    if (converted) CGColorRelease(converted);
    return ok;
}

static void stebe_record_ctline_draw(CTLineRef line, CGContextRef context) {
    if (!line || !context) return;

    int is_truncated = 0;
    CFStringRef full_str = stebe_cache_lookup_copy(line, &is_truncated);
    CFIndex full_len = full_str ? CFStringGetLength(full_str) : 0;
    CFRange line_range = CTLineGetStringRange(line);

    // Sanity check: if line_range exceeds cached string, discard cache match to prevent mismatches.
    if (full_str && line_range.length > full_len) {
        CFRelease(full_str);
        full_str = NULL;
        full_len = 0;
    }

    CGPoint text_pos = CGContextGetTextPosition(context);
    CGAffineTransform ctm = CGContextGetCTM(context);
    CGAffineTransform tm = CGContextGetTextMatrix(context);

    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex run_count = runs ? CFArrayGetCount(runs) : 0;

    for (CFIndex i = 0; i < run_count; i++) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        if (!run) continue;

        CFRange run_range = CTRunGetStringRange(run);
        CFIndex glyph_count = CTRunGetGlyphCount(run);
        if (run_range.length <= 0) continue;

        // Detect native Apple CoreText ellipsis truncation even when created by private SwiftUI constructors:
        // when CoreText replaces a dropped multi-character tail with a single "…" glyph, glyph_count == 1
        // while run_range.length >= 4.
        int run_is_ellipsis_truncated = is_truncated;
        if (glyph_count == 1 && run_range.length >= 4) {
            run_is_ellipsis_truncated = 1;
        }

        char *utf8 = NULL;
        if (run_is_ellipsis_truncated && glyph_count == 1 && run_range.length >= 4) {
            utf8 = strdup("\xE2\x80\xA6");
        } else if (full_str) {
            CFIndex rel_start = run_range.location;
            if (rel_start < 0 || rel_start + run_range.length > full_len) {
                rel_start = run_range.location - line_range.location;
            }
            if (rel_start >= 0 && rel_start + run_range.length <= full_len) {
                CFStringRef slice = CFStringCreateWithSubstring(NULL, full_str, CFRangeMake(rel_start, run_range.length));
                if (slice) {
                    utf8 = stebe_cfstring_to_utf8(slice);
                    CFRelease(slice);
                }
            }
        }

        CFDictionaryRef attrs = CTRunGetAttributes(run);
        CTFontRef font = attrs ? (CTFontRef)CFDictionaryGetValue(attrs, kCTFontAttributeName) : NULL;
        double font_size_pt = font ? (double)CTFontGetSize(font) : 17.0;
        double css_weight = stebe_extract_css_weight(font);
        double width_trait = stebe_extract_width_trait(font);
        int is_italic = (font && (CTFontGetSymbolicTraits(font) & kCTFontTraitItalic)) ? 1 : 0;

        char *ps_name = NULL;
        char *family_name = NULL;
        if (font) {
            CFStringRef ps = CTFontCopyPostScriptName(font);
            if (ps) {
                ps_name = stebe_cfstring_to_utf8(ps);
                CFRelease(ps);
            }
            CFStringRef fam = CTFontCopyFamilyName(font);
            if (fam) {
                family_name = stebe_cfstring_to_utf8(fam);
                CFRelease(fam);
            }
        }

        int cr = 0, cg = 0, cb = 0;
        double ca = 1.0;
        int has_color = 0;
        if (attrs) {
            CGColorRef fg = (CGColorRef)CFDictionaryGetValue(attrs, kCTForegroundColorAttributeName);
            if (fg && CFGetTypeID(fg) == CGColorGetTypeID()) {
                has_color = stebe_extract_color_rgba(fg, &cr, &cg, &cb, &ca);
            }
        }

        CGFloat x_offset = CTLineGetOffsetForStringIndex(line, run_range.location, NULL);
        CGPoint pt_in_text = CGPointMake(text_pos.x + x_offset, text_pos.y);
        CGPoint pt_user = CGPointApplyAffineTransform(pt_in_text, tm);
        CGPoint pt_page = CGPointApplyAffineTransform(pt_user, ctm);

        double x_px = (double)pt_page.x;
        double y_svg_px = g_capture_layer_height_px - (double)pt_page.y;
        double scale_x = hypot((double)ctm.a, (double)ctm.b);
        double font_size_px = font_size_pt * (scale_x > 0.01 ? scale_x : g_capture_pixel_scale);
        double run_width_px = (double)CTRunGetTypographicBounds(run, CFRangeMake(0, 0), NULL, NULL, NULL)
            * (scale_x > 0.01 ? scale_x : g_capture_pixel_scale);

        pthread_mutex_lock(&g_ct_mutex);
        if (g_capture_active) {
            if (g_capture_buf.count > 0) {
                stebe_buf_append_str(&g_capture_buf, ",");
            }
            stebe_buf_append_str(&g_capture_buf, "{\"text\":");
            stebe_buf_append_json_escaped(&g_capture_buf, utf8 ? utf8 : "");
            stebe_buf_append_str(&g_capture_buf, ",\"psName\":");
            stebe_buf_append_json_escaped(&g_capture_buf, ps_name ? ps_name : "");
            stebe_buf_append_str(&g_capture_buf, ",\"familyName\":");
            stebe_buf_append_json_escaped(&g_capture_buf, family_name ? family_name : "");

            char nums[460];
            snprintf(
                nums,
                sizeof(nums),
                ",\"hasText\":%s,\"charCount\":%ld,\"glyphCount\":%ld,\"xPx\":%.2f,\"yPx\":%.2f,\"widthPx\":%.2f,\"fontSizePx\":%.2f,\"weight\":%.1f,\"widthTrait\":%.3f,\"italic\":%s,\"hasColor\":%s,\"colorHex\":\"#%02x%02x%02x\",\"colorAlpha\":%.4f,\"truncated\":%s}",
                utf8 ? "true" : "false",
                (long)run_range.length,
                (long)glyph_count,
                x_px,
                y_svg_px,
                run_width_px,
                font_size_px,
                css_weight,
                width_trait,
                is_italic ? "true" : "false",
                has_color ? "true" : "false",
                cr, cg, cb,
                ca,
                run_is_ellipsis_truncated ? "true" : "false"
            );
            stebe_buf_append_str(&g_capture_buf, nums);
            g_capture_buf.count += 1;
        }
        pthread_mutex_unlock(&g_ct_mutex);

        if (utf8) free(utf8);
        if (ps_name) free(ps_name);
        if (family_name) free(family_name);
    }

    if (full_str) CFRelease(full_str);
}

// MARK: - Interposed CoreText & CFRelease Entry Points

static void stebe_CFRelease(CFTypeRef cf) {
    if (cf != NULL && CFGetRetainCount(cf) <= 1) {
        stebe_cache_evict(cf);
    }
    CFRelease(cf);
}

static CTLineRef stebe_CTLineCreateWithAttributedString(CFAttributedStringRef attrString) {
    CTLineRef line = CTLineCreateWithAttributedString(attrString);
    if (line && attrString) {
        stebe_cache_store(line, CFAttributedStringGetString(attrString), 0);
    }
    return line;
}

static CTTypesetterRef stebe_CTTypesetterCreateWithAttributedString(CFAttributedStringRef string) {
    CTTypesetterRef ts = CTTypesetterCreateWithAttributedString(string);
    if (ts && string) {
        stebe_cache_store(ts, CFAttributedStringGetString(string), 0);
    }
    return ts;
}

static CTTypesetterRef stebe_CTTypesetterCreateWithAttributedStringAndOptions(
    CFAttributedStringRef string,
    CFDictionaryRef options
) {
    CTTypesetterRef ts = CTTypesetterCreateWithAttributedStringAndOptions(string, options);
    if (ts && string) {
        stebe_cache_store(ts, CFAttributedStringGetString(string), 0);
    }
    return ts;
}

static CTLineRef stebe_CTTypesetterCreateLine(CTTypesetterRef typesetter, CFRange stringRange) {
    CTLineRef line = CTTypesetterCreateLine(typesetter, stringRange);
    if (line && typesetter) {
        CFStringRef ts_str = stebe_cache_lookup_copy(typesetter, NULL);
        if (ts_str) {
            stebe_cache_store(line, ts_str, 0);
            CFRelease(ts_str);
        }
    }
    return line;
}

static CTLineRef stebe_CTTypesetterCreateLineWithOffset(
    CTTypesetterRef typesetter,
    CFRange stringRange,
    double offset
) {
    CTLineRef line = CTTypesetterCreateLineWithOffset(typesetter, stringRange, offset);
    if (line && typesetter) {
        CFStringRef ts_str = stebe_cache_lookup_copy(typesetter, NULL);
        if (ts_str) {
            stebe_cache_store(line, ts_str, 0);
            CFRelease(ts_str);
        }
    }
    return line;
}

static CTFramesetterRef stebe_CTFramesetterCreateWithAttributedString(CFAttributedStringRef attrString) {
    CTFramesetterRef fs = CTFramesetterCreateWithAttributedString(attrString);
    if (fs && attrString) {
        stebe_cache_store(fs, CFAttributedStringGetString(attrString), 0);
    }
    return fs;
}

static CTFrameRef stebe_CTFramesetterCreateFrame(
    CTFramesetterRef framesetter,
    CFRange stringRange,
    CGPathRef path,
    CFDictionaryRef frameAttributes
) {
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, stringRange, path, frameAttributes);
    if (frame && framesetter) {
        CFStringRef fs_str = stebe_cache_lookup_copy(framesetter, NULL);
        if (fs_str) {
            CFArrayRef lines = CTFrameGetLines(frame);
            if (lines) {
                CFIndex n = CFArrayGetCount(lines);
                for (CFIndex i = 0; i < n; i++) {
                    CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
                    if (line) stebe_cache_store(line, fs_str, 0);
                }
            }
            CFRelease(fs_str);
        }
    }
    return frame;
}

static CTLineRef stebe_CTLineCreateTruncatedLine(
    CTLineRef line,
    double width,
    CTLineTruncationType truncationType,
    CTLineRef truncationToken
) {
    CTLineRef truncated = CTLineCreateTruncatedLine(line, width, truncationType, truncationToken);
    if (truncated && line) {
        CFStringRef orig = stebe_cache_lookup_copy(line, NULL);
        if (orig) {
            stebe_cache_store(truncated, orig, 1);
            CFRelease(orig);
        }
    }
    return truncated;
}

static void stebe_CTLineDraw(CTLineRef line, CGContextRef context) {
    if (g_capture_active) {
        stebe_record_ctline_draw(line, context);
    }
    CTLineDraw(line, context);
}

// MARK: - Exported Bridge Functions (resolved via dlsym from Swift)

__attribute__((visibility("default")))
void stebe_begin_coretext_capture(double layer_height_px, double pixel_scale) {
    pthread_mutex_lock(&g_ct_mutex);
    g_capture_active = 1;
    g_capture_layer_height_px = layer_height_px;
    g_capture_pixel_scale = pixel_scale > 0.1 ? pixel_scale : 3.0;
    g_capture_buf.len = 0;
    g_capture_buf.count = 0;
    stebe_buf_append_str(&g_capture_buf, "[");
    pthread_mutex_unlock(&g_ct_mutex);
}

__attribute__((visibility("default")))
char *stebe_end_coretext_capture_json(void) {
    pthread_mutex_lock(&g_ct_mutex);
    g_capture_active = 0;
    stebe_buf_append_str(&g_capture_buf, "]");
    char *copy = g_capture_buf.data ? strdup(g_capture_buf.data) : strdup("[]");
    g_capture_buf.len = 0;
    g_capture_buf.count = 0;
    pthread_mutex_unlock(&g_ct_mutex);
    return copy;
}

__attribute__((visibility("default")))
void stebe_free_coretext_capture_json(char *ptr) {
    if (ptr) free(ptr);
}

typedef struct {
    const void *replacement;
    const void *replacee;
} stebe_dyld_interpose_entry_t;

__attribute__((used))
static const stebe_dyld_interpose_entry_t stebe_coretext_interposers[]
    __attribute__((section("__DATA,__interpose"))) = {
        { (const void *)stebe_ios_create_font_descriptor_with_text_style, (const void *)CTFontDescriptorCreateWithTextStyleAndAttributes },
        { (const void *)stebe_ios_get_text_style_size, (const void *)CTFontDescriptorGetTextStyleSize },
        { (const void *)stebe_CFRelease, (const void *)CFRelease },
        { (const void *)stebe_CTLineCreateWithAttributedString, (const void *)CTLineCreateWithAttributedString },
        { (const void *)stebe_CTTypesetterCreateWithAttributedString, (const void *)CTTypesetterCreateWithAttributedString },
        { (const void *)stebe_CTTypesetterCreateWithAttributedStringAndOptions, (const void *)CTTypesetterCreateWithAttributedStringAndOptions },
        { (const void *)stebe_CTTypesetterCreateLine, (const void *)CTTypesetterCreateLine },
        { (const void *)stebe_CTTypesetterCreateLineWithOffset, (const void *)CTTypesetterCreateLineWithOffset },
        { (const void *)stebe_CTFramesetterCreateWithAttributedString, (const void *)CTFramesetterCreateWithAttributedString },
        { (const void *)stebe_CTFramesetterCreateFrame, (const void *)CTFramesetterCreateFrame },
        { (const void *)stebe_CTLineCreateTruncatedLine, (const void *)CTLineCreateTruncatedLine },
        { (const void *)stebe_CTLineDraw, (const void *)CTLineDraw },
    };
