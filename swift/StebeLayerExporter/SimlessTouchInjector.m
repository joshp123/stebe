// SPDX-License-Identifier: Apache-2.0
// Adapted from Simless 0.8.0 (Copyright 2026 Abacus.AI, Inc.) for headless Mac Catalyst UIKit touch synthesis.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <mach/mach_time.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
extern IOHIDEventRef IOHIDEventCreateDigitizerEvent(
    CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
    CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t
);
extern IOHIDEventRef IOHIDEventCreateDigitizerFingerEventWithQuality(
    CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
    CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat,
    CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t
);
extern void IOHIDEventAppendEvent(IOHIDEventRef, IOHIDEventRef, uint32_t);
extern void IOHIDEventSetIntegerValue(IOHIDEventRef, uint32_t, int64_t);

@interface UITouch (StebeSimlessPrivate)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)count;
- (void)setIsTap:(BOOL)isTap;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)setPhase:(UITouchPhase)phase;
- (void)setGestureView:(UIView *)view;
- (void)_setLocationInWindow:(CGPoint)location resetPrevious:(BOOL)reset;
- (void)_setIsFirstTouchForView:(BOOL)first;
- (void)_setHidEvent:(IOHIDEventRef)event;
@end

@interface UIEvent (StebeSimlessPrivate)
- (void)_clearTouches;
- (void)_addTouch:(UITouch *)touch forDelayedDelivery:(BOOL)delayed;
- (void)_setHIDEvent:(IOHIDEventRef)event;
- (void)_setTimestamp:(NSTimeInterval)timestamp;
- (void)_addGestureRecognizersFromContainer:(id)container toTouch:(UITouch *)touch;
@end

@interface UIApplication (StebeSimlessPrivate)
- (UIEvent *)_touchesEvent;
@end

@interface UIView (StebeSimlessPrivate)
- (id)_hitTestWithContext:(id)context;
@end

@interface NSObject (StebeSimlessHitTestContext)
- (instancetype)initWithPoint:(CGPoint)point radius:(CGFloat)radius event:(UIEvent *)event;
- (instancetype)initWithPoint:(CGPoint)point radius:(CGFloat)radius;
+ (instancetype)contextWithPoint:(CGPoint)point radius:(CGFloat)radius;
- (void)setEvent:(UIEvent *)event;
@end

static id stebe_hit_test_context(CGPoint point, UIEvent *event) {
    Class cls = NSClassFromString(@"_UIHitTestContext");
    if (cls == nil) return nil;
    if ([cls instancesRespondToSelector:@selector(initWithPoint:radius:event:)]) {
        return [[cls alloc] initWithPoint:point radius:0 event:event];
    }
    id context = nil;
    if ([cls instancesRespondToSelector:@selector(initWithPoint:radius:)]) {
        context = [[cls alloc] initWithPoint:point radius:0];
    } else if ([cls respondsToSelector:@selector(contextWithPoint:radius:)]) {
        context = [cls contextWithPoint:point radius:0];
    }
    if ([context respondsToSelector:@selector(setEvent:)]) {
        [context setEvent:event];
    }
    return context;
}

static IOHIDEventRef stebe_create_hid_event(CGPoint p, UITouchPhase phase) {
    uint64_t t = mach_absolute_time();
    BOOL touching = phase != UITouchPhaseEnded && phase != UITouchPhaseCancelled;
    uint32_t mask = (phase == UITouchPhaseMoved) ? 4 : (1 | 2);
    IOHIDEventRef hand = IOHIDEventCreateDigitizerEvent(
        kCFAllocatorDefault, t, 3, 0, 0, mask, 0,
        0, 0, 0, 0, 0, 0, touching, 0
    );
    IOHIDEventSetIntegerValue(hand, (11 << 16) | 25, 1);
    IOHIDEventRef finger = IOHIDEventCreateDigitizerFingerEventWithQuality(
        kCFAllocatorDefault, t, 1, 2, mask,
        p.x, p.y, 0, 0, 0, 5, 5, 1, 1, 1,
        touching, touching, 0
    );
    IOHIDEventAppendEvent(hand, finger, 0);
    CFRelease(finger);
    return hand;
}

static UITouch *g_active_touch = nil;
static NSTimeInterval g_last_touch_timestamp = 0;

static BOOL stebe_inject_uikit_touch_unguarded(UIWindow *window, CGPoint point, int phase) {
    UIApplication *app = UIApplication.sharedApplication;
    if (![app respondsToSelector:@selector(_touchesEvent)]) return NO;
    UITouchPhase touchPhase = (UITouchPhase)phase;

    if (touchPhase == UITouchPhaseBegan || g_active_touch == nil) {
        g_active_touch = [[UITouch alloc] init];
        UIView *view = [window hitTest:point withEvent:nil] ?: window;
        [g_active_touch setWindow:window];
        [g_active_touch setView:view];
        if ([g_active_touch respondsToSelector:@selector(setGestureView:)]) {
            [g_active_touch setGestureView:view];
        }
        [g_active_touch setTapCount:1];
        [g_active_touch _setLocationInWindow:point resetPrevious:YES];
        if ([g_active_touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) {
            [g_active_touch _setIsFirstTouchForView:YES];
        }
        if ([g_active_touch respondsToSelector:@selector(setIsTap:)]) {
            [g_active_touch setIsTap:YES];
        }
    } else {
        [g_active_touch _setLocationInWindow:point resetPrevious:NO];
        if (touchPhase == UITouchPhaseMoved && [g_active_touch respondsToSelector:@selector(setIsTap:)]) {
            [g_active_touch setIsTap:NO];
        }
    }

    [g_active_touch setPhase:touchPhase];
    NSTimeInterval now = MAX(NSProcessInfo.processInfo.systemUptime, g_last_touch_timestamp + 0.0005);
    g_last_touch_timestamp = now;
    [g_active_touch setTimestamp:now];

    IOHIDEventRef hid = stebe_create_hid_event(point, touchPhase);
    if ([g_active_touch respondsToSelector:@selector(_setHidEvent:)]) {
        [g_active_touch _setHidEvent:hid];
    }

    UIEvent *event = [app _touchesEvent];
    [event _clearTouches];
    if ([event respondsToSelector:@selector(_setTimestamp:)]) {
        [event _setTimestamp:now];
    }
    if ([event respondsToSelector:@selector(_setHIDEvent:)]) {
        [event _setHIDEvent:hid];
    }
    [event _addTouch:g_active_touch forDelayedDelivery:NO];

    if (touchPhase == UITouchPhaseBegan &&
        [window respondsToSelector:@selector(_hitTestWithContext:)] &&
        [event respondsToSelector:@selector(_addGestureRecognizersFromContainer:toTouch:)])
    {
        for (UIView *v = g_active_touch.view; v != nil; v = v.superview) {
            if (![v respondsToSelector:@selector(_hitTestWithContext:)]) continue;
            id context = stebe_hit_test_context([v convertPoint:point fromView:window], event);
            if (context == nil) break;
            id target = [v _hitTestWithContext:context];
            if (target == nil) {
                if (v == window) break;
                continue;
            }
            if (![target isKindOfClass:UIView.class]) {
                [event _addGestureRecognizersFromContainer:target toTouch:g_active_touch];
            }
            break;
        }
    }

    [app sendEvent:event];
    CFRelease(hid);
    if (touchPhase == UITouchPhaseEnded || touchPhase == UITouchPhaseCancelled) {
        g_active_touch = nil;
    }
    return YES;
}

BOOL stebe_inject_uikit_touch(UIWindow *window, CGPoint point, int phase) {
    @try {
        return stebe_inject_uikit_touch_unguarded(window, point, phase);
    } @catch (NSException *exception) {
        g_active_touch = nil;
        return NO;
    }
}

// MARK: - Compile-Time SwiftSyntax View, Branch & Closure Probe Registry

typedef struct {
    char *call_site_id;
    char *kind;
    char *label;
    void *retained_box;
    void (*invoke_fn)(void *);
    void (*release_fn)(void *);
} stebe_registered_action_t;

static NSMutableOrderedSet<NSString *> *g_active_views = nil;
static NSMutableOrderedSet<NSString *> *g_active_branches = nil;
static NSMutableSet<NSString *> *g_all_executed_branches = nil;
static char *g_last_tapped_button_site = NULL;
static stebe_registered_action_t *g_registered_actions = NULL;
static int g_registered_action_count = 0;
static int g_registered_action_cap = 0;

void stebe_clear_frame_probes(void) {
    if (g_active_views != nil) {
        [g_active_views removeAllObjects];
    }
    if (g_active_branches != nil) {
        [g_active_branches removeAllObjects];
    }
    if (g_last_tapped_button_site != NULL) {
        free(g_last_tapped_button_site);
        g_last_tapped_button_site = NULL;
    }
    for (int i = 0; i < g_registered_action_count; i++) {
        free(g_registered_actions[i].call_site_id);
        free(g_registered_actions[i].kind);
        free(g_registered_actions[i].label);
        if (g_registered_actions[i].release_fn && g_registered_actions[i].retained_box) {
            g_registered_actions[i].release_fn(g_registered_actions[i].retained_box);
        }
    }
    g_registered_action_count = 0;
}

void stebe_trace_button_tap(const char *call_site_id) {
    if (!call_site_id || !call_site_id[0]) return;
    if (g_last_tapped_button_site != NULL) {
        free(g_last_tapped_button_site);
    }
    g_last_tapped_button_site = strdup(call_site_id);
}

char *stebe_copy_last_tapped_button_site(void) {
    return strdup(g_last_tapped_button_site ? g_last_tapped_button_site : "");
}

void stebe_trace_view(const char *view_name) {
    if (!view_name || !view_name[0]) return;
    if (g_active_views == nil) {
        g_active_views = [[NSMutableOrderedSet alloc] init];
    }
    NSString *s = [NSString stringWithUTF8String:view_name];
    if (s) [g_active_views addObject:s];
}

void stebe_trace_branch(const char *branch_id) {
    if (!branch_id || !branch_id[0]) return;
    if (g_active_branches == nil) {
        g_active_branches = [[NSMutableOrderedSet alloc] init];
    }
    if (g_all_executed_branches == nil) {
        g_all_executed_branches = [[NSMutableSet alloc] init];
    }
    NSString *s = [NSString stringWithUTF8String:branch_id];
    if (s) {
        [g_active_branches addObject:s];
        [g_all_executed_branches addObject:s];
    }
}

void stebe_register_action_box(
    const char *call_site_id,
    const char *kind,
    const char *label,
    void *retained_box_ptr,
    void (*invoke_fn)(void *),
    void (*release_fn)(void *)
) {
    if (!call_site_id || !retained_box_ptr || !invoke_fn) return;
    if (g_registered_action_count >= g_registered_action_cap) {
        int next_cap = g_registered_action_cap == 0 ? 64 : g_registered_action_cap * 2;
        stebe_registered_action_t *next = realloc(g_registered_actions, sizeof(stebe_registered_action_t) * (size_t)next_cap);
        if (!next) {
            if (release_fn) release_fn(retained_box_ptr);
            return;
        }
        g_registered_actions = next;
        g_registered_action_cap = next_cap;
    }
    stebe_registered_action_t *slot = &g_registered_actions[g_registered_action_count++];
    slot->call_site_id = strdup(call_site_id);
    slot->kind = strdup(kind ? kind : "button");
    slot->label = strdup(label ? label : "");
    slot->retained_box = retained_box_ptr;
    slot->invoke_fn = invoke_fn;
    slot->release_fn = release_fn;
}

static char *stebe_nsarray_to_json_cstring(NSArray *arr) {
    if (!arr || arr.count == 0) return strdup("[]");
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
    if (!data) return strdup("[]");
    char *out = malloc(data.length + 1);
    if (!out) return strdup("[]");
    memcpy(out, data.bytes, data.length);
    out[data.length] = '\0';
    return out;
}

char *stebe_copy_active_views_json(void) {
    return stebe_nsarray_to_json_cstring(g_active_views ? g_active_views.array : @[]);
}

char *stebe_copy_active_branches_json(void) {
    return stebe_nsarray_to_json_cstring(g_active_branches ? g_active_branches.array : @[]);
}

char *stebe_copy_all_executed_branches_json(void) {
    return stebe_nsarray_to_json_cstring(g_all_executed_branches ? g_all_executed_branches.allObjects : @[]);
}

char *stebe_copy_registered_actions_json(void) {
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:(NSUInteger)g_registered_action_count];
    for (int i = 0; i < g_registered_action_count; i++) {
        [items addObject:@{
            @"index": @(i),
            @"callSiteId": [NSString stringWithUTF8String:g_registered_actions[i].call_site_id ?: ""],
            @"kind": [NSString stringWithUTF8String:g_registered_actions[i].kind ?: "button"],
            @"label": [NSString stringWithUTF8String:g_registered_actions[i].label ?: ""]
        }];
    }
    return stebe_nsarray_to_json_cstring(items);
}

BOOL stebe_invoke_registered_action(int index) {
    if (index < 0 || index >= g_registered_action_count) return NO;
    stebe_registered_action_t *slot = &g_registered_actions[index];
    if (!slot->invoke_fn || !slot->retained_box) return NO;
    slot->invoke_fn(slot->retained_box);
    return YES;
}

void stebe_free_probe_json(char *ptr) {
    if (ptr) free(ptr);
}
