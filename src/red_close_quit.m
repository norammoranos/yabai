// Opt-in desktop policy: only a physical red-button click may quit the app.
// Caps+W and ordinary --close retain their existing window-only behavior.
extern struct window_manager g_window_manager;

static struct {
    bool pressed;
    pid_t pid;
    uint32_t wid;
    uint64_t sid;
    CGRect button;
    uint64_t timestamp;
} red_close_press;


struct red_close_identity { uint64_t seconds, microseconds; };
struct red_close_request {
    NSRunningApplication *app;
    struct red_close_identity identity;
    uint32_t clicked;
    uint64_t space;
};

static struct red_close_identity red_close_process_identity(pid_t pid)
{
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info))
        return (struct red_close_identity){0};
    return (struct red_close_identity){ info.pbi_start_tvsec, info.pbi_start_tvusec };
}

static bool red_close_same_identity(struct red_close_identity before, struct red_close_identity after)
{
    // LaunchServices can omit launchDate for command-line-started .app bundles.
    // Kernel start time still prevents a reused PID from receiving a quit.
    return before.seconds != 0 && before.seconds == after.seconds
        && before.microseconds == after.microseconds;
}

static bool red_close_server_window_keeps_alive(CGRect bounds, int ordered)
{
    // Menu-bar backing surfaces are only 30-33 px tall. Actual small windows
    // are independently protected by AX and the complete yabai registry.
    // Destroyed/closed NSWindows can retain unordered WindowServer records.
    // Inactive-Space windows remain ordered in; minimized ones are guarded
    // by AX and the registry, irrespective of their server ordering state.
    return bounds.size.width >= 80 && bounds.size.height >= 80 && ordered != 0;
}

static void red_close_trace(pid_t pid, const char *stage, int ax, int server)
{
    const char *path = getenv("YABAI_DESKTOP_RED_CLOSE_TRACE");
    if (!path || !*path) return;
    FILE *out = fopen(path, "a");
    if (!out) return;
    fprintf(out, "red-close pid=%d stage=%s ax=%d server=%d\n", pid, stage, ax, server);
    fclose(out);
}

static bool red_close_enabled(void)
{
    const char *value = getenv("YABAI_DESKTOP_RED_CLOSE_QUIT");
    return value && strcmp(value, "1") == 0;
}

static bool red_close_release_matches(bool pressed, CGRect button, CGPoint point,
                                      uint64_t down, uint64_t up, CGEventFlags flags)
{
    CGEventFlags modifiers = kCGEventFlagMaskAlternate | kCGEventFlagMaskShift
        | kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskSecondaryFn;
    return pressed && !(flags & modifiers) && up >= down && up - down <= 5000000000ULL
        && CGRectContainsPoint(button, point);
}

static bool red_close_quit_allowed(bool same_process, bool regular_app,
                                   bool excepted, bool ax_readable, int ax_windows,
                                   bool server_readable, int server_windows)
{
    // A failed read, a minimized window, a dialog or an off-Space window keeps
    // the app alive. Never infer "zero" from permission/AX/server failures.
    return same_process && regular_app && !excepted && ax_readable && ax_windows == 0
        && server_readable && server_windows == 0;
}

static bool red_close_hidden_match(uint32_t clicked, uint32_t reported, int ordered,
                                   bool same_visible_space, bool minimize_readable, bool minimized)
{
    return clicked != 0 && clicked == reported && ordered == 0 && same_visible_space
        && minimize_readable && !minimized;
}

static bool red_close_ax_geometry(AXUIElementRef element, CGRect *frame)
{
    CFTypeRef position = NULL, size = NULL;
    CGPoint origin; CGSize dimensions;
    bool valid = AXUIElementCopyAttributeValue(element, kAXPositionAttribute, &position) == kAXErrorSuccess
        && AXUIElementCopyAttributeValue(element, kAXSizeAttribute, &size) == kAXErrorSuccess
        && position && size && CFGetTypeID(position) == AXValueGetTypeID()
        && CFGetTypeID(size) == AXValueGetTypeID()
        && AXValueGetValue(position, kAXValueCGPointType, &origin)
        && AXValueGetValue(size, kAXValueCGSizeType, &dimensions);
    if (valid) *frame = (CGRect){ origin, dimensions };
    if (position) CFRelease(position);
    if (size) CFRelease(size);
    return valid;
}

static bool red_close_in_chrome_bounds(CGRect frame, CGPoint point)
{
    if (point.y < frame.origin.y || point.y > frame.origin.y + 48.0) return false;
    bool near_left = (point.x >= frame.origin.x) && (point.x - frame.origin.x <= 120.0);
    bool near_right = (point.x <= CGRectGetMaxX(frame)) && (CGRectGetMaxX(frame) - point.x <= 120.0);
    return near_left || near_right;
}

static bool red_close_other_window_blocks_quit(uint32_t clicked_wid, uint32_t other_wid,
                                               pid_t target_pid, pid_t other_pid,
                                               bool other_standard, int other_ordered, bool other_minimized)
{
    return other_wid != clicked_wid && other_pid == target_pid && other_standard
        && (other_ordered != 0 || other_minimized);
}

static void red_close_mouse_down(struct window *window, CGEventRef event)
{
    red_close_press.pressed = false;
    if (!red_close_enabled() || !window || !window->application || !window_is_standard(window)
        || CGEventGetType(event) != kCGEventLeftMouseDown) return;
    CGPoint point = CGEventGetLocation(event);
    if (!red_close_release_matches(true, window->frame, point, 0, 0, CGEventGetFlags(event))) return;
    // Ordinary content clicks need no AX hit-test. Native window controls sit
    // in the upper chrome corners; the final match still uses the real AX button.
    if (!red_close_in_chrome_bounds(window->frame, point)) return;

    // Exact AX subrole, not a hard-coded traffic-light position. Use a separate
    // root with a bounded timeout; never alter the window manager's AX refs.
    AXUIElementRef root = AXUIElementCreateApplication(window->application->pid), hit = NULL;
    AXUIElementSetMessagingTimeout(root, 0.15);
    AXError result = AXUIElementCopyElementAtPosition(root, point.x, point.y, &hit);
    CFRelease(root);
    if (result != kAXErrorSuccess || !hit) return;
    AXUIElementSetMessagingTimeout(hit, 0.10);
    CFTypeRef subrole = NULL;
    CGRect button;
    bool close_button = AXUIElementCopyAttributeValue(hit, kAXSubroleAttribute, &subrole) == kAXErrorSuccess
        && subrole && CFGetTypeID(subrole) == CFStringGetTypeID()
        && CFEqual(subrole, kAXCloseButtonSubrole)
        && red_close_ax_geometry(hit, &button) && CGRectContainsPoint(button, point);
    if (subrole) CFRelease(subrole);
    CFRelease(hit);
    if (!close_button) return;
    red_close_trace(window->application->pid, "armed", -1, -1);
    red_close_press.pressed = true;
    red_close_press.pid = window->application->pid;
    red_close_press.wid = window->id;
    red_close_press.sid = window_space(window->id);
    red_close_press.button = button;
    red_close_press.timestamp = CGEventGetTimestamp(event);
}

static bool red_close_is_exception(NSRunningApplication *app)
{
    if ([app.bundleIdentifier isEqualToString:@"com.apple.finder"]
        || [app.bundleIdentifier isEqualToString:@"com.apple.mobilephone"]) return true;
    NSDictionary *info = app.bundleURL ? [[NSBundle bundleWithURL:app.bundleURL] infoDictionary] : nil;
    return [info[@"LSUIElement"] boolValue] || [info[@"LSBackgroundOnly"] boolValue];
}

static void red_close_check(NSRunningApplication *app, struct red_close_identity identity, uint32_t clicked, uint64_t original_space)
{
    @autoreleasepool {
        NSRunningApplication *current = [NSRunningApplication runningApplicationWithProcessIdentifier:app.processIdentifier];
        bool same = !app.terminated && current
            && red_close_same_identity(identity, red_close_process_identity(app.processIdentifier));
        if (!same || current.activationPolicy != NSApplicationActivationPolicyRegular || red_close_is_exception(current)) return;
        // This check runs on the serial event loop after native close events.
        // Recheck all Spaces, including any window created during the delay.
        table_for (struct window *other, g_window_manager.window, {
            if (other->id != clicked && other->application && other->application->pid == app.processIdentifier
                && window_is_standard(other)
                && red_close_other_window_blocks_quit(clicked, other->id, app.processIdentifier,
                                                       other->application->pid, true,
                                                       window_ordering_state(other->id),
                                                       window_check_flag(other, WINDOW_MINIMIZE))) {
                red_close_trace(app.processIdentifier, "other-window", -1, -1);
                return;
            }
        })

        AXUIElementRef root = AXUIElementCreateApplication(app.processIdentifier);
        AXUIElementSetMessagingTimeout(root, 0.20);
        CFTypeRef windows = NULL;
        bool ax_ok = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute, &windows) == kAXErrorSuccess
            && windows && CFGetTypeID(windows) == CFArrayGetTypeID();
        int ax_count = ax_ok ? (int) CFArrayGetCount(windows) : -1;
        bool clicked_hidden = false;
        if (ax_count == 1) {
            AXUIElementRef remaining = (AXUIElementRef) CFArrayGetValueAtIndex(windows, 0);
            AXUIElementSetMessagingTimeout(remaining, 0.10);
            uint32_t wid = 0;
            CFTypeRef minimized = NULL;
            _AXUIElementGetWindow(remaining, &wid);
            bool min_ok = AXUIElementCopyAttributeValue(remaining, kAXMinimizedAttribute, &minimized) == kAXErrorSuccess
                && minimized && CFGetTypeID(minimized) == CFBooleanGetTypeID();
            bool same_space = original_space && window_space(clicked) == original_space && space_is_visible(original_space);
            clicked_hidden = red_close_hidden_match(clicked, wid, window_ordering_state(clicked), same_space,
                                                    min_ok, min_ok && CFBooleanGetValue(minimized));
            if (minimized) CFRelease(minimized);
            if (clicked_hidden) ax_count = 0;
        }
        if (windows) CFRelease(windows);
        CFRelease(root);

        // AX may omit windows parked on another Space. Use native ordering,
        // never just onscreen status, to distinguish them from closed records.
        CFArrayRef info = CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
        int remaining = 0;
        for (NSDictionary *item in (NSArray *)info) {
            if ([item[(NSString *)kCGWindowOwnerPID] intValue] != app.processIdentifier
                || [item[(NSString *)kCGWindowLayer] intValue] != 0) continue;
            // A few apps order their last window out instead of destroying it.
            // Only the physically clicked, unminimized window on the still
            // visible original Space may be treated as closed in that case.
            if (clicked_hidden && [item[(NSString *)kCGWindowNumber] unsignedIntValue] == clicked) continue;
            CGRect bounds;
            CFTypeRef bounds_info = (CFTypeRef)item[(NSString *)kCGWindowBounds];
            if (!bounds_info || CFGetTypeID(bounds_info) != CFDictionaryGetTypeID()
                || !CGRectMakeWithDictionaryRepresentation(bounds_info, &bounds)) {
                ++remaining; continue;
            }
            uint32_t wid = [item[(NSString *)kCGWindowNumber] unsignedIntValue];
            if (red_close_server_window_keeps_alive(bounds, window_ordering_state(wid))) ++remaining;
        }
        bool allowed = red_close_quit_allowed(same, current.activationPolicy == NSApplicationActivationPolicyRegular,
                                              red_close_is_exception(current), ax_ok, ax_count, info != NULL, remaining);
        if (info) CFRelease(info);
        // Normal termination honors the app's unsaved-document confirmation.
        red_close_trace(app.processIdentifier, allowed ? "quit" : "kept", ax_count, remaining);
        if (allowed) dispatch_async(dispatch_get_main_queue(), ^{
            if (!app.terminated && red_close_same_identity(identity, red_close_process_identity(app.processIdentifier)))
                [app terminate];
        });
    }
}

static void red_close_mouse_up(CGEventRef event)
{
    @autoreleasepool {
        bool matched = CGEventGetType(event) == kCGEventLeftMouseUp && red_close_enabled()
            && red_close_release_matches(red_close_press.pressed, red_close_press.button, CGEventGetLocation(event),
                                         red_close_press.timestamp, CGEventGetTimestamp(event), CGEventGetFlags(event));
        red_close_press.pressed = false;
        if (!matched) return;
        pid_t pid = red_close_press.pid;
        uint32_t clicked = red_close_press.wid;
        uint64_t sid = red_close_press.sid;
        // This registry covers all Spaces and minimized windows, independently of
        // whether AX currently reports them. Only the clicked window is ignored.
        table_for (struct window *other, g_window_manager.window, {
            if (other->id != clicked && other->application && other->application->pid == pid
                && window_is_standard(other)
                && red_close_other_window_blocks_quit(clicked, other->id, pid,
                                                       other->application->pid, true,
                                                       window_ordering_state(other->id),
                                                       window_check_flag(other, WINDOW_MINIMIZE))) return;
        })
        struct red_close_request *request = calloc(1, sizeof(*request));
        if (!request) return;
        request->app = [[NSRunningApplication runningApplicationWithProcessIdentifier:pid] retain];
        request->identity = red_close_process_identity(pid);
        request->clicked = clicked;
        request->space = sid;
        // Deliver the click unchanged, then serialize the deferred registry read.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            event_loop_post(&g_event_loop, RED_CLOSE_CHECK, request, 0);
        });
    }
}

static EVENT_HANDLER(RED_CLOSE_CHECK)
{
    (void)param1;
    struct red_close_request *request = context;
    red_close_check(request->app, request->identity, request->clicked, request->space);
    [request->app release];
    free(request);
}
