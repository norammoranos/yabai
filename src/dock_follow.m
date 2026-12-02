// In-process Dock click and app-activation Space follower (SIP-enabled).
extern struct event_loop g_event_loop;
extern struct process_manager g_process_manager;
extern struct display_manager g_display_manager;
extern struct space_manager g_space_manager;
extern struct window_manager g_window_manager;
extern int g_connection;

struct dock_follow_candidate
{
    uint32_t wid;
    uint64_t sid;
    uint32_t did;
    CGRect frame;
    uint64_t last_focused_time;
    int ordered;
    bool minimized;
    bool is_real;
    bool is_standard;
    bool is_root;
    bool is_fullscreen;
    bool is_visible_space;
};

struct dock_follow_request
{
    pid_t pid;
    bool from_dock_click;
    uint64_t trigger_ns;
    uint64_t seq;
};

static struct {
    bool armed;
    uint64_t down_ts;
    NSString *bundle_id;
    NSURL *bundle_url;
    NSString *title;
} g_dock_click;

static _Atomic uint64_t g_dock_follow_seq;
static _Atomic uint64_t g_dock_click_gen = 0;
static _Atomic bool g_dock_down_dispatched = false;
static _Atomic bool g_dock_has_armed_click = false;
static _Atomic pid_t g_dock_pending_pid;
static _Atomic uint64_t g_dock_pending_until_ns;

static dispatch_queue_t dock_follow_ax_queue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("yabai.dock-follow-ax", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static inline bool dock_follow_click_gen_is_current(uint64_t gen)
{
    return gen != 0 && gen == atomic_load_explicit(&g_dock_click_gen, memory_order_acquire);
}

static bool dock_follow_enabled(void)
{
    const char *controls = getenv("YABAI_DESKTOP_CONTROLS");
    if (!controls || strcmp(controls, "1") != 0) return false;
    const char *follow = getenv("YABAI_DESKTOP_DOCK_FOLLOW");
    return !follow || strcmp(follow, "0") != 0;
}

static bool dock_follow_candidate_eligible(const struct dock_follow_candidate *c)
{
    if (!c || !c->wid || !c->sid) return false;
    if (c->minimized || !c->is_real || c->ordered == 0) return false;
    if (c->frame.size.width < 60.0 || c->frame.size.height < 60.0) return false;
    return true;
}

static int dock_follow_candidate_tier(const struct dock_follow_candidate *c, uint32_t focused_wid, uint32_t main_wid)
{
    if (focused_wid && c->wid == focused_wid) return 4;
    if (main_wid && c->wid == main_wid) return 3;
    return 0;
}

static bool dock_follow_candidate_beats(const struct dock_follow_candidate *cand,
                                        const struct dock_follow_candidate *best,
                                        uint32_t focused_wid, uint32_t main_wid)
{
    int cand_tier = dock_follow_candidate_tier(cand, focused_wid, main_wid);
    int best_tier = dock_follow_candidate_tier(best, focused_wid, main_wid);
    if (cand_tier != best_tier) return cand_tier > best_tier;

    if (cand->last_focused_time != best->last_focused_time) {
        return cand->last_focused_time > best->last_focused_time;
    }

    bool cand_std_root = cand->is_standard && cand->is_root;
    bool best_std_root = best->is_standard && best->is_root;
    if (cand_std_root != best_std_root) return cand_std_root;

    if (cand->is_standard != best->is_standard) return cand->is_standard;
    if (cand->is_root != best->is_root) return cand->is_root;
    return false;
}

static int dock_follow_select_candidate(const struct dock_follow_candidate *candidates, int count,
                                        uint32_t focused_wid, uint32_t main_wid)
{
    int best = -1;
    for (int i = 0; i < count; ++i) {
        if (!dock_follow_candidate_eligible(&candidates[i])) continue;
        if (best < 0 || dock_follow_candidate_beats(&candidates[i], &candidates[best], focused_wid, main_wid)) {
            best = i;
        }
    }
    return best;
}

static bool dock_follow_should_switch(uint64_t target_sid, bool target_fullscreen, bool target_visible,
                                      bool from_dock_click, uint64_t trigger_ns,
                                      uint64_t last_manual_switch_ns, uint64_t now_ns)
{
    if (!target_sid || target_fullscreen || target_visible) return false;
    if (from_dock_click) {
        return !(last_manual_switch_ns > trigger_ns);
    }
    if (!last_manual_switch_ns) return true;
    return now_ns > last_manual_switch_ns && (now_ns - last_manual_switch_ns) > 700ULL * NSEC_PER_MSEC;
}

static void dock_follow_mouse_reset_internal(void)
{
    g_dock_click.armed = false;
    g_dock_click.down_ts = 0;
    [g_dock_click.bundle_id release];
    g_dock_click.bundle_id = nil;
    [g_dock_click.bundle_url release];
    g_dock_click.bundle_url = nil;
    [g_dock_click.title release];
    g_dock_click.title = nil;
    atomic_store_explicit(&g_dock_has_armed_click, false, memory_order_release);
}

static void dock_follow_mouse_reset(void)
{
    atomic_fetch_add_explicit(&g_dock_click_gen, 1, memory_order_acq_rel);
    bool had_pending = atomic_exchange_explicit(&g_dock_down_dispatched, false, memory_order_acq_rel);
    if (had_pending || atomic_load_explicit(&g_dock_has_armed_click, memory_order_acquire)) {
        dispatch_async(dock_follow_ax_queue(), ^{
            @autoreleasepool {
                dock_follow_mouse_reset_internal();
            }
        });
    }
}

static CGRect dock_follow_expanded_dock_rect(CGRect dock_rect, int orientation)
{
    if (dock_rect.size.width <= 0.0 || dock_rect.size.height <= 0.0) return CGRectZero;
    CGRect expanded = dock_rect;
    switch (orientation) {
    case DOCK_ORIENTATION_LEFT:
        expanded.origin.x -= 8.0;
        expanded.size.width += 56.0;
        expanded.origin.y -= 24.0;
        expanded.size.height += 48.0;
        break;
    case DOCK_ORIENTATION_RIGHT:
        expanded.origin.x -= 48.0;
        expanded.size.width += 56.0;
        expanded.origin.y -= 24.0;
        expanded.size.height += 48.0;
        break;
    case DOCK_ORIENTATION_BOTTOM:
    default:
        expanded.origin.x -= 24.0;
        expanded.size.width += 48.0;
        expanded.origin.y -= 48.0;
        expanded.size.height += 56.0;
        break;
    }
    return expanded;
}

static bool dock_follow_point_in_dock(CGPoint point)
{
    CGRect expanded = dock_follow_expanded_dock_rect(display_manager_dock_rect(), display_manager_dock_orientation());
    if (CGRectIsEmpty(expanded)) return false;
    return CGRectContainsPoint(expanded, point);
}

static bool dock_follow_element_is_app_item(AXUIElementRef element)
{
    if (!element) return false;
    CFTypeRef subrole = NULL;
    bool match = false;
    if (AXUIElementCopyAttributeValue(element, kAXSubroleAttribute, &subrole) == kAXErrorSuccess && subrole) {
        match = CFGetTypeID(subrole) == CFStringGetTypeID() && CFEqual(subrole, CFSTR("AXApplicationDockItem"));
        CFRelease(subrole);
    }
    return match;
}

static void dock_follow_mouse_down(CGPoint point, CGEventRef event)
{
    if (!dock_follow_enabled() || !event || CGEventGetType(event) != kCGEventLeftMouseDown) {
        atomic_store_explicit(&g_dock_down_dispatched, false, memory_order_release);
        return;
    }

    CGEventFlags modifiers = kCGEventFlagMaskAlternate | kCGEventFlagMaskShift
                           | kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskSecondaryFn;
    if (CGEventGetFlags(event) & modifiers) {
        atomic_store_explicit(&g_dock_down_dispatched, false, memory_order_release);
        return;
    }
    if (!dock_follow_point_in_dock(point)) {
        atomic_store_explicit(&g_dock_down_dispatched, false, memory_order_release);
        return;
    }

    uint64_t down_ts = CGEventGetTimestamp(event);
    uint64_t gen = atomic_fetch_add_explicit(&g_dock_click_gen, 1, memory_order_acq_rel) + 1;
    atomic_store_explicit(&g_dock_down_dispatched, true, memory_order_release);

    dispatch_async(dock_follow_ax_queue(), ^{
        @autoreleasepool {
            dock_follow_mouse_reset_internal();
            if (!dock_follow_click_gen_is_current(gen)) return;

            pid_t dock_pid = workspace_get_dock_pid();
            if (!dock_pid) return;

            AXUIElementRef dock_app = AXUIElementCreateApplication(dock_pid);
            if (!dock_app) return;
            AXUIElementSetMessagingTimeout(dock_app, 0.10);

            AXUIElementRef hit = NULL;
            AXError err = AXUIElementCopyElementAtPosition(dock_app, point.x, point.y, &hit);
            CFRelease(dock_app);
            if (err != kAXErrorSuccess || !hit) return;

            AXUIElementSetMessagingTimeout(hit, 0.10);
            AXUIElementRef item = NULL;
            if (dock_follow_element_is_app_item(hit)) {
                item = (AXUIElementRef)CFRetain(hit);
            } else {
                CFTypeRef parent = NULL;
                if (AXUIElementCopyAttributeValue(hit, kAXParentAttribute, &parent) == kAXErrorSuccess && parent) {
                    if (CFGetTypeID(parent) == AXUIElementGetTypeID()) {
                        AXUIElementSetMessagingTimeout((AXUIElementRef)parent, 0.10);
                        if (dock_follow_element_is_app_item((AXUIElementRef)parent)) {
                            item = (AXUIElementRef)CFRetain(parent);
                        }
                    }
                    CFRelease(parent);
                }
            }
            CFRelease(hit);
            if (!item) return;

            NSURL *app_url = nil;
            NSString *bundle_id = nil;
            NSString *title = nil;

            CFTypeRef url_ref = NULL;
            if (AXUIElementCopyAttributeValue(item, kAXURLAttribute, &url_ref) == kAXErrorSuccess && url_ref) {
                if (CFGetTypeID(url_ref) == CFURLGetTypeID()) {
                    app_url = [(NSURL *)url_ref copy];
                } else if (CFGetTypeID(url_ref) == CFStringGetTypeID()) {
                    NSURL *parsed = [NSURL URLWithString:(NSString *)url_ref];
                    if (parsed) app_url = [parsed copy];
                }
                CFRelease(url_ref);
            }

            if (app_url) {
                NSBundle *bundle = [NSBundle bundleWithURL:app_url];
                if (bundle.bundleIdentifier) bundle_id = [bundle.bundleIdentifier copy];
            }

            CFTypeRef title_ref = NULL;
            if (AXUIElementCopyAttributeValue(item, kAXTitleAttribute, &title_ref) == kAXErrorSuccess && title_ref) {
                if (CFGetTypeID(title_ref) == CFStringGetTypeID()) {
                    title = [(NSString *)title_ref copy];
                }
                CFRelease(title_ref);
            }
            CFRelease(item);

            if (!bundle_id && !app_url && !title) return;
            if (!dock_follow_click_gen_is_current(gen)) {
                [bundle_id release];
                [app_url release];
                [title release];
                return;
            }

            g_dock_click.armed = true;
            g_dock_click.down_ts = down_ts;
            g_dock_click.bundle_id = bundle_id;
            g_dock_click.bundle_url = app_url;
            g_dock_click.title = title;
            atomic_store_explicit(&g_dock_has_armed_click, true, memory_order_release);
        }
    });
}

static NSRunningApplication *dock_follow_find_running_app(NSString *bundle_id, NSURL *bundle_url, NSString *title)
{
    if (bundle_id.length) {
        NSArray<NSRunningApplication *> *by_id = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle_id];
        for (NSRunningApplication *app in by_id) {
            if (!app.terminated) return app;
        }
    }

    NSArray<NSRunningApplication *> *running = [[NSWorkspace sharedWorkspace] runningApplications];
    if (bundle_url) {
        NSString *target_path = bundle_url.path;
        for (NSRunningApplication *app in running) {
            if (app.terminated || !app.bundleURL) continue;
            if ([app.bundleURL isEqual:bundle_url] ||
                (target_path.length && [app.bundleURL.path isEqualToString:target_path])) {
                return app;
            }
        }
    }

    if (title.length) {
        for (NSRunningApplication *app in running) {
            if (!app.terminated && app.localizedName && [app.localizedName isEqualToString:title]) {
                return app;
            }
        }
    }

    return nil;
}

static void dock_follow_mouse_up(CGPoint point, CGEventRef event)
{
    if (!dock_follow_enabled() || !event || CGEventGetType(event) != kCGEventLeftMouseUp) return;
    if (!atomic_exchange_explicit(&g_dock_down_dispatched, false, memory_order_acq_rel)) return;

    uint64_t up_ts = CGEventGetTimestamp(event);
    CGEventFlags flags = CGEventGetFlags(event);

    dispatch_async(dock_follow_ax_queue(), ^{
        @autoreleasepool {
            bool armed = g_dock_click.armed;
            uint64_t down_ts = g_dock_click.down_ts;
            NSString *bundle_id = [g_dock_click.bundle_id retain];
            NSURL *bundle_url = [g_dock_click.bundle_url retain];
            NSString *title = [g_dock_click.title retain];
            dock_follow_mouse_reset_internal();

            if (!armed || !dock_follow_enabled()) goto out;

            CGEventFlags modifiers = kCGEventFlagMaskAlternate | kCGEventFlagMaskShift
                                   | kCGEventFlagMaskControl | kCGEventFlagMaskCommand | kCGEventFlagMaskSecondaryFn;
            if ((flags & modifiers) || up_ts < down_ts || (up_ts - down_ts) > 5000000000ULL) goto out;
            if (!dock_follow_point_in_dock(point)) goto out;

            NSRunningApplication *app = dock_follow_find_running_app(bundle_id, bundle_url, title);
            if (!app || app.terminated) goto out;

            pid_t pid = app.processIdentifier;
            if (app.hidden) {
                NSRunningApplication *retained_app = [app retain];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!retained_app.terminated) [retained_app unhide];
                    [retained_app release];
                });
            }

            uint64_t trigger_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            uint64_t seq = atomic_fetch_add_explicit(&g_dock_follow_seq, 1, memory_order_relaxed) + 1;
            atomic_store_explicit(&g_dock_pending_pid, pid, memory_order_release);
            atomic_store_explicit(&g_dock_pending_until_ns, trigger_ns + 400ULL * NSEC_PER_MSEC, memory_order_release);

            struct dock_follow_request *req = calloc(1, sizeof(*req));
            if (req) {
                req->pid = pid;
                req->from_dock_click = true;
                req->trigger_ns = trigger_ns;
                req->seq = seq;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 140ULL * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    event_loop_post(&g_event_loop, DOCK_FOLLOW_CHECK, req, 0);
                });
            }

        out:
            [bundle_id release];
            [bundle_url release];
            [title release];
        }
    });
}

static struct dock_follow_candidate dock_follow_build_candidate(struct window *w)
{
    struct dock_follow_candidate c = {0};
    c.wid = w->id;
    c.sid = window_space(w->id);
    c.did = c.sid ? space_display_id(c.sid) : 0;
    c.frame = w->frame;
    if (g_connection && (c.frame.size.width < 60.0 || c.frame.size.height < 60.0)) {
        CGRect bounds = {0};
        if (SLSGetWindowBounds(g_connection, w->id, &bounds) == kCGErrorSuccess &&
            bounds.size.width > 0.0 && bounds.size.height > 0.0) {
            c.frame = bounds;
        }
    }
    c.last_focused_time = w->last_focused_time;
    c.ordered = window_ordering_state(w->id);
    c.minimized = window_check_flag(w, WINDOW_MINIMIZE);
    c.is_real = window_is_real(w) || window_check_rule_flag(w, WINDOW_RULE_MANAGED);
    c.is_standard = window_is_standard(w);
    c.is_root = w->is_root;
    c.is_fullscreen = window_check_flag(w, WINDOW_FULLSCREEN) || (c.sid && space_is_fullscreen(c.sid));
    c.is_visible_space = c.sid && space_is_visible(c.sid);
    return c;
}

static void dock_follow_application_front_switched(struct application *application)
{
    if (!application || !dock_follow_enabled() || mission_control_is_active()) return;

    uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pid_t pending_pid = atomic_load_explicit(&g_dock_pending_pid, memory_order_acquire);
    uint64_t pending_until = atomic_load_explicit(&g_dock_pending_until_ns, memory_order_acquire);
    if (pending_pid == application->pid && now_ns < pending_until) return;

    uint64_t last_manual = space_manager_last_manual_switch_ns();
    if (last_manual && now_ns >= last_manual && (now_ns - last_manual) <= 700ULL * NSEC_PER_MSEC) return;

    bool has_visible = false;
    bool has_off_space = false;

    table_for (struct window *w, g_window_manager.window, {
        if (!w->application || w->application->pid != application->pid) continue;
        if (!__sync_bool_compare_and_swap(&w->id_ptr, &w->id, &w->id)) continue;

        struct dock_follow_candidate c = dock_follow_build_candidate(w);
        if (!dock_follow_candidate_eligible(&c)) continue;

        if (c.is_visible_space) {
            has_visible = true;
            break;
        }
        if (!c.is_fullscreen) {
            has_off_space = true;
        }
    })

    if (has_visible || !has_off_space) return;

    uint64_t seq = atomic_fetch_add_explicit(&g_dock_follow_seq, 1, memory_order_relaxed) + 1;
    struct dock_follow_request *req = calloc(1, sizeof(*req));
    if (!req) return;
    req->pid = application->pid;
    req->from_dock_click = false;
    req->trigger_ns = now_ns;
    req->seq = seq;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 160ULL * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        event_loop_post(&g_event_loop, DOCK_FOLLOW_CHECK, req, 0);
    });
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-parameter"
static EVENT_HANDLER(DOCK_FOLLOW_CHECK)
{
    struct dock_follow_request *req = context;
    if (!req) return;

    struct dock_follow_candidate *candidates = NULL;

    if (!dock_follow_enabled() || mission_control_is_active()) goto out;
    if (req->seq != atomic_load_explicit(&g_dock_follow_seq, memory_order_relaxed)) goto out;
    if (!req->from_dock_click && g_process_manager.front_pid != req->pid) goto out;

    struct application *application = window_manager_find_application(&g_window_manager, req->pid);
    if (!application) goto out;

    bool has_visible = false;
    table_for (struct window *w, g_window_manager.window, {
        if (!w->application || w->application->pid != req->pid) continue;
        if (!__sync_bool_compare_and_swap(&w->id_ptr, &w->id, &w->id)) continue;

        struct dock_follow_candidate c = dock_follow_build_candidate(w);
        if (!dock_follow_candidate_eligible(&c)) continue;

        if (c.is_visible_space) has_visible = true;
        buf_push(candidates, c);
    })

    if (!req->from_dock_click && has_visible) goto out;
    if (buf_len(candidates) == 0) goto out;

    uint32_t focused_wid = application_focused_window(application);
    uint32_t main_wid = application_main_window(application);
    int best_idx = dock_follow_select_candidate(candidates, buf_len(candidates), focused_wid, main_wid);
    if (best_idx < 0) goto out;

    struct dock_follow_candidate best = candidates[best_idx];
    struct window *target_win = window_manager_find_window(&g_window_manager, best.wid);
    if (!target_win || !target_win->application) goto out;

    if (best.is_visible_space) {
        if (req->from_dock_click) {
            window_manager_focus_window_with_raise(&target_win->application->psn, target_win->id, target_win->ref);
            if (best.did) display_manager_set_active_display_id(best.did);
        }
    } else if (dock_follow_should_switch(best.sid, best.is_fullscreen, best.is_visible_space,
                                         req->from_dock_click, req->trigger_ns,
                                         space_manager_last_manual_switch_ns(),
                                         clock_gettime_nsec_np(CLOCK_UPTIME_RAW))) {
        space_manager_focus_space_ex(best.sid, target_win->id, NULL, NULL);
    }

out:
    buf_free(candidates);
    free(req);
}
#pragma clang diagnostic pop
