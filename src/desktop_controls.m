// Local desktop controls. Window/Space mutations always go through yabai IPC.
// Multitouch byte offsets were independently checked against the working
// OmniWM fork's MultitouchGestureFrame.swift (GPL-2.0-only).
#import <dlfcn.h>
#include "desktop_gesture.h"

extern char g_socket_file[MAXLEN];

static dispatch_queue_t dc_queue;
static BOOL dc_enabled, dc_dragging;
static dispatch_source_t dc_termination;
static void dc_multitouch_stop(void);
static void dc_move_cancel(void);
static NSStatusItem *dc_status;
static CFMachPortRef dc_key_tap;
static BOOL dc_caps, dc_caps_scroll_sent, dc_consumed[128];
static _Atomic uint64_t dc_space_gen;
static _Atomic bool dc_option_held;
static _Atomic bool dc_mt_forwarded[32];
static void dc_open_overview(void);

static int dc_request_status(NSArray *args, id *json_out)
{
    if (json_out) *json_out = nil;
#ifdef TESTS
    return test_desktop_request_status(args, json_out);
#else
    if (!args || !args.count || !g_socket_file[0]) return 1;

    int arg_count = (int)args.count;
    const char *utf8_args[arg_count];
    int arg_lens[arg_count];
    int message_length = 1;

    for (int i = 0; i < arg_count; ++i) {
        id obj = args[i];
        const char *s = [obj isKindOfClass:[NSString class]] ? [(NSString *)obj UTF8String]
                                                             : [[obj description] UTF8String];
        if (!s) s = "";
        utf8_args[i] = s;
        arg_lens[i] = (int)strlen(s);
        message_length += arg_lens[i] + 1;
    }

    char *message = malloc(sizeof(int) + (size_t)message_length);
    if (!message) return 1;

    memcpy(message, &message_length, sizeof(int));
    char *cursor = message + sizeof(int);
    for (int i = 0; i < arg_count; ++i) {
        memcpy(cursor, utf8_args[i], (size_t)arg_lens[i]);
        cursor += arg_lens[i];
        *cursor++ = '\0';
    }
    *cursor = '\0';

    int sockfd = -1;
    if (!socket_open(&sockfd)) {
        free(message);
        return 1;
    }

    struct timeval rcv_tv = { .tv_sec = 3, .tv_usec = 0 };
    struct timeval snd_tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(sockfd, SOL_SOCKET, SO_RCVTIMEO, &rcv_tv, sizeof(rcv_tv));
    setsockopt(sockfd, SOL_SOCKET, SO_SNDTIMEO, &snd_tv, sizeof(snd_tv));

    if (!socket_connect(sockfd, g_socket_file)) {
        socket_close(sockfd);
        free(message);
        return 1;
    }

    size_t total_send = sizeof(int) + (size_t)message_length;
    size_t sent = 0;
    bool send_ok = true;
    while (sent < total_send) {
        ssize_t n = send(sockfd, message + sent, total_send - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            send_ok = false;
            break;
        }
        if (n == 0) {
            send_ok = false;
            break;
        }
        sent += (size_t)n;
    }
    free(message);

    if (!send_ok) {
        socket_close(sockfd);
        return 1;
    }

    shutdown(sockfd, SHUT_WR);

    NSMutableData *data = [[NSMutableData alloc] init];
    char buf[4096];
    bool read_ok = true;
    for (;;) {
        ssize_t n = read(sockfd, buf, sizeof(buf));
        if (n > 0) {
            [data appendBytes:buf length:(NSUInteger)n];
        } else if (n == 0) {
            break;
        } else {
            if (errno == EINTR) continue;
            read_ok = false;
            break;
        }
    }
    socket_close(sockfd);

    int status = 1;
    if (read_ok) {
        if (data.length > 0 && ((const uint8_t *)data.bytes)[0] == (uint8_t)FAILURE_MESSAGE[0]) {
            status = 1;
        } else {
            status = 0;
            if (json_out && data.length > 0) {
                *json_out = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            }
        }
    }
    [data release];
    return status;
#endif
}

static id dc_request(NSArray *args)
{
    id result = nil;
    return dc_request_status(args, &result) == 0 ? result : nil;
}

static void dc_command(NSArray *args)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool { dc_request(args); } });
}

static CGPoint dc_cursor_point(void)
{
    CGEventRef event = CGEventCreate(NULL);
    CGPoint point = CGEventGetLocation(event); CFRelease(event);
    return point;
}

static NSNumber *dc_cursor_display_at(CGPoint point)
{
    // yabai indices are stable only within a queried snapshot, unlike CG IDs.
    NSArray *displays = dc_request(@[@"query", @"--displays"]);
    for (NSDictionary *display in displays) {
        NSDictionary *f = display[@"frame"];
        if (CGRectContainsPoint(CGRectMake([f[@"x"] doubleValue], [f[@"y"] doubleValue],
                                          [f[@"w"] doubleValue], [f[@"h"] doubleValue]), point)) return display[@"index"];
    }
    return nil;
}

static NSArray *dc_local_spaces(NSArray *spaces, NSNumber *display)
{
    NSMutableArray *local = [NSMutableArray array];
    for (NSDictionary *space in spaces)
        if ([space[@"display"] isEqual:display] && ![space[@"is-native-fullscreen"] boolValue]) [local addObject:space];
    [local sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"index"] compare:b[@"index"]]; }];
    return local;
}

static NSArray *dc_regular_spaces(NSArray *spaces)
{
    NSMutableArray *regular = [NSMutableArray array];
    for (NSDictionary *space in spaces)
        if (![space[@"is-native-fullscreen"] boolValue]) [regular addObject:space];
    [regular sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"index"] compare:b[@"index"]]; }];
    return regular;
}

static void dc_space_step(BOOL backward)
{
    CGPoint point = dc_cursor_point();
    uint64_t gen = atomic_fetch_add_explicit(&dc_space_gen, 1, memory_order_relaxed) + 1;
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        if (gen != atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) return;
        NSNumber *display = dc_cursor_display_at(point);
        NSArray *local = dc_local_spaces(dc_request(@[@"query", @"--spaces"]), display);
        if (gen != atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) return;
        NSInteger active = -1;
        for (NSInteger i = 0; i < (NSInteger)local.count; ++i)
            if ([local[i][@"is-visible"] boolValue]) active = i;
        if (active < 0 || local.count < 2) return;
        NSInteger target = (active + (backward ? -1 : 1) + local.count) % local.count;
        dc_request(@[@"space", @"--focus", [local[target][@"index"] stringValue]]);
    } });
}

static void dc_space_recent(void)
{
    uint64_t gen = atomic_fetch_add_explicit(&dc_space_gen, 1, memory_order_relaxed) + 1;
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        if (gen != atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) return;
        dc_request(@[@"space", @"--focus", @"recent"]);
    } });
}

static void dc_space_number(NSInteger number, BOOL move, BOOL send, BOOL global)
{
    CGPoint point = dc_cursor_point();
    uint64_t gen = atomic_fetch_add_explicit(&dc_space_gen, 1, memory_order_relaxed) + 1;
    bool pure_focus = !move && !send;
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        if (pure_focus && gen != atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) return;
        NSArray *spaces = dc_request(@[@"query", @"--spaces"]);
        NSArray *targets = global ? dc_regular_spaces(spaces)
                                  : dc_local_spaces(spaces, dc_cursor_display_at(point));
        if (pure_focus && gen != atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) return;
        if (number < 1 || number > (NSInteger)targets.count) return;
        // Caps+1..9 keep local slots; Caps+Option+1..9 jump globally.
        NSDictionary *target = targets[number - 1];
        NSString *index = [target[@"index"] stringValue];
        if (move) {
            dc_request(@[@"window", @"--space", index]);
#ifndef TESTS
            if (!send) usleep(35000);
#endif
        }
        if (!send) {
            if (move || gen == atomic_load_explicit(&dc_space_gen, memory_order_relaxed)) {
                dc_request(@[@"space", @"--focus", index]);
            }
        }
    } });
}

static void dc_display_cycle(BOOL backward)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSArray *displays = [dc_request(@[@"query", @"--displays"])
            sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [a[@"index"] compare:b[@"index"]];
            }];
        if (displays.count < 2) return;
        for (NSUInteger i = 0; i < displays.count; ++i) {
            if (![displays[i][@"has-focus"] boolValue]) continue;
            NSUInteger next = (i + (backward ? displays.count - 1 : 1)) % displays.count;
            dc_request(@[@"display", @"--focus", [displays[next][@"index"] stringValue]]);
            return;
        }
    } });
}

static void dc_resize_selected(BOOL grow)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSDictionary *window = dc_request(@[@"query", @"--windows", @"--window"]);
        NSString *wid = [window[@"id"] stringValue], *child = window[@"split-child"];
        BOOL first = [child isEqual:@"first_child"], second = [child isEqual:@"second_child"];
        NSString *split = window[@"split-type"];
        if (!wid || (!first && !second) ||
            (![split isEqual:@"vertical"] && ![split isEqual:@"horizontal"])) return;
        // yabai ratios describe the first branch. Grow must also work when
        // the selected window is in the second branch of its parent split.
        dc_request(@[@"window", wid, @"--ratio", grow == first ? @"rel:0.05" : @"rel:-0.05"]);
    } });
}

static NSDictionary *dc_action_from_data(NSData *data, NSString *name)
{
    if (!data || !name) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *action = ((NSDictionary *)parsed)[name];
    return [action isKindOfClass:[NSDictionary class]] ? action : nil;
}

static void dc_launch_action(NSString *name)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".config/yabai-os-settings/actions.json"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        NSDictionary *action = dc_action_from_data(data, name);
        if (!action || ![action[@"executable"] isKindOfClass:[NSString class]]) return;
        NSTask *task = [[NSTask alloc] init]; task.launchPath = action[@"executable"];
        task.arguments = [action[@"arguments"] isKindOfClass:[NSArray class]] ? action[@"arguments"] : @[];
        task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        task.standardError = [NSFileHandle fileHandleWithNullDevice];
        @try { [task launch]; } @catch (NSException *exception) { (void)exception; }
        [task release];
    } });
}

// Mission Control owns the overview, wallpapers, snapshots and animation.
// Ordinary overview gestures are configured in macOS; we never intercept them.
static void dc_open_overview(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        NSURL *url=[NSURL fileURLWithPath:@"/System/Applications/Mission Control.app"];
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url
            configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    });
}

static void dc_restore_caps(void)
{
    NSString *helper=[NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/yabai-desktop"];
    if(![[NSFileManager defaultManager] isExecutableFileAtPath:helper])return;
    NSTask *task=[[NSTask alloc] init];task.launchPath=helper;task.arguments=@[@"restore-caps"];
    task.standardOutput=[NSFileHandle fileHandleWithNullDevice];
    task.standardError=[NSFileHandle fileHandleWithNullDevice];
    @try { [task launch];[task waitUntilExit]; } @catch(NSException *exception) {(void)exception;}
    [task release];
}

@interface YabaiDesktopControls : NSObject
- (void)toggleOverview:(id)sender;
- (void)refreshDock:(id)sender;
- (void)quitDesktop:(id)sender;
@end
static YabaiDesktopControls *dc_target;
@implementation YabaiDesktopControls
- (void)toggleOverview:(id)sender {(void)sender;dc_open_overview();}
- (void)refreshDock:(id)sender {
    (void)sender;
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSTask *task = [[NSTask alloc] init];
        task.launchPath = @"/usr/bin/killall";
        task.arguments = @[@"Dock"];
        task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        task.standardError = [NSFileHandle fileHandleWithNullDevice];
        @try { [task launch]; [task waitUntilExit]; } @catch (NSException *exception) { (void)exception; }
        [task release];
    } });
}
- (void)quitDesktop:(id)sender {
    (void)sender;dc_move_cancel();dc_multitouch_stop();dc_restore_caps();[NSApp terminate:nil];
}
@end

static BOOL dc_key_action(CGKeyCode key, CGEventFlags flags)
{
    BOOL shift=flags&kCGEventFlagMaskShift,option=flags&kCGEventFlagMaskAlternate,control=flags&kCGEventFlagMaskControl;
    static const CGKeyCode digits[]={18,19,20,21,23,22,26,28,25};
    for(int i=0;i<9;i++) if(key==digits[i]) { dc_space_number(i+1,shift,shift&&option,!shift&&option);return YES; }
    if(key==50 && !(flags & (kCGEventFlagMaskShift | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl | kCGEventFlagMaskCommand))) { dc_space_recent();return YES; }
    if(key==48) { if(option)dc_display_cycle(shift);else dc_space_step(shift);return YES; }
    if(key==31 && control) { dc_open_overview();return YES; }
    if(key==31) { dc_command(@[@"window",@"--toggle",@"float"]);return YES; }
    if(key==38) { dc_command(@[@"window",@"--toggle",@"split"]);return YES; }
    if(key==24||key==27) { dc_resize_selected(key==24);return YES; }
    if(key==36) { dc_launch_action(shift?@"browser":@"terminal");return YES; }
    if(key==3 && shift) { dc_launch_action(@"finder");return YES; }
    if(key==46 && shift) { dc_launch_action(@"music");return YES; }
    if(key==5 && shift) { dc_launch_action(@"messenger");return YES; }
    if(key==5) {
        if(option) {
            dispatch_async(dc_queue, ^{ @autoreleasepool {
                NSDictionary *window=dc_request(@[@"query",@"--windows",@"--window"]);
                NSString *wid=[window[@"id"] stringValue];
                if(!wid || [window[@"stack-index"] integerValue]<=0)return;
                dc_request(@[@"window",wid,@"--toggle",@"float"]);
                dc_request(@[@"window",wid,@"--toggle",@"float"]);
            } });
        }
        else dc_command(@[@"window",@"--stack",@"next"]);
        return YES;
    }
    if(key==15) { dc_command(@[@"space",@"--rotate",@"90"]);return YES; }
    if(key==37 && shift) { dc_launch_action(@"lock");return YES; }
    if(key==17 && shift) { dc_launch_action(@"theme-next");return YES; }
    if(key==11 && control) { dc_launch_action(@"wallpaper-next");return YES; }
    if(key==40) { dc_launch_action(@"cheatsheet");return YES; }
    if(key==3) { dc_command(@[@"window",@"--toggle",@"zoom-fullscreen"]);return YES; }
    if(key==13) { dc_command(@[@"window",@"--close"]);return YES; }
    if(key==49) { dc_command(@[@"window",@"--toggle",@"float"]);return YES; }
    if(key==11) { dc_command(@[@"space",@"--balance"]);return YES; }
    if(key==33||key==30) { dc_command(@[@"window",@"--focus",key==33?@"stack.prev":@"stack.next"]);return YES; }
    if(key==123||key==124||key==125||key==126) {
        NSString *direction=key==123?@"west":key==124?@"east":key==125?@"south":@"north";
        if(shift&&(control||option)) { dc_command(@[@"window",@"--display",direction]);dc_command(@[@"display",@"--focus",direction]); }
        else if(shift) {
            dispatch_async(dc_queue, ^{ @autoreleasepool {
                if(dc_request_status(@[@"window",@"--swap",direction],NULL)!=0) {
                    if(dc_request_status(@[@"window",@"--display",direction],NULL)==0) {
                        dc_request_status(@[@"display",@"--focus",direction],NULL);
                    }
                }
            } });
        }
        else if(control) { dc_command(@[@"display",@"--focus",direction]); }
        else if(!option && !(flags & kCGEventFlagMaskCommand)) {
            dispatch_async(dc_queue, ^{ @autoreleasepool {
                if(dc_request_status(@[@"window",@"--focus",direction],NULL)!=0) {
                    dc_request_status(@[@"display",@"--focus",direction],NULL);
                }
            } });
        }
        else { dc_command(@[@"window",@"--focus",direction]); }
        return YES;
    }
    return NO;
}


// Modifier-only language chord. Other keys/modifiers cancel until fully released.
static BOOL dc_language_armed, dc_language_blocked;
static void dc_language_next(void)
{
    NSDictionary *filter = @{
        (NSString *)kTISPropertyInputSourceCategory: (NSString *)kTISCategoryKeyboardInputSource,
        (NSString *)kTISPropertyInputSourceIsEnabled: @YES,
        (NSString *)kTISPropertyInputSourceIsSelectCapable: @YES
    };
    CFArrayRef sources = TISCreateInputSourceList((CFDictionaryRef)filter, false);
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    if (sources && current) {
        CFIndex count = CFArrayGetCount(sources);
        for (CFIndex i = 0; i < count; ++i) {
            if (CFEqual(current, CFArrayGetValueAtIndex(sources, i))) {
                if (count > 1) TISSelectInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(sources, (i+1)%count));
                break;
            }
        }
    }
    if (current) CFRelease(current);
    if (sources) CFRelease(sources);
}

static void dc_language_event(CGEventType type, CGEventFlags flags)
{
    const CGEventFlags chord = kCGEventFlagMaskShift | kCGEventFlagMaskCommand;
    const CGEventFlags relevant = chord | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskSecondaryFn;
    CGEventFlags mods = flags & relevant;
    if (type != kCGEventFlagsChanged) {
        if (mods || dc_language_armed) { dc_language_armed = NO; dc_language_blocked = YES; }
        return;
    }
    if (dc_caps || (mods & ~chord)) { dc_language_armed = NO; dc_language_blocked = YES; }
    if (!dc_language_blocked && mods == chord) dc_language_armed = YES;
    if (dc_language_armed && mods != chord) {
        dc_language_armed = NO; dc_language_blocked = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ dc_language_next(); });
    }
    if (!mods) dc_language_blocked = NO;
}

static CGEventRef dc_keyboard(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context)
{
    (void)proxy;(void)context;
    if(type==kCGEventTapDisabledByTimeout||type==kCGEventTapDisabledByUserInput) {
        dc_language_armed=NO;dc_language_blocked=YES;dc_caps=NO;dc_caps_scroll_sent=NO;
        atomic_store_explicit(&dc_option_held, false, memory_order_relaxed);
        memset(dc_consumed,0,sizeof(dc_consumed)); CGEventTapEnable(dc_key_tap,true);return event;
    }
    if(CGEventGetIntegerValueField(event,kCGEventSourceUserData)==0x59414241) return event;
    CGEventFlags flags = CGEventGetFlags(event);
    if(type==kCGEventFlagsChanged||type==kCGEventKeyDown||type==kCGEventKeyUp) {
        atomic_store_explicit(&dc_option_held, (flags & kCGEventFlagMaskAlternate) != 0, memory_order_relaxed);
    }
    dc_language_event(type, flags);
    if(type==kCGEventFlagsChanged) return event;
    if(type==kCGEventScrollWheel) {
        double delta=CGEventGetDoubleValueField(event,kCGScrollWheelEventPointDeltaAxis1);
        if(delta==0)delta=CGEventGetIntegerValueField(event,kCGScrollWheelEventDeltaAxis1);
        if(dc_caps && delta<0) {
            if(!dc_caps_scroll_sent){dc_caps_scroll_sent=YES;dc_open_overview();}
            return NULL;
        }
        return event;
    }
    if(type!=kCGEventKeyDown && type!=kCGEventKeyUp) return event;
    CGKeyCode key=(CGKeyCode)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
    if(key==79) { // Caps is remapped to F18 by the owned profile, preserving physical modifiers.
        if(type==kCGEventKeyDown) {
            if(!dc_caps) {dc_caps=YES;dc_caps_scroll_sent=NO;}
        } else if(type==kCGEventKeyUp) {
            dc_caps=NO;
        }
        return NULL;
    }
    if(type==kCGEventKeyUp&&key<128&&dc_consumed[key]) {dc_consumed[key]=NO;return NULL;}
    if(type==kCGEventKeyDown&&dc_caps) {
        if(CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat)!=0) {
            bool unmodified = !(flags & (kCGEventFlagMaskShift | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand));
            bool repeatable = (key == 24 || key == 27 || key == 33 || key == 30 ||
                               ((key >= 123 && key <= 126) && unmodified));
            if(!repeatable) return (key < 128 && dc_consumed[key]) ? NULL : event;
        }
        if(dc_key_action(key,flags)) {if(key<128)dc_consumed[key]=YES;return NULL;}
    }
    return event;
}

typedef int (*dc_mt_callback)(void *,void *,int,double,int,void *);
static CFArrayRef dc_mt_devices;
static void *dc_mt_lib;
static int (*dc_mt_stop)(void *),(*dc_mt_start)(void *,int);
static int (*dc_mt_unregister)(void *,dc_mt_callback),(*dc_mt_register)(void *,dc_mt_callback,void *);
static struct desktop_gesture_state dc_gesture[32];
static CGPoint dc_move_origin;
static float dc_move_x,dc_move_y;
static NSUInteger dc_move_slot;

static void dc_move_event(CGEventType type, CGPoint point)
{
    CGEventRef event=CGEventCreateMouseEvent(NULL,type,point,kCGMouseButtonLeft);
    CGEventSetFlags(event,kCGEventFlagMaskAlternate);CGEventSetIntegerValueField(event,kCGEventSourceUserData,0x59414241);
    CGEventPost(kCGHIDEventTap,event);CFRelease(event);
}

static bool dc_mt_should_forward(NSUInteger slot, int touching)
{
    if (slot >= 32) return false;
    bool was_forwarded = atomic_load_explicit(&dc_mt_forwarded[slot], memory_order_acquire);
    bool should_start = (!was_forwarded && touching == 3 && atomic_load_explicit(&dc_option_held, memory_order_relaxed));
    if (!was_forwarded && !should_start) return false;

    if (touching == 0) {
        atomic_store_explicit(&dc_mt_forwarded[slot], false, memory_order_release);
    } else {
        atomic_store_explicit(&dc_mt_forwarded[slot], true, memory_order_release);
    }
    return true;
}

static int dc_mt_frame(void *device,void *fingers,int count,double timestamp,int frame,void *context)
{
    (void)device;(void)timestamp;(void)frame;
    float x=0,y=0;int touching=0;
    if(count<0||count>16) return 0;
    for(int i=0;fingers&&i<count;i++) {
        char *p=(char *)fingers+i*96;int state;float px,py;
        memcpy(&state,p+20,4);memcpy(&px,p+32,4);memcpy(&py,p+36,4);
        if(state==4&&isfinite(px)&&isfinite(py)) {x+=px;y+=py;++touching;}
    }
    if(touching) {x/=touching;y/=touching;}
    NSUInteger slot=(NSUInteger)context;
    if(!dc_mt_should_forward(slot, touching)) return 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL option=CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)&kCGEventFlagMaskAlternate;
        enum desktop_gesture_action action=desktop_gesture_update(&dc_gesture[slot],touching,option,x,y);
        if(action==DESKTOP_GESTURE_MOVE_BEGIN&&!dc_dragging) {
            CGEventRef event=CGEventCreate(NULL);dc_move_origin=CGEventGetLocation(event);CFRelease(event);
            dc_move_x=x;dc_move_y=y;dc_move_slot=slot;dc_dragging=YES;
            dc_move_event(kCGEventLeftMouseDown,dc_move_origin);
        } else if(action==DESKTOP_GESTURE_MOVE&&dc_dragging&&slot==dc_move_slot) {
            CGPoint point={dc_move_origin.x+(x-dc_move_x)*1800,dc_move_origin.y-(y-dc_move_y)*1100};
            CGWarpMouseCursorPosition(point);dc_move_event(kCGEventLeftMouseDragged,point);
        } else if(action==DESKTOP_GESTURE_MOVE_END&&dc_dragging&&slot==dc_move_slot) {
            CGEventRef event=CGEventCreate(NULL);CGPoint point=CGEventGetLocation(event);CFRelease(event);
            dc_move_event(kCGEventLeftMouseUp,point);dc_dragging=NO;
        }
    });
    return 0;
}

static void dc_move_cancel(void)
{
    if(dc_dragging) {
        CGEventRef event=CGEventCreate(NULL);CGPoint point=CGEventGetLocation(event);CFRelease(event);
        dc_move_event(kCGEventLeftMouseUp,point);dc_dragging=NO;
    }
    atomic_store_explicit(&dc_option_held, false, memory_order_relaxed);
    for(int i=0;i<32;i++) atomic_store_explicit(&dc_mt_forwarded[i], false, memory_order_release);
    memset(dc_gesture,0,sizeof(dc_gesture));dc_caps=NO;dc_caps_scroll_sent=NO;
}

static void dc_multitouch_stop(void)
{
    if(dc_mt_devices) {
        for(CFIndex i=0;i<MIN(CFArrayGetCount(dc_mt_devices),32);i++) {
            void *device=(void *)CFArrayGetValueAtIndex(dc_mt_devices,i);
            dc_mt_stop(device);dc_mt_unregister(device,dc_mt_frame);
        }
        CFRelease(dc_mt_devices);dc_mt_devices=NULL;
    }
}

static void dc_multitouch_begin(void)
{
    dc_multitouch_stop();
    if(!dc_mt_lib)dc_mt_lib=dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",RTLD_LAZY);
    if(!dc_mt_lib)return;
    CFArrayRef (*create)(void)=dlsym(dc_mt_lib,"MTDeviceCreateList");
    dc_mt_start=dlsym(dc_mt_lib,"MTDeviceStart");dc_mt_stop=dlsym(dc_mt_lib,"MTDeviceStop");
    dc_mt_register=dlsym(dc_mt_lib,"MTRegisterContactFrameCallbackWithRefcon");dc_mt_unregister=dlsym(dc_mt_lib,"MTUnregisterContactFrameCallback");
    if(!create||!dc_mt_start||!dc_mt_stop||!dc_mt_register||!dc_mt_unregister)return;
    dc_mt_devices=create();
    for(CFIndex i=0;dc_mt_devices&&i<MIN(CFArrayGetCount(dc_mt_devices),32);i++) {
        void *device=(void *)CFArrayGetValueAtIndex(dc_mt_devices,i);
        dc_mt_register(device,dc_mt_frame,(void *)(uintptr_t)i);dc_mt_start(device,0);
    }
}

static void desktop_controls_begin(void)
{
    const char *enabled=getenv("YABAI_DESKTOP_CONTROLS");if(!enabled||strcmp(enabled,"1"))return;
    dc_queue=dispatch_queue_create("yabai.desktop-controls",DISPATCH_QUEUE_SERIAL);
    dc_target=[[YabaiDesktopControls alloc] init];
    dc_key_tap=CGEventTapCreate(kCGHIDEventTap,kCGHeadInsertEventTap,kCGEventTapOptionDefault,
                             CGEventMaskBit(kCGEventFlagsChanged)|CGEventMaskBit(kCGEventKeyDown)|CGEventMaskBit(kCGEventKeyUp)|CGEventMaskBit(kCGEventScrollWheel)|CGEventMaskBit(kCGEventLeftMouseDown)|CGEventMaskBit(kCGEventRightMouseDown)|CGEventMaskBit(kCGEventOtherMouseDown),dc_keyboard,NULL);
    if(!dc_key_tap) {fprintf(stderr,"yabai: Caps controls event tap unavailable\n");return;}
    CFRunLoopSourceRef source=CFMachPortCreateRunLoopSource(NULL,dc_key_tap,0);
    CFRunLoopAddSource(CFRunLoopGetMain(),source,kCFRunLoopCommonModes);CFRelease(source);
    dc_enabled=YES;dc_multitouch_begin();
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;dc_move_cancel();dc_multitouch_begin();
    }];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;dc_move_cancel();dc_multitouch_stop();
    }];
    signal(SIGTERM,SIG_IGN);
    dc_termination=dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,SIGTERM,0,dispatch_get_main_queue());
    dispatch_source_set_event_handler(dc_termination, ^{[dc_target quitDesktop:nil];});
    dispatch_resume(dc_termination);
    dc_status=[[[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength] retain];
    dc_status.button.title=@"▦";dc_status.button.toolTip=@"yabai — управление окнами";
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"yabai"] autorelease];
    NSMenuItem *overview=[[[NSMenuItem alloc] initWithTitle:@"Обзор столов" action:@selector(toggleOverview:) keyEquivalent:@""] autorelease];
    overview.target=dc_target;[menu addItem:overview];
    NSMenuItem *refresh=[[[NSMenuItem alloc] initWithTitle:@"Обновить Dock (переходы)" action:@selector(refreshDock:) keyEquivalent:@""] autorelease];
    refresh.target=dc_target;[menu addItem:refresh];
    NSMenuItem *quit=[[[NSMenuItem alloc] initWithTitle:@"Завершить yabai" action:@selector(quitDesktop:) keyEquivalent:@""] autorelease];
    quit.target=dc_target;[menu addItem:quit];dc_status.menu=menu;
    fprintf(stderr,"yabai: desktop controls ready (Caps, native Mission Control, Option+3)\n");
}

static bool desktop_controls_suppress_dock_gesture(CGEventRef event)
{
    return dc_enabled && (dc_dragging || (CGEventGetFlags(event)&kCGEventFlagMaskAlternate));
}
