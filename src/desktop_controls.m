// Local desktop controls. Window/Space mutations always go through yabai IPC.
// Multitouch byte offsets were independently checked against the working
// OmniWM fork's MultitouchGestureFrame.swift (GPL-2.0-only).
#import <dlfcn.h>
#include "desktop_gesture.h"

static NSString *dc_binary;
static dispatch_queue_t dc_queue;
static NSPanel *dc_panel;
static NSScrollView *dc_scroll;
static NSSearchField *dc_search;
static NSArray *dc_spaces, *dc_windows;
static NSMutableDictionary *dc_images;
static BOOL dc_loading, dc_enabled, dc_dragging;
static NSStatusItem *dc_status;
static CFMachPortRef dc_key_tap;
static BOOL dc_caps, dc_caps_used, dc_consumed[128];
static double dc_caps_time;
static void dc_open_overview(void);

static id dc_request(NSArray *args)
{
    NSTask *task = [[NSTask alloc] init];
    NSPipe *pipe = [NSPipe pipe];
    task.launchPath = dc_binary;
    task.arguments = [@[@"-m"] arrayByAddingObjectsFromArray:args];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launch];
        NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
        [task waitUntilExit];
        id result = task.terminationStatus == 0 && data.length
                    ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        [task release];
        return result;
    } @catch (NSException *exception) { (void)exception; [task release]; return nil; }
}

static void dc_command(NSArray *args)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool { dc_request(args); } });
}

static NSScreen *dc_cursor_screen(void)
{
    NSPoint point = [NSEvent mouseLocation];
    for (NSScreen *screen in [NSScreen screens]) if (NSPointInRect(point, screen.frame)) return screen;
    return [NSScreen mainScreen];
}

static NSNumber *dc_cursor_display(void)
{
    // yabai indices are stable only within a queried snapshot, unlike CG IDs.
    NSArray *displays = dc_request(@[@"query", @"--displays"]);
    CGEventRef event = CGEventCreate(NULL);
    CGPoint point = CGEventGetLocation(event); CFRelease(event);
    for (NSDictionary *display in displays) {
        NSDictionary *f = display[@"frame"];
        if (CGRectContainsPoint(CGRectMake([f[@"x"] doubleValue], [f[@"y"] doubleValue],
                                          [f[@"w"] doubleValue], [f[@"h"] doubleValue]), point)) return display[@"index"];
    }
    return nil;
}

static void dc_space_step(BOOL backward)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSNumber *display = dc_cursor_display();
        NSArray *spaces = dc_request(@[@"query", @"--spaces"]);
        NSMutableArray *local = [NSMutableArray array]; NSInteger active = -1;
        for (NSDictionary *space in spaces) {
            if ([space[@"display"] isEqual:display] && ![space[@"is-native-fullscreen"] boolValue]) {
                if ([space[@"is-visible"] boolValue]) active = local.count;
                [local addObject:space];
            }
        }
        if (active < 0 || local.count < 2) return;
        NSInteger target = (active + (backward ? -1 : 1) + local.count) % local.count;
        dc_request(@[@"space", @"--focus", [local[target][@"index"] stringValue]]);
    } });
}

static void dc_space_number(NSInteger number, BOOL move, BOOL send)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSArray *spaces = dc_request(@[@"query", @"--spaces"]);
        NSString *label = [NSString stringWithFormat:@"desktop-%ld", (long)number];
        NSDictionary *target = nil;
        for (NSDictionary *space in spaces) if ([space[@"label"] isEqual:label]) target = space;
        if (!target) return; // Never silently substitute a fullscreen or unrelated Space.
        NSString *index = [target[@"index"] stringValue];
        if (move) dc_request(@[@"window", @"--space", index]);
        if (!send) dc_request(@[@"space", @"--focus", index]);
    } });
}

static void dc_launch_action(NSString *name)
{
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".config/yabai-os-settings/actions.json"];
        NSDictionary *actions = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
        NSDictionary *action = actions[name];
        if (![action[@"executable"] isKindOfClass:[NSString class]]) return;
        NSTask *task = [[NSTask alloc] init]; task.launchPath = action[@"executable"];
        task.arguments = action[@"arguments"] ?: @[];
        task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        task.standardError = [NSFileHandle fileHandleWithNullDevice];
        @try { [task launch]; } @catch (NSException *exception) { (void)exception; }
        [task release];
    } });
}

@interface YabaiDesktopControls : NSObject <NSSearchFieldDelegate>
- (void)selectWindow:(NSButton *)sender;
- (void)selectSpace:(NSButton *)sender;
- (void)closeOverview:(id)sender;
- (void)toggleOverview:(id)sender;
- (void)controlTextDidChange:(NSNotification *)notification;
@end
static YabaiDesktopControls *dc_target;

static NSTextField *dc_label(NSString *text, NSRect frame, CGFloat size, NSFontWeight weight)
{
    NSTextField *label = [NSTextField labelWithString:text ?: @""];
    label.frame = frame; label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = [NSColor whiteColor]; label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

static void dc_render_overview(void)
{
    NSPoint saved = dc_scroll.contentView.bounds.origin;
    NSView *content = [[[NSView alloc] initWithFrame:NSMakeRect(0,0,MAX(dc_spaces.count*344+32,dc_scroll.bounds.size.width),dc_scroll.bounds.size.height)] autorelease];
    NSString *search = dc_search.stringValue.lowercaseString;
    NSInteger column = 0;
    for (NSDictionary *space in dc_spaces) {
        if ([space[@"is-native-fullscreen"] boolValue]) continue;
        NSView *card = [[[NSView alloc] initWithFrame:NSMakeRect(16+column*344,12,324,content.bounds.size.height-24)] autorelease];
        card.wantsLayer = YES; card.layer.cornerRadius = 24;
        card.layer.backgroundColor = [[NSColor colorWithWhite:.12 alpha:.65] CGColor];
        card.layer.borderColor = [[NSColor colorWithWhite:1 alpha:.2] CGColor];
        card.layer.borderWidth = [space[@"is-visible"] boolValue] ? 2 : 1;
        if ([space[@"is-visible"] boolValue]) card.layer.borderColor = [[NSColor systemBlueColor] CGColor];
        NSButton *header = [NSButton buttonWithTitle:[NSString stringWithFormat:@"Стол %@", [space[@"label"] length] ? [space[@"label"] stringByReplacingOccurrencesOfString:@"desktop-" withString:@""] : space[@"index"]] target:dc_target action:@selector(selectSpace:)];
        header.frame = NSMakeRect(16,card.bounds.size.height-54,292,36); header.tag = [space[@"index"] integerValue];
        header.bezelStyle = NSBezelStyleRounded; [card addSubview:header];
        NSMutableArray *visible = [NSMutableArray array];
        for (NSDictionary *window in dc_windows) {
            if (![window[@"space"] isEqual:space[@"index"]]) continue;
            NSString *haystack = [NSString stringWithFormat:@"%@ %@", window[@"app"], window[@"title"]].lowercaseString;
            if (search.length && [haystack rangeOfString:search].location == NSNotFound) continue;
            [visible addObject:window];
        }
        // All windows stay reachable in a native nested scroll view. Its clip
        // view performs smooth scrolling; no per-frame rebuilding or capture.
        NSScrollView *windowsScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12,12,300,card.bounds.size.height-72)] autorelease];
        windowsScroll.drawsBackground = NO; windowsScroll.hasVerticalScroller = YES;
        CGFloat h = MAX(windowsScroll.bounds.size.height, visible.count*176+8);
        NSView *windowList = [[[NSView alloc] initWithFrame:NSMakeRect(0,0,284,h)] autorelease];
        NSInteger row=0;
        for (NSDictionary *window in visible) {
            CGFloat y=h-(row+1)*176;
            NSButton *button = [NSButton buttonWithTitle:@"" target:dc_target action:@selector(selectWindow:)];
            button.frame = NSMakeRect(4,y+8,276,164); button.tag = [window[@"id"] integerValue];
            button.bordered = NO; button.wantsLayer = YES; button.layer.cornerRadius=14;
            button.layer.backgroundColor=[[NSColor colorWithWhite:1 alpha:.10] CGColor];
            NSImageView *image = [[[NSImageView alloc] initWithFrame:NSMakeRect(10,40,256,114)] autorelease];
            image.image = dc_images[window[@"id"]]; image.imageScaling = NSImageScaleProportionallyUpOrDown;
            [button addSubview:image];
            [button addSubview:dc_label(window[@"app"],NSMakeRect(12,21,252,18),12,NSFontWeightSemibold)];
            [button addSubview:dc_label(window[@"title"],NSMakeRect(12,4,252,17),11,NSFontWeightRegular)];
            [windowList addSubview:button]; ++row;
        }
        windowsScroll.documentView=windowList;
        [windowsScroll.contentView scrollToPoint:NSMakePoint(0,MAX(0,h-windowsScroll.bounds.size.height))];
        [card addSubview:windowsScroll]; [content addSubview:card]; ++column;
    }
    content.frame=NSMakeRect(0,0,MAX(column*344+32,dc_scroll.bounds.size.width),dc_scroll.bounds.size.height);
    dc_scroll.documentView=content;
    saved.x=MAX(0,MIN(saved.x,content.bounds.size.width-dc_scroll.bounds.size.width));
    [dc_scroll.contentView scrollToPoint:saved]; [dc_scroll reflectScrolledClipView:dc_scroll.contentView];
}

static void dc_close_overview(void)
{
    [dc_panel orderOut:nil];
    [dc_panel release]; dc_panel=nil; dc_scroll=nil; dc_search=nil;
    [dc_spaces release];dc_spaces=nil; [dc_windows release];dc_windows=nil;
    [dc_images release];dc_images=nil;
}

@implementation YabaiDesktopControls
- (void)closeOverview:(id)sender { (void)sender; dc_close_overview(); }
- (void)toggleOverview:(id)sender { (void)sender; if(dc_panel)dc_close_overview();else dc_open_overview(); }
- (void)selectSpace:(NSButton *)sender { NSString *target=[NSString stringWithFormat:@"%ld",(long)sender.tag]; dc_close_overview(); dc_command(@[@"space",@"--focus",target]); }
- (void)selectWindow:(NSButton *)sender {
    NSString *wid=[NSString stringWithFormat:@"%ld",(long)sender.tag];
    NSDictionary *selected=nil;
    for (NSDictionary *window in dc_windows) if ([window[@"id"] integerValue]==sender.tag) selected=window;
    NSString *sid=[selected[@"space"] stringValue]; BOOL minimized=[selected[@"is-minimized"] boolValue];
    dc_close_overview();
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        if (sid) dc_request(@[@"space",@"--focus",sid]);
        if (minimized) dc_request(@[@"window",wid,@"--deminimize"]);
        dc_request(@[@"window",wid,@"--focus"]);
    } });
}
- (void)controlTextDidChange:(NSNotification *)notification { (void)notification; if(dc_panel) dc_render_overview(); }
@end

static void dc_open_overview(void)
{
    if (dc_panel || dc_loading) return;
    dc_loading=YES;
    dispatch_async(dc_queue, ^{ @autoreleasepool {
        NSArray *spaces=[dc_request(@[@"query",@"--spaces"]) retain];
        NSArray *windows=[dc_request(@[@"query",@"--windows"]) retain];
        NSMutableDictionary *images=[[NSMutableDictionary alloc] init];
        BOOL capture=CGPreflightScreenCaptureAccess();
        for(NSDictionary *window in windows) {
            uint32_t wid=[window[@"id"] unsignedIntValue]; NSImage *image=nil;
            if(capture) {
                CFArrayRef captured=SLSHWCaptureWindowList(SLSMainConnectionID(),&wid,1,(1<<11)|(1<<8));
                if(captured && CFArrayGetCount(captured)) image=[[[NSImage alloc] initWithCGImage:(CGImageRef)CFArrayGetValueAtIndex(captured,0) size:NSZeroSize] autorelease];
                if(captured) CFRelease(captured);
            }
            if(!image) {
                NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:[window[@"pid"] intValue]];
                image=app.icon;
            }
            if(image) images[window[@"id"]]=image;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            dc_loading=NO; dc_spaces=spaces;dc_windows=windows;dc_images=images;
            if(!spaces || !windows) { dc_close_overview();return; }
            NSScreen *screen=dc_cursor_screen(); NSRect frame=screen.frame;
            dc_panel=[[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
            dc_panel.level=NSStatusWindowLevel;
            dc_panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary;
            dc_panel.opaque=NO;dc_panel.backgroundColor=[NSColor clearColor];
            NSView *root=dc_panel.contentView;
            NSImageView *wallpaper=[[[NSImageView alloc] initWithFrame:root.bounds] autorelease];
            NSURL *url=[[NSWorkspace sharedWorkspace] desktopImageURLForScreen:screen];
            if(url) wallpaper.image=[[[NSImage alloc] initWithContentsOfURL:url] autorelease];
            wallpaper.imageScaling=NSImageScaleAxesIndependently; [root addSubview:wallpaper];
            NSVisualEffectView *veil=[[[NSVisualEffectView alloc] initWithFrame:root.bounds] autorelease];
            veil.material=NSVisualEffectMaterialHUDWindow;veil.blendingMode=NSVisualEffectBlendingModeWithinWindow;veil.state=NSVisualEffectStateActive;
            [root addSubview:veil];
            [root addSubview:dc_label(@"Рабочие столы",NSMakeRect(48,frame.size.height-80,400,36),28,NSFontWeightSemibold)];
            dc_search=[[[NSSearchField alloc] initWithFrame:NSMakeRect(frame.size.width/2-180,frame.size.height-84,360,36)] autorelease];
            dc_search.placeholderString=@"Найти окно";dc_search.delegate=dc_target;[root addSubview:dc_search];
            NSButton *close=[NSButton buttonWithTitle:@"Закрыть · Esc" target:dc_target action:@selector(closeOverview:)];
            close.frame=NSMakeRect(frame.size.width-186,frame.size.height-80,140,32);[root addSubview:close];
            dc_scroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(32,64,frame.size.width-64,frame.size.height-180)] autorelease];
            dc_scroll.drawsBackground=NO;dc_scroll.hasHorizontalScroller=YES;dc_scroll.hasVerticalScroller=NO;
            [root addSubview:dc_scroll]; dc_render_overview(); [dc_panel orderFrontRegardless];
            [dc_panel makeKeyWindow];[dc_panel makeFirstResponder:dc_search];
        });
    } });
}

static BOOL dc_key_action(CGKeyCode key, CGEventFlags flags)
{
    BOOL shift=flags&kCGEventFlagMaskShift,option=flags&kCGEventFlagMaskAlternate,control=flags&kCGEventFlagMaskControl;
    static const CGKeyCode digits[]={18,19,20,21,23,22,26,28,25};
    for(int i=0;i<9;i++) if(key==digits[i]) { dc_space_number(i+1,shift,shift&&option);return YES; }
    if(key==48) { dc_space_step(shift);return YES; }
    if(key==31 && control) { if(dc_panel)dc_close_overview();else dc_open_overview();return YES; }
    if(key==36) { dc_launch_action(shift?@"browser":@"terminal");return YES; }
    if(key==3 && shift) { dc_launch_action(@"finder");return YES; }
    if(key==46 && shift) { dc_launch_action(@"music");return YES; }
    if(key==5 && shift) { dc_launch_action(@"messenger");return YES; }
    if(key==5) {
        if(option) { dc_command(@[@"window",@"--toggle",@"float"]);dc_command(@[@"window",@"--toggle",@"float"]); }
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
    if(key==123||key==124||key==125||key==126) {
        NSString *direction=key==123?@"west":key==124?@"east":key==125?@"south":@"north";
        if(control&&shift) { dc_command(@[@"window",@"--display",direction]);dc_command(@[@"display",@"--focus",direction]); }
        else dc_command(@[control?@"display":@"window",shift?@"--swap":@"--focus",direction]);return YES;
    }
    return NO;
}

static CGEventRef dc_keyboard(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context)
{
    (void)proxy;(void)context;
    if(type==kCGEventTapDisabledByTimeout||type==kCGEventTapDisabledByUserInput) {
        dc_caps=NO;dc_caps_used=YES; memset(dc_consumed,0,sizeof(dc_consumed)); CGEventTapEnable(dc_key_tap,true);return event;
    }
    if(CGEventGetIntegerValueField(event,kCGEventSourceUserData)==0x59414241) return event;
    CGKeyCode key=(CGKeyCode)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
    if(key==79) { // Caps is remapped to F18 by the owned profile, preserving physical modifiers.
        if(type==kCGEventKeyDown) {
            if(!dc_caps) {dc_caps=YES;dc_caps_used=NO;dc_caps_time=CFAbsoluteTimeGetCurrent();}
        } else if(type==kCGEventKeyUp) {
            if(dc_caps&&!dc_caps_used&&CFAbsoluteTimeGetCurrent()-dc_caps_time<.35) {
                for(int down=1;down>=0;--down) { CGEventRef esc=CGEventCreateKeyboardEvent(NULL,53,down);CGEventSetIntegerValueField(esc,kCGEventSourceUserData,0x59414241);CGEventPost(kCGHIDEventTap,esc);CFRelease(esc); }
            }
            dc_caps=NO;
        }
        return NULL;
    }
    if(type==kCGEventKeyUp&&key<128&&dc_consumed[key]) {dc_consumed[key]=NO;return NULL;}
    if(type==kCGEventKeyDown&&key==53&&dc_panel) {dc_close_overview();dc_consumed[key]=YES;return NULL;}
    if(type==kCGEventKeyDown&&dc_caps) {
        dc_caps_used=YES;
        if(dc_key_action(key,CGEventGetFlags(event))) {if(key<128)dc_consumed[key]=YES;return NULL;}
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
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL option=CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)&kCGEventFlagMaskAlternate;
        enum desktop_gesture_action action=desktop_gesture_update(&dc_gesture[slot],touching,option,x,y);
        if(action==DESKTOP_GESTURE_MOVE_BEGIN&&!dc_dragging) {
            CGEventRef event=CGEventCreate(NULL);dc_move_origin=CGEventGetLocation(event);CFRelease(event);
            dc_move_x=x;dc_move_y=y;dc_move_slot=slot;dc_dragging=YES;dc_move_event(kCGEventLeftMouseDown,dc_move_origin);
        } else if(action==DESKTOP_GESTURE_MOVE&&dc_dragging&&slot==dc_move_slot) {
            CGPoint point={dc_move_origin.x+(x-dc_move_x)*1800,dc_move_origin.y-(y-dc_move_y)*1100};
            CGWarpMouseCursorPosition(point);dc_move_event(kCGEventLeftMouseDragged,point);
        } else if(action==DESKTOP_GESTURE_MOVE_END&&dc_dragging&&slot==dc_move_slot) {
            CGEventRef event=CGEventCreate(NULL);CGPoint point=CGEventGetLocation(event);CFRelease(event);
            dc_move_event(kCGEventLeftMouseUp,point);dc_dragging=NO;
        } else if(action==DESKTOP_GESTURE_OVERVIEW_OPEN) dc_open_overview();
        else if(action==DESKTOP_GESTURE_OVERVIEW_CLOSE) dc_close_overview();
    });
    return 0;
}

static void dc_multitouch_begin(void)
{
    if(dc_mt_devices) {
        for(CFIndex i=0;i<MIN(CFArrayGetCount(dc_mt_devices),32);i++) {
            void *device=(void *)CFArrayGetValueAtIndex(dc_mt_devices,i);
            dc_mt_stop(device);dc_mt_unregister(device,dc_mt_frame);
        }
        CFRelease(dc_mt_devices);dc_mt_devices=NULL;
    }
    dc_mt_lib=dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",RTLD_LAZY);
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
    char path[4096];uint32_t size=sizeof(path);if(_NSGetExecutablePath(path,&size))return;
    dc_binary=[[NSString stringWithUTF8String:path] copy];dc_queue=dispatch_queue_create("yabai.desktop-controls",DISPATCH_QUEUE_SERIAL);
    dc_target=[[YabaiDesktopControls alloc] init];
    dc_key_tap=CGEventTapCreate(kCGHIDEventTap,kCGHeadInsertEventTap,kCGEventTapOptionDefault,
                             CGEventMaskBit(kCGEventKeyDown)|CGEventMaskBit(kCGEventKeyUp),dc_keyboard,NULL);
    if(!dc_key_tap) {fprintf(stderr,"yabai: Caps controls event tap unavailable\n");return;}
    CFRunLoopSourceRef source=CFMachPortCreateRunLoopSource(NULL,dc_key_tap,0);
    CFRunLoopAddSource(CFRunLoopGetMain(),source,kCFRunLoopCommonModes);CFRelease(source);
    dc_enabled=YES;dc_multitouch_begin();
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note; memset(dc_gesture,0,sizeof(dc_gesture)); dc_caps=NO;dc_multitouch_begin();
    }];
    dc_status=[[[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength] retain];
    dc_status.button.title=@"▦";dc_status.button.toolTip=@"yabai — управление окнами";
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"yabai"] autorelease];
    NSMenuItem *overview=[[[NSMenuItem alloc] initWithTitle:@"Обзор столов" action:@selector(toggleOverview:) keyEquivalent:@""] autorelease];
    overview.target=dc_target;[menu addItem:overview];
    NSMenuItem *quit=[[[NSMenuItem alloc] initWithTitle:@"Завершить yabai" action:@selector(terminate:) keyEquivalent:@""] autorelease];
    quit.target=NSApp;[menu addItem:quit];dc_status.menu=menu;
    fprintf(stderr,"yabai: desktop controls ready (Caps, overview, Option+3)\n");
}

static bool desktop_controls_suppress_dock_gesture(CGEventRef event)
{
    return dc_enabled && (dc_dragging || (CGEventGetFlags(event)&kCGEventFlagMaskAlternate));
}

static NSUInteger dc_edge_generation;
static uint32_t dc_edge_window;
static int dc_edge_side;
static bool dc_edge_fired;

static void desktop_controls_edge_cancel(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        ++dc_edge_generation;dc_edge_window=0;dc_edge_side=0;dc_edge_fired=false;
    });
}

static void desktop_controls_edge_update(uint32_t wid, CGPoint point)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if(!dc_enabled) return;
        CGDirectDisplayID display=0;uint32_t count=0;
        if(CGGetDisplaysWithPoint(point,1,&display,&count)!=kCGErrorSuccess||!count)return;
        CGRect bounds=CGDisplayBounds(display);
        int side=point.x<=CGRectGetMinX(bounds)+12?-1:point.x>=CGRectGetMaxX(bounds)-12?1:0;
        if(!side) {++dc_edge_generation;dc_edge_side=0;dc_edge_window=0;dc_edge_fired=false;return;}
        if(dc_edge_window==wid&&dc_edge_side==side) return;
        dc_edge_window=wid;dc_edge_side=side;dc_edge_fired=false;
        NSUInteger generation=++dc_edge_generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            if(generation!=dc_edge_generation||dc_edge_fired||(!dc_dragging&&!CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft)))return;
            dc_edge_fired=true;
            dispatch_async(dc_queue, ^{ @autoreleasepool {
                NSNumber *cursor=dc_cursor_display();
                NSArray *spaces=dc_request(@[@"query",@"--spaces"]);NSMutableArray *local=[NSMutableArray array];NSInteger active=-1;
                for(NSDictionary *space in spaces) if([space[@"display"] isEqual:cursor]&&![space[@"is-native-fullscreen"] boolValue]) {
                    if([space[@"is-visible"] boolValue])active=local.count;[local addObject:space];
                }
                NSInteger destination=active+side;
                if(active<0||destination<0||destination>=(NSInteger)local.count)return;
                NSString *target=[local[destination][@"index"] stringValue];
                dc_request(@[@"window",[NSString stringWithFormat:@"%u",wid],@"--space",target]);
                dc_request(@[@"space",@"--focus",target]);
            } });
        });
    });
}
