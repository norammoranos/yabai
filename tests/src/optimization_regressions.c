static int opt_test_fail_mode;
static NSArray *opt_test_windows_list;
static int opt_test_hook(NSArray *args, id *json_out)
{
    [test_desktop_requests addObject:args];
    if (opt_test_fail_mode == 1 && [args isEqual:@[@"window", @"--focus", @"east"]]) {
        if (json_out) *json_out = nil;
        return 1;
    }
    if (opt_test_fail_mode == 2 && [args isEqual:@[@"window", @"--swap", @"east"]]) {
        if (json_out) *json_out = nil;
        return 1;
    }
    if (opt_test_fail_mode == 3 && [args isEqual:@[@"window", @"42", @"--scratchpad", @"quick"]]) {
        if (json_out) *json_out = nil;
        return 1;
    }
    if (opt_test_fail_mode == 3 && [args isEqual:@[@"window", @"19", @"--scratchpad"]]) {
        opt_test_fail_mode = 0;
        if (json_out) *json_out = nil;
        return 0;
    }
    if ([args isEqual:@[@"query", @"--displays"]]) {
        if (json_out) *json_out = test_desktop_displays;
        return 0;
    }
    if ([args isEqual:@[@"query", @"--windows", @"--window"]]) {
        if (json_out) *json_out = test_desktop_window;
        return 0;
    }
    if ([args isEqual:@[@"query", @"--windows"]]) {
        if (json_out) *json_out = opt_test_windows_list;
        return 0;
    }
    if (json_out) *json_out = nil;
    return 0;
}

static void opt_press_key(CGKeyCode key, CGEventFlags flags, bool autorepeat)
{
    CGEventRef caps = input_key(kCGEventKeyDown, 79);
    CGEventRef down = input_key(kCGEventKeyDown, key);
    CGEventRef up = input_key(kCGEventKeyUp, key);
    CGEventSetFlags(down, flags);
    if (autorepeat) CGEventSetIntegerValueField(down, kCGKeyboardEventAutorepeat, 1);
    dc_keyboard(NULL, kCGEventKeyDown, caps, NULL);
    dc_keyboard(NULL, kCGEventKeyDown, down, NULL);
    dc_keyboard(NULL, kCGEventKeyUp, up, NULL);
    CGEventSetType(caps, kCGEventKeyUp);
    dc_keyboard(NULL, kCGEventKeyUp, caps, NULL);
    CFRelease(caps); CFRelease(down); CFRelease(up);
}

TEST_FUNC(dock_follow_candidate_selection, {
    struct dock_follow_candidate cands[] = {
        { .wid = 100, .sid = 1, .frame = CGRectMake(0, 0, 40, 40), .last_focused_time = 9999, .ordered = 1, .is_real = true, .is_standard = true, .is_root = true },
        { .wid = 101, .sid = 1, .frame = CGRectMake(0, 0, 800, 600), .last_focused_time = 9999, .ordered = 0, .is_real = true, .is_standard = true, .is_root = true },
        { .wid = 102, .sid = 1, .frame = CGRectMake(0, 0, 800, 600), .last_focused_time = 9999, .ordered = 1, .minimized = true, .is_real = true, .is_standard = true, .is_root = true },
        { .wid = 103, .sid = 1, .frame = CGRectMake(0, 0, 800, 600), .last_focused_time = 9999, .ordered = 1, .is_real = false, .is_standard = false, .is_root = true },
        { .wid = 104, .sid = 2, .frame = CGRectMake(0, 0, 680, 520), .last_focused_time = 200, .ordered = 1, .is_real = true, .is_standard = false, .is_root = true },
        { .wid = 105, .sid = 3, .frame = CGRectMake(0, 0, 1200, 800), .last_focused_time = 300, .ordered = 1, .is_real = true, .is_standard = true, .is_root = true },
        { .wid = 106, .sid = 4, .frame = CGRectMake(0, 0, 1200, 800), .last_focused_time = 500, .ordered = 1, .is_real = true, .is_standard = true, .is_root = true },
    };

    TEST_CHECK(dock_follow_select_candidate(cands, array_count(cands), 0, 0), 6);
    TEST_CHECK(dock_follow_select_candidate(cands, array_count(cands), 104, 105), 4);
    TEST_CHECK(dock_follow_select_candidate(cands, array_count(cands), 0, 105), 5);
    TEST_CHECK(dock_follow_select_candidate(cands, 4, 0, 0), -1);

    struct dock_follow_candidate settings_only[] = {
        { .wid = 201, .sid = 9, .frame = CGRectMake(50, 50, 680, 500), .ordered = 1, .is_real = true, .is_standard = false, .is_root = true },
    };
    TEST_CHECK(dock_follow_select_candidate(settings_only, 1, 0, 0), 0);

    struct dock_follow_candidate ties[] = {
        { .wid = 301, .sid = 1, .frame = CGRectMake(0, 0, 400, 400), .ordered = 1, .is_real = true, .is_standard = false, .is_root = true },
        { .wid = 302, .sid = 2, .frame = CGRectMake(0, 0, 400, 400), .ordered = 1, .is_real = true, .is_standard = true, .is_root = true },
    };
    TEST_CHECK(dock_follow_select_candidate(ties, 2, 0, 0), 1);
})

TEST_FUNC(dock_follow_switch_decisions, {
    uint64_t ms = NSEC_PER_MSEC;
    TEST_CHECK(dock_follow_should_switch(0, false, false, true, 1000 * ms, 0, 1140 * ms), false);
    TEST_CHECK(dock_follow_should_switch(5, true, false, true, 1000 * ms, 0, 1140 * ms), false);
    TEST_CHECK(dock_follow_should_switch(5, false, true, true, 1000 * ms, 0, 1140 * ms), false);

    // Dock click switches inactive spaces on same/other display unless manual switch happened after click.
    TEST_CHECK(dock_follow_should_switch(5, false, false, true, 1000 * ms, 900 * ms, 1140 * ms), true);
    TEST_CHECK(dock_follow_should_switch(5, false, false, true, 1000 * ms, 1050 * ms, 1140 * ms), false);

    // Non-Dock activation suppresses bounce within 700ms of manual space switch.
    TEST_CHECK(dock_follow_should_switch(5, false, false, false, 1500 * ms, 1000 * ms, 1500 * ms), false);
    TEST_CHECK(dock_follow_should_switch(5, false, false, false, 1700 * ms, 1000 * ms, 1700 * ms), false);
    TEST_CHECK(dock_follow_should_switch(5, false, false, false, 1701 * ms, 1000 * ms, 1701 * ms), true);
    TEST_CHECK(dock_follow_should_switch(5, false, false, false, 100 * ms, 0, 100 * ms), true);
})

TEST_FUNC(desktop_controls_omarchy_ergonomics_and_filters, {
    input_test_begin();
    test_desktop_displays = @[
        @{@"index": @1, @"has-focus": @YES, @"frame": @{@"x": @-1000000, @"y": @-1000000, @"w": @3000000, @"h": @3000000}}
    ];
    test_desktop_request_hook = opt_test_hook;

    // 1. Caps+Arrows fallback on failure vs no fallback on success.
    opt_test_fail_mode = 0;
    opt_press_key(124, 0, false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--focus", @"east"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"display", @"--focus", @"east"]]), false);

    [test_desktop_requests removeAllObjects];
    opt_test_fail_mode = 1;
    opt_press_key(124, 0, false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--focus", @"east"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"display", @"--focus", @"east"]]), true);

    // 2. Caps+Shift+Arrows swap -> display move + focus fallback.
    [test_desktop_requests removeAllObjects];
    opt_test_fail_mode = 2;
    opt_press_key(124, kCGEventFlagMaskShift, false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--swap", @"east"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--display", @"east"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"display", @"--focus", @"east"]]), true);

    // 3. Single-IPC space selectors (ZERO query --spaces / query --displays round-trips).
    [test_desktop_requests removeAllObjects];
    opt_test_fail_mode = 0;
    opt_press_key(20, kCGEventFlagMaskAlternate, false); // key 20 = '3' -> global:3
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"global:3"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--displays"]]), false);

    // Caps+2 uses local:2 single IPC.
    [test_desktop_requests removeAllObjects];
    opt_press_key(19, 0, false); // key 19 = '2'
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"local:2"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--displays"]]), false);

    // Caps+Shift+2 moves window to local:2 and follows with space --focus local:2.
    [test_desktop_requests removeAllObjects];
    opt_press_key(19, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 2);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--space", @"local:2"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"local:2"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);

    // Caps+Shift+Option+2 remains silent local send (no space --focus).
    [test_desktop_requests removeAllObjects];
    opt_press_key(19, kCGEventFlagMaskShift | kCGEventFlagMaskAlternate, false);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--space", @"local:2"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"local:2"]]), false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);

    // Caps+Tab / Caps+Shift+Tab use local.next / local.prev single IPC.
    [test_desktop_requests removeAllObjects];
    opt_press_key(48, 0, false);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"local.next"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--displays"]]), false);

    [test_desktop_requests removeAllObjects];
    opt_press_key(48, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"local.prev"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query", @"--spaces"]]), false);

    // 4. Caps+` (keycode 50, unmodified) jumps to recent space; modified does not.
    [test_desktop_requests removeAllObjects];
    opt_press_key(50, 0, false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"recent"]]), true);
    [test_desktop_requests removeAllObjects];
    opt_press_key(50, kCGEventFlagMaskShift, false);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"space", @"--focus", @"recent"]]), false);

    // 5. Autorepeat filtering: blocks Caps+1 and Caps+Shift+Arrows, allows Caps+=, Caps+[, Caps+Arrows.
    CGEventRef caps_down = input_key(kCGEventKeyDown, 79);
    CGEventRef caps_up = input_key(kCGEventKeyUp, 79);
    dc_keyboard(NULL, kCGEventKeyDown, caps_down, NULL);

    [test_desktop_requests removeAllObjects];
    CGEventRef d1 = input_key(kCGEventKeyDown, 18);
    CGEventRef r1 = input_key(kCGEventKeyDown, 18);
    CGEventSetIntegerValueField(r1, kCGKeyboardEventAutorepeat, 1);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, d1, NULL) == NULL, true);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, r1, NULL) == NULL, true);
    int focus_count = 0;
    for (NSArray *req in test_desktop_requests) if ([req isEqual:@[@"space", @"--focus", @"local:1"]]) ++focus_count;
    TEST_CHECK(focus_count, 1);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    CFRelease(d1); CFRelease(r1);

    [test_desktop_requests removeAllObjects];
    CGEventRef req_arrow = input_key(kCGEventKeyDown, 124);
    CGEventSetIntegerValueField(req_arrow, kCGKeyboardEventAutorepeat, 1);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, req_arrow, NULL) == NULL, true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--focus", @"east"]]), true);
    CFRelease(req_arrow);

    [test_desktop_requests removeAllObjects];
    CGEventRef req_stack = input_key(kCGEventKeyDown, 33);
    CGEventSetIntegerValueField(req_stack, kCGKeyboardEventAutorepeat, 1);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, req_stack, NULL) == NULL, true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--focus", @"stack.prev"]]), true);
    CFRelease(req_stack);

    [test_desktop_requests removeAllObjects];
    CGEventRef req_swap = input_key(kCGEventKeyDown, 124);
    CGEventSetFlags(req_swap, kCGEventFlagMaskShift);
    CGEventSetIntegerValueField(req_swap, kCGKeyboardEventAutorepeat, 1);
    dc_keyboard(NULL, kCGEventKeyDown, req_swap, NULL);
    TEST_CHECK((int)test_desktop_requests.count, 0);
    CFRelease(req_swap);

    dc_keyboard(NULL, kCGEventKeyUp, caps_up, NULL);
    CFRelease(caps_down); CFRelease(caps_up);

    // 6. Nil / malformed actions.json safety.
    TEST_CHECK(dc_action_from_data(nil, @"terminal") == nil, true);
    TEST_CHECK(dc_action_from_data([@"{" dataUsingEncoding:NSUTF8StringEncoding], @"terminal") == nil, true);
    TEST_CHECK(dc_action_from_data([@"[]" dataUsingEncoding:NSUTF8StringEncoding], @"terminal") == nil, true);

    test_desktop_request_hook = NULL;
    opt_test_fail_mode = 0;
    test_desktop_displays = nil;
    test_dispatch_inline = false;
})

TEST_FUNC(view_remove_window_node_cleans_feedback_uaf, {
    struct table saved_feedback = g_window_manager.insert_feedback;
    struct window_node *saved_mouse_feedback = g_mouse_state.feedback_node;
    struct space_manager saved_sm = g_space_manager;

    table_init(&g_window_manager.insert_feedback, 16, hash_wm, compare_wm);
    g_space_manager.window_zoom_persist = false;
    g_space_manager.auto_balance = SPLIT_NONE;

    struct window_node *parent = calloc(1, sizeof(*parent));
    struct window_node *node = calloc(1, sizeof(*node));
    struct window_node *child = calloc(1, sizeof(*child));
    struct view view = { .root = parent, .layout = VIEW_BSP };

    parent->view = node->view = child->view = &view;
    parent->left = node;
    parent->right = child;
    parent->area = (struct area){ 0, 0, 1200, 800 };
    node->parent = parent;
    child->parent = parent;

    node->window_list[0] = 11;
    node->window_order[0] = 11;
    node->window_count = 1;

    child->window_list[0] = 22;
    child->window_order[0] = 22;
    child->window_count = 1;
    child->insert_dir = DIR_EAST;
    child->split = SPLIT_Y;
    child->child = CHILD_SECOND;
    child->feedback_window.id = 999;

    table_add(&g_window_manager.insert_feedback, &child->window_order[0], child);
    g_mouse_state.feedback_node = child;

    struct window rm = { .id = 11 };
    struct window_node *remaining = view_remove_window_node(&view, &rm);
    TEST_CHECK(remaining == parent, true);
    TEST_CHECK(g_mouse_state.feedback_node == parent, true);
    TEST_CHECK(table_find(&g_window_manager.insert_feedback, &parent->window_order[0]) == NULL, true);
    TEST_CHECK(parent->insert_dir, DIR_EAST);
    TEST_CHECK(parent->window_order[0], 22);

    g_mouse_state.feedback_node = NULL;
    table_free(&g_window_manager.insert_feedback);
    free(parent);
    g_window_manager.insert_feedback = saved_feedback;
    g_mouse_state.feedback_node = saved_mouse_feedback;
    g_space_manager = saved_sm;
})

TEST_FUNC(spaces_query_empty_displays_valid_json, {
    if (!g_temp_storage.memory) ts_init(KILOBYTES(256));
    ts_reset();

    int saved_conn = g_connection;
    g_connection = SLSMainConnectionID();
    bool saved_did_begin = g_space_manager.did_begin;
    struct table saved_views = g_space_manager.view;
    table_init(&g_space_manager.view, 8, hash_view, compare_view);
    g_space_manager.did_begin = false;

    test_fake_displays[0] = CGMainDisplayID();
    test_fake_displays[1] = 0xDEAD0002u;
    test_fake_display_count = 2;

    char *json = NULL; size_t size = 0;
    FILE *out = open_memstream(&json, &size);
    TEST_CHECK(space_manager_query_spaces_for_displays(out, 0), true);
    fclose(out);
    test_fake_display_count = 0;

    NSData *data = [NSData dataWithBytes:json length:size];
    NSError *err = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    TEST_CHECK([parsed isKindOfClass:[NSArray class]], true);
    TEST_CHECK(err == nil, true);
    free(json);
    ts_reset();

    // Also test a valid view on display 0 followed by 0-space display 1.
    uint64_t sid = display_space_id(CGMainDisplayID());
    struct window_node fake_root = {0};
    struct view fake_view = { .sid = sid, .layout = VIEW_BSP, .uuid = CFSTR("test-space-uuid"), .root = &fake_root };
    if (sid) table_add(&g_space_manager.view, &sid, &fake_view);
    test_fake_display_count = 2;
    json = NULL; size = 0;
    out = open_memstream(&json, &size);
    TEST_CHECK(space_manager_query_spaces_for_displays(out, SPACE_PROPERTY_ID | SPACE_PROPERTY_UUID), true);
    fclose(out);
    test_fake_display_count = 0;
    data = [NSData dataWithBytes:json length:size];
    err = nil;
    parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    TEST_CHECK([parsed isKindOfClass:[NSArray class]], true);
    TEST_CHECK(err == nil, true);
    if (sid) TEST_CHECK([(NSArray *)parsed count] >= 1, true);
    free(json);
    ts_reset();

    // Test single display with unresolved views produces valid empty JSON array.
    table_free(&g_space_manager.view);
    table_init(&g_space_manager.view, 8, hash_view, compare_view);
    json = NULL; size = 0;
    out = open_memstream(&json, &size);
    space_manager_query_spaces_for_display(out, CGMainDisplayID(), 0);
    fclose(out);
    data = [NSData dataWithBytes:json length:size];
    err = nil;
    parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    TEST_CHECK([parsed isKindOfClass:[NSArray class]], true);
    TEST_CHECK(err == nil, true);
    free(json);
    ts_reset();

    table_free(&g_space_manager.view);
    g_space_manager.view = saved_views;
    g_space_manager.did_begin = saved_did_begin;
    g_connection = saved_conn;
})

TEST_FUNC(red_close_chrome_bounds_and_phantom_windows, {
    CGRect frame = CGRectMake(100, 40, 1200, 800);
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(120, 60)), true);   // Left traffic light
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(1280, 60)), true);  // Right RTL corner
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(220, 88)), true);   // Exact boundary (120, 48)
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(600, 60)), false);  // Middle tab bar
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(221, 60)), false);  // Outside X bound
    TEST_CHECK(red_close_in_chrome_bounds(frame, CGPointMake(120, 89)), false);  // Below Y bound (49px)

    // Ordered-out non-minimized phantom window does not block quit.
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 500, true, 0, false), false);
    // Minimized window blocks quit even when ordered out.
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 500, true, 0, true), true);
    // Ordered-in window on another Space blocks quit.
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 500, true, 1, false), true);
    // Query error (-1) preserves app.
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 500, true, -1, false), true);
    // Clicked window itself, other PID, or non-standard window ignored.
    TEST_CHECK(red_close_other_window_blocks_quit(10, 10, 500, 500, true, 1, false), false);
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 501, true, 1, false), false);
    TEST_CHECK(red_close_other_window_blocks_quit(10, 20, 500, 500, false, 1, false), false);
})

TEST_FUNC(workspace_macos_version_checks_27_plus, {
    long saved_major = _workspace_macos_major;
    long saved_minor = _workspace_macos_minor;

    _workspace_macos_major = 27;
    _workspace_macos_minor = 2;
    TEST_CHECK(workspace_macos_version_at_least(12, 0), true);
    TEST_CHECK(workspace_macos_version_at_least(13, 0), true);
    TEST_CHECK(workspace_macos_version_at_least(15, 0), true);
    TEST_CHECK(workspace_macos_version_at_least(26, 0), true);
    TEST_CHECK(workspace_macos_version_at_least(27, 0), true);
    TEST_CHECK(workspace_macos_version_at_least(27, 2), true);
    TEST_CHECK(workspace_macos_version_at_least(27, 3), false);
    TEST_CHECK(workspace_macos_version_at_least(28, 0), false);

    _workspace_macos_major = 14;
    _workspace_macos_minor = 5;
    TEST_CHECK(workspace_macos_version_at_least(14, 5), true);
    TEST_CHECK(workspace_macos_version_at_least(14, 6), false);
    TEST_CHECK(workspace_macos_version_at_least(15, 0), false);

    _workspace_macos_major = saved_major;
    _workspace_macos_minor = saved_minor;
})

static int opt_max_frontier_len(struct minimum_choices *c)
{
    if (!c) return 0;
    int m = buf_len(c->items);
    int l = opt_max_frontier_len(c->left);
    int r = opt_max_frontier_len(c->right);
    if (l > m) m = l;
    if (r > m) m = r;
    return m;
}

TEST_FUNC(minimum_frontier_cap_and_clamp_guard, {
    struct table saved_windows = g_window_manager.window;
    table_init(&g_window_manager.window, 64, hash_wm, compare_wm);
    g_space_manager.split_ratio = 0.5f;
    g_space_manager.split_type = SPLIT_AUTO;

    struct window wins[32] = {0};
    struct window_node leaves[32] = {0};
    for (int i = 0; i < 32; ++i) {
        wins[i].id = (uint32_t)(i + 1);
        wins[i].minimum_size = CGSizeMake(100 + i * 11, 600 - i * 12);
        table_add(&g_window_manager.window, &wins[i].id, &wins[i]);
        leaves[i].window_list[0] = wins[i].id;
        leaves[i].window_count = 1;
    }
    struct window_node lvl1[16] = {0}, lvl2[8] = {0}, lvl3[4] = {0}, lvl4[2] = {0}, root = {0};
    for (int i = 0; i < 16; ++i) { lvl1[i].left = &leaves[2*i]; lvl1[i].right = &leaves[2*i+1]; lvl1[i].ratio = .5f; lvl1[i].split = SPLIT_Y; leaves[2*i].parent = leaves[2*i+1].parent = &lvl1[i]; }
    for (int i = 0; i < 8; ++i)  { lvl2[i].left = &lvl1[2*i];   lvl2[i].right = &lvl1[2*i+1];   lvl2[i].ratio = .5f; lvl2[i].split = SPLIT_X; lvl1[2*i].parent = lvl1[2*i+1].parent = &lvl2[i]; }
    for (int i = 0; i < 4; ++i)  { lvl3[i].left = &lvl2[2*i];   lvl3[i].right = &lvl2[2*i+1];   lvl3[i].ratio = .5f; lvl3[i].split = SPLIT_Y; lvl2[2*i].parent = lvl2[2*i+1].parent = &lvl3[i]; }
    for (int i = 0; i < 2; ++i)  { lvl4[i].left = &lvl3[2*i];   lvl4[i].right = &lvl3[2*i+1];   lvl4[i].ratio = .5f; lvl4[i].split = SPLIT_X; lvl3[2*i].parent = lvl3[2*i+1].parent = &lvl4[i]; }
    root.left = &lvl4[0]; root.right = &lvl4[1]; root.ratio = .5f; root.split = SPLIT_Y;
    root.area = (struct area){0, 0, 2560, 1440};
    lvl4[0].parent = lvl4[1].parent = &root;
    struct view view = { .root = &root, .layout = VIEW_BSP, .window_gap = 8, .flags = VIEW_ENABLE_GAP };
    struct minimum_choices *choices = minimum_choices_build(&view, &root);
    TEST_CHECK(opt_max_frontier_len(choices) <= 32, true);
    minimum_choices_free(choices);

    // Fractional clamp boundary: ceilf(50.4) > floorf(100 - 49.6) yet 50.4 + 49.6 <= 100.
    struct window_node a = {0}, b = {0}, split_node = { .area = {0, 0, 100, 100}, .left = &a, .right = &b, .ratio = .5f };
    struct view split_view = { .root = &split_node, .layout = VIEW_BSP };
    minimum_split_areas(&split_view, &split_node, SPLIT_Y, CGSizeMake(50.4f, 50.0f), CGSizeMake(49.6f, 50.0f));
    TEST_CHECK(a.area.w >= 50.4f && b.area.w >= 49.6f, true);

    // Over-constrained fallback never emits negative dimensions.
    minimum_split_areas(&split_view, &split_node, SPLIT_Y, CGSizeMake(80.0f, 50.0f), CGSizeMake(80.0f, 50.0f));
    TEST_CHECK(a.area.w >= 0.0f && b.area.w >= 0.0f, true);

    table_free(&g_window_manager.window);
    g_window_manager.window = saved_windows;
})

TEST_FUNC(event_signal_env_and_settle_guards, {
    struct event_signal es = {0};
    es.arg_name[0] = "YABAI_SPACE_ID";
    es.arg_name[1] = "YABAI_WINDOW_ID";
    TEST_CHECK(event_signal_env_collides("YABAI_SPACE_ID=42", &es), true);
    TEST_CHECK(event_signal_env_collides("YABAI_WINDOW_ID=7", &es), true);
    TEST_CHECK(event_signal_env_collides("YABAI_SPACE_ID_EXTRA=42", &es), false);
    TEST_CHECK(event_signal_env_collides("PATH=/usr/bin", &es), false);

    // Stale SPACE_FOCUS_SETTLE generation aborts cleanly and frees context.
    struct space_focus_settle_ctx *ctx = calloc(1, sizeof(*ctx));
    ctx->did = 1;
    ctx->sid = 1;
    ctx->gen = space_manager_current_switch_gen() + 999;
    EVENT_HANDLER_SPACE_FOCUS_SETTLE(ctx, 0);

    // Invalid display ID serializes valid JSON with sanitized 0.0 frame and empty spaces.
    if (!g_temp_storage.memory) ts_init(KILOBYTES(256));
    ts_reset();
    char *json = NULL; size_t size = 0;
    FILE *out = open_memstream(&json, &size);
    display_serialize(out, 0xDEAD0002u, DISPLAY_PROPERTY_FRAME | DISPLAY_PROPERTY_SPACES);
    fclose(out);
    NSData *data = [NSData dataWithBytes:json length:size];
    NSError *err = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    TEST_CHECK([parsed isKindOfClass:[NSDictionary class]], true);
    TEST_CHECK(err == nil, true);
    free(json);
    ts_reset();
})

TEST_FUNC(mt_fast_flick_forwards_lift_and_resets, {
    bool saved_inline = test_dispatch_inline;
    int saved_dispatches = test_dispatches;
    test_dispatch_inline = false;

    dc_move_cancel();
    TEST_CHECK(dc_mt_should_forward(0, 1), false);
    TEST_CHECK(dc_mt_should_forward(0, 2), false);
    TEST_CHECK(dc_mt_should_forward(0, 3), false);
    TEST_CHECK(dc_mt_should_forward(0, 4), false);

    char fingers[3 * 96] = {0};
    for (int i = 0; i < 3; ++i) {
        int state = 4;
        float px = 0.25f, py = 0.35f;
        memcpy(fingers + i * 96 + 20, &state, 4);
        memcpy(fingers + i * 96 + 32, &px, 4);
        memcpy(fingers + i * 96 + 36, &py, 4);
    }

    atomic_store_explicit(&dc_option_held, true, memory_order_release);
    int before = test_dispatches;
    dc_mt_frame(NULL, fingers, 3, 0.0, 1, (void *)(uintptr_t)0);
    TEST_CHECK(test_dispatches == before + 1, true);
    TEST_CHECK(atomic_load_explicit(&dc_mt_forwarded[0], memory_order_acquire), true);

    // Immediate lift before main queue drains must still be forwarded so gesture resets.
    dc_mt_frame(NULL, NULL, 0, 0.01, 2, (void *)(uintptr_t)0);
    TEST_CHECK(test_dispatches == before + 2, true);
    TEST_CHECK(atomic_load_explicit(&dc_mt_forwarded[0], memory_order_acquire), false);

    enum desktop_gesture_action a1 = desktop_gesture_update(&dc_gesture[0], 3, true, 0.25f, 0.35f);
    enum desktop_gesture_action a2 = desktop_gesture_update(&dc_gesture[0], 0, true, 0.25f, 0.35f);
    TEST_CHECK((int)a1, (int)DESKTOP_GESTURE_MOVE_BEGIN);
    TEST_CHECK((int)a2, (int)DESKTOP_GESTURE_MOVE_END);
    TEST_CHECK(!dc_gesture[0].moving && !dc_gesture[0].blocked && dc_gesture[0].fingers == 0, true);

    // Releasing Option before lifting still forwards move-end and lift frames, then stops.
    atomic_store_explicit(&dc_option_held, true, memory_order_release);
    TEST_CHECK(dc_mt_should_forward(1, 3), true);
    atomic_store_explicit(&dc_option_held, false, memory_order_release);
    TEST_CHECK(dc_mt_should_forward(1, 3), true);
    TEST_CHECK(dc_mt_should_forward(1, 0), true);
    TEST_CHECK(dc_mt_should_forward(1, 3), false);

    dc_move_cancel();
    test_dispatches = saved_dispatches;
    test_dispatch_inline = saved_inline;
})

TEST_FUNC(space_switch_deadline_and_same_sid_supersede, {
    TEST_CHECK((int)space_manager_evaluate_request(42, 42, true, 1, 9, 9, 99), (int)SPACE_SWITCH_ALREADY_ACTIVE);
    TEST_CHECK((int)space_manager_evaluate_request(41, 42, true, 1, 2, 2, 42), (int)SPACE_SWITCH_DEFER_SAME_SID);
    TEST_CHECK((int)space_manager_evaluate_request(41, 42, false, 1, 2, 2, 42), (int)SPACE_SWITCH_ABORT);
    TEST_CHECK((int)space_manager_evaluate_request(41, 42, true, 1, 2, 2, 43), (int)SPACE_SWITCH_ABORT);
    TEST_CHECK((int)space_manager_evaluate_request(41, 42, true, 1, 2, 1, 42), (int)SPACE_SWITCH_PROCEED);
    TEST_CHECK((int)space_manager_evaluate_request(41, 42, false, 1, 2, 1, 42), (int)SPACE_SWITCH_ABORT);

    space_manager_record_display_gen(0x77001u, 11ULL, 501ULL);
    space_manager_record_display_gen(0x77002u, 22ULL, 502ULL);
    uint64_t gen1 = 0, sid1 = 0, gen2 = 0, sid2 = 0;
    space_manager_get_display_latest(0x77001u, &gen1, &sid1);
    space_manager_get_display_latest(0x77002u, &gen2, &sid2);
    TEST_CHECK(gen1 == 11ULL && sid1 == 501ULL, true);
    TEST_CHECK(gen2 == 22ULL && sid2 == 502ULL, true);
})

TEST_FUNC(display_empty_space_focus_needs_click, {
    TEST_CHECK(display_manager_empty_space_needs_click(10, 20, 2, 2), true);
    TEST_CHECK(display_manager_empty_space_needs_click(20, 20, 1, 2), true);
    TEST_CHECK(display_manager_empty_space_needs_click(20, 20, 2, 2), false);
})

TEST_FUNC(dock_follow_magnification_hit_rects, {
    TEST_CHECK(CGRectIsEmpty(dock_follow_expanded_dock_rect(CGRectZero, DOCK_ORIENTATION_BOTTOM)), true);

    CGRect bottom = dock_follow_expanded_dock_rect(CGRectMake(100, 960, 800, 40), DOCK_ORIENTATION_BOTTOM);
    TEST_CHECK(CGRectEqualToRect(bottom, CGRectMake(76, 912, 848, 96)), true);

    CGRect left = dock_follow_expanded_dock_rect(CGRectMake(0, 100, 40, 800), DOCK_ORIENTATION_LEFT);
    TEST_CHECK(CGRectEqualToRect(left, CGRectMake(-8, 76, 96, 848)), true);

    CGRect right = dock_follow_expanded_dock_rect(CGRectMake(1880, 100, 40, 800), DOCK_ORIENTATION_RIGHT);
    TEST_CHECK(CGRectEqualToRect(right, CGRectMake(1832, 76, 96, 848)), true);
})

static bool opt_parse_space_sel_case(const char *arg, bool optional, bool with_rsp, struct selector *out, char **err_out)
{
    char buf[128] = {0};
    size_t len = strlen(arg);
    if (len + 2 >= sizeof(buf)) return false;
    memcpy(buf, arg, len + 1);
    char *cursor = buf;
    char *err = NULL;
    size_t err_size = 0;
    FILE *rsp = with_rsp ? open_memstream(&err, &err_size) : NULL;
    *out = parse_space_selector(rsp, &cursor, 999, optional);
    if (rsp) fclose(rsp);
    if (err_out) *err_out = err;
    else free(err);
    return err_size > 0;
}

TEST_FUNC(space_selector_regular_slot_and_step, {
    uint64_t sids[] = { 10, 20, 30, 40 };
    bool fs[] = { false, true, false, false };

    // Slot selection skips fullscreen spaces and handles bounds cleanly.
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, 1) == 10, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, 2) == 30, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, 3) == 40, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, 4) == 0, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, 0) == 0, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 4, -1) == 0, true);
    TEST_CHECK(space_manager_select_regular_slot(NULL, fs, 4, 1) == 0, true);
    TEST_CHECK(space_manager_select_regular_slot(sids, fs, 0, 1) == 0, true);

    bool all_fs[] = { true, true };
    TEST_CHECK(space_manager_select_regular_slot(sids, all_fs, 2, 1) == 0, true);

    // Step selection wraps around regular spaces and skips fullscreen spaces.
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 10, false) == 30, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 10, true) == 40, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 30, false) == 40, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 30, true) == 10, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 40, false) == 10, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 40, true) == 30, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 20, false) == 0, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 4, 999, false) == 0, true);
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 2, 10, false) == 0, true); // < 2 regular spaces
    TEST_CHECK(space_manager_select_regular_step(sids, fs, 1, 10, false) == 0, true);

    // parse_space_selector fails closed (did_parse == true && sid == 0) on malformed local/global selectors
    // under both optional=true (rsp=NULL, e.g. handle_domain_space) and optional=false (daemon_fail).
    const char *malformed[] = { "local:0", "local:abc", "local:2x", "global:-1", "local:", "global:0", "local:100", "global:1a" };
    for (int i = 0; i < array_count(malformed); ++i) {
        struct selector sel_opt = {0};
        TEST_CHECK(opt_parse_space_sel_case(malformed[i], true, false, &sel_opt, NULL), false);
        TEST_CHECK(sel_opt.did_parse, true);
        TEST_CHECK(sel_opt.sid == 0, true);

        struct selector sel = {0};
        char *err = NULL;
        bool has_err = opt_parse_space_sel_case(malformed[i], false, true, &sel, &err);
        TEST_CHECK(sel.did_parse, true);
        TEST_CHECK(sel.sid == 0, true);
        TEST_CHECK(has_err, true);
        TEST_CHECK(err && strstr(err, "not a valid option for SPACE_SEL") != NULL, true);
        free(err);
    }

    // Non-selector command tokens under optional=true still yield did_parse=false for command dispatch.
    struct selector cmd_sel = {0};
    TEST_CHECK(opt_parse_space_sel_case("--destroy", true, false, &cmd_sel, NULL), false);
    TEST_CHECK(cmd_sel.did_parse, false);

    // Valid syntax with no backing spaces reports a clear daemon_fail error.
    int saved_conn = g_connection;
    g_connection = 0;
    const char *missing[] = { "local:1", "global:1", "local.next", "local.prev" };
    for (int i = 0; i < array_count(missing); ++i) {
        struct selector sel = {0};
        char *err = NULL;
        bool has_err = opt_parse_space_sel_case(missing[i], false, true, &sel, &err);
        TEST_CHECK(sel.did_parse, true);
        TEST_CHECK(sel.sid == 0, true);
        TEST_CHECK(has_err, true);
        TEST_CHECK(err && strstr(err, "could not locate") != NULL, true);
        free(err);
    }
    g_connection = saved_conn;
})

TEST_FUNC(dock_follow_async_dispatch_guards, {
    char saved_controls[64] = {0};
    char saved_follow[64] = {0};
    const char *env_controls = getenv("YABAI_DESKTOP_CONTROLS");
    const char *env_follow = getenv("YABAI_DESKTOP_DOCK_FOLLOW");
    bool had_controls = env_controls != NULL;
    bool had_follow = env_follow != NULL;
    if (had_controls) snprintf(saved_controls, sizeof(saved_controls), "%s", env_controls);
    if (had_follow) snprintf(saved_follow, sizeof(saved_follow), "%s", env_follow);

    bool saved_inline = test_dispatch_inline;
    int saved_dispatches = test_dispatches;

    setenv("YABAI_DESKTOP_CONTROLS", "1", 1);
    setenv("YABAI_DESKTOP_DOCK_FOLLOW", "1", 1);

    test_dispatch_inline = true;
    dock_follow_mouse_reset();
    test_dispatch_inline = false;

    int before = test_dispatches;
    CGEventRef up_event = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, CGPointMake(100, 100), kCGMouseButtonLeft);
    CGEventRef down_mod = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, CGPointMake(100, 100), kCGMouseButtonLeft);
    CGEventSetFlags(down_mod, kCGEventFlagMaskShift);
    CGEventRef down_out = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, CGPointMake(-99999, -99999), kCGMouseButtonLeft);

    // 1. mouse_up with no prior in-dock mouse_down dispatches 0 blocks.
    dock_follow_mouse_up(CGPointMake(100, 100), up_event);
    TEST_CHECK(test_dispatches, before);

    // 2. Modified mouse_down and out-of-dock mouse_down dispatch 0 blocks and keep g_dock_down_dispatched false.
    dock_follow_mouse_down(CGPointMake(100, 100), down_mod);
    TEST_CHECK(test_dispatches, before);
    TEST_CHECK(atomic_load_explicit(&g_dock_down_dispatched, memory_order_acquire), false);
    dock_follow_mouse_up(CGPointMake(100, 100), up_event);
    TEST_CHECK(test_dispatches, before);

    dock_follow_mouse_down(CGPointMake(-99999, -99999), down_out);
    TEST_CHECK(test_dispatches, before);
    TEST_CHECK(atomic_load_explicit(&g_dock_down_dispatched, memory_order_acquire), false);
    dock_follow_mouse_up(CGPointMake(-99999, -99999), up_event);
    TEST_CHECK(test_dispatches, before);

    // 3. Stale generation check behaves cleanly when reset/superseded.
    TEST_CHECK(dock_follow_click_gen_is_current(0), false);
    uint64_t gen1 = atomic_fetch_add_explicit(&g_dock_click_gen, 1, memory_order_acq_rel) + 1;
    TEST_CHECK(dock_follow_click_gen_is_current(gen1), true);
    atomic_store_explicit(&g_dock_down_dispatched, true, memory_order_release);
    dock_follow_mouse_reset();
    TEST_CHECK(dock_follow_click_gen_is_current(gen1), false);
    TEST_CHECK(atomic_load_explicit(&g_dock_down_dispatched, memory_order_acquire), false);
    TEST_CHECK(test_dispatches, before + 1);
    dock_follow_mouse_reset();
    TEST_CHECK(test_dispatches, before + 1);

    // 4. Atomic pending pid/deadline cross-thread fields behave cleanly.
    atomic_store_explicit(&g_dock_pending_pid, (pid_t)4321, memory_order_release);
    atomic_store_explicit(&g_dock_pending_until_ns, 999999ULL, memory_order_release);
    TEST_CHECK((int)atomic_load_explicit(&g_dock_pending_pid, memory_order_acquire), 4321);
    TEST_CHECK(atomic_load_explicit(&g_dock_pending_until_ns, memory_order_acquire) == 999999ULL, true);
    atomic_store_explicit(&g_dock_pending_pid, 0, memory_order_release);
    atomic_store_explicit(&g_dock_pending_until_ns, 0, memory_order_release);

    CFRelease(up_event);
    CFRelease(down_mod);
    CFRelease(down_out);

    test_dispatch_inline = true;
    dock_follow_mouse_reset();
    test_dispatch_inline = saved_inline;
    test_dispatches = saved_dispatches;
    if (had_controls) setenv("YABAI_DESKTOP_CONTROLS", saved_controls, 1); else unsetenv("YABAI_DESKTOP_CONTROLS");
    if (had_follow) setenv("YABAI_DESKTOP_DOCK_FOLLOW", saved_follow, 1); else unsetenv("YABAI_DESKTOP_DOCK_FOLLOW");
})

TEST_FUNC(scratchpad_sip_action_and_keys, {
    // 1. Pure SIP scratchpad state transitions (forced modes 1/2/3 and auto mode 0).
    TEST_CHECK((int)window_manager_scratchpad_sip_action(false, false, 1), (int)SCRATCHPAD_SIP_HIDE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  true,  1), (int)SCRATCHPAD_SIP_HIDE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(false, false, 2), (int)SCRATCHPAD_SIP_SHOW_HERE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  false, 2), (int)SCRATCHPAD_SIP_SHOW_HERE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  false, 3), (int)SCRATCHPAD_SIP_MOVE_AND_SHOW);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  true,  3), (int)SCRATCHPAD_SIP_MOVE_AND_SHOW);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  false, 0), (int)SCRATCHPAD_SIP_HIDE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(true,  true,  0), (int)SCRATCHPAD_SIP_SHOW_HERE);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(false, false, 0), (int)SCRATCHPAD_SIP_MOVE_AND_SHOW);
    TEST_CHECK((int)window_manager_scratchpad_sip_action(false, true,  0), (int)SCRATCHPAD_SIP_MOVE_AND_SHOW);

    input_test_begin();
    test_desktop_request_hook = opt_test_hook;
    opt_test_fail_mode = 0;

    // 2. Caps+S toggles "quick"; Caps+Option/Control/Command+S are ignored.
    opt_press_key(1, 0, false);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window", @"--toggle", @"quick"]]), true);

    [test_desktop_requests removeAllObjects];
    opt_press_key(1, kCGEventFlagMaskAlternate, false);
    opt_press_key(1, kCGEventFlagMaskControl, false);
    opt_press_key(1, kCGEventFlagMaskCommand, false);
    TEST_CHECK((int)test_desktop_requests.count, 0);

    // 3. Caps+Shift+S unpins when already pinned as "quick".
    [test_desktop_requests removeAllObjects];
    test_desktop_window = @{@"id": @42, @"scratchpad": @"quick"};
    opt_press_key(1, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 2);
    TEST_CHECK(([test_desktop_requests[0] isEqual:@[@"query", @"--windows", @"--window"]]), true);
    TEST_CHECK(([test_desktop_requests[1] isEqual:@[@"window", @"42", @"--scratchpad"]]), true);

    // 4. Caps+Shift+S pins as "quick" and applies centered 8:8:1:1:6:6 grid.
    [test_desktop_requests removeAllObjects];
    test_desktop_window = @{@"id": @42, @"scratchpad": @""};
    opt_press_key(1, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 3);
    TEST_CHECK(([test_desktop_requests[0] isEqual:@[@"query", @"--windows", @"--window"]]), true);
    TEST_CHECK(([test_desktop_requests[1] isEqual:@[@"window", @"42", @"--scratchpad", @"quick"]]), true);
    TEST_CHECK(([test_desktop_requests[2] isEqual:@[@"window", @"42", @"--grid", @"8:8:1:1:6:6"]]), true);

    // 5. Caps+Shift+S reassigns "quick" when another window (@19) currently owns it.
    [test_desktop_requests removeAllObjects];
    opt_test_fail_mode = 3;
    test_desktop_window = @{@"id": @42, @"scratchpad": @""};
    opt_test_windows_list = @[@{@"id": @19, @"scratchpad": @"quick"}, @{@"id": @42, @"scratchpad": @""}];
    opt_press_key(1, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 6);
    TEST_CHECK(([test_desktop_requests[0] isEqual:@[@"query", @"--windows", @"--window"]]), true);
    TEST_CHECK(([test_desktop_requests[1] isEqual:@[@"window", @"42", @"--scratchpad", @"quick"]]), true);
    TEST_CHECK(([test_desktop_requests[2] isEqual:@[@"query", @"--windows"]]), true);
    TEST_CHECK(([test_desktop_requests[3] isEqual:@[@"window", @"19", @"--scratchpad"]]), true);
    TEST_CHECK(([test_desktop_requests[4] isEqual:@[@"window", @"42", @"--scratchpad", @"quick"]]), true);
    TEST_CHECK(([test_desktop_requests[5] isEqual:@[@"window", @"42", @"--grid", @"8:8:1:1:6:6"]]), true);

    // 6. Caps+Shift+S with no focused window exits cleanly.
    [test_desktop_requests removeAllObjects];
    test_desktop_window = nil;
    opt_press_key(1, kCGEventFlagMaskShift, false);
    TEST_CHECK((int)test_desktop_requests.count, 1);

    // 7. Autorepeat blocks repeated Caps+S and Caps+Shift+S invocations.
    [test_desktop_requests removeAllObjects];
    CGEventRef caps_down = input_key(kCGEventKeyDown, 79);
    CGEventRef caps_up = input_key(kCGEventKeyUp, 79);
    CGEventRef s_down = input_key(kCGEventKeyDown, 1);
    CGEventRef s_rep = input_key(kCGEventKeyDown, 1);
    CGEventRef s_up = input_key(kCGEventKeyUp, 1);
    CGEventSetIntegerValueField(s_rep, kCGKeyboardEventAutorepeat, 1);
    dc_keyboard(NULL, kCGEventKeyDown, caps_down, NULL);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, s_down, NULL) == NULL, true);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, s_rep, NULL) == NULL, true);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyUp, s_up, NULL) == NULL, true);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    TEST_CHECK(([test_desktop_requests[0] isEqual:@[@"window", @"--toggle", @"quick"]]), true);
    CGEventSetType(caps_up, kCGEventKeyUp);
    dc_keyboard(NULL, kCGEventKeyUp, caps_up, NULL);
    CFRelease(caps_down); CFRelease(caps_up); CFRelease(s_down); CFRelease(s_rep); CFRelease(s_up);

    opt_test_windows_list = nil;
    test_desktop_window = nil;
    opt_test_fail_mode = 0;
    test_desktop_request_hook = NULL;
    test_dispatch_inline = false;
})
