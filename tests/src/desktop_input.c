static CGEventRef input_key(CGEventType type, CGKeyCode code)
{
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, type == kCGEventKeyDown);
    CGEventSetType(event, type);
    return event;
}

TEST_FUNC(caps_alone_never_sends_escape,
{
    int before = test_key_posts;
    CGEventRef down = input_key(kCGEventKeyDown, 79);
    CGEventRef up = input_key(kCGEventKeyUp, 79);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyDown, down, NULL) == NULL, true);
    TEST_CHECK(dc_keyboard(NULL, kCGEventKeyUp, up, NULL) == NULL, true);
    TEST_CHECK(test_key_posts - before, 0);
    TEST_CHECK(dc_caps, false);
    CFRelease(down); CFRelease(up);
});

TEST_FUNC(caps_scroll_opens_overview_once,
{
    CGEventRef scroll = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, -1);
    dc_caps = NO;
    int before = test_dispatches;
    TEST_CHECK(dc_keyboard(NULL, kCGEventScrollWheel, scroll, NULL) == scroll, true);
    CGEventRef down = input_key(kCGEventKeyDown, 79);
    CGEventRef up = input_key(kCGEventKeyUp, 79);
    dc_keyboard(NULL, kCGEventKeyDown, down, NULL);
    TEST_CHECK(dc_keyboard(NULL, kCGEventScrollWheel, scroll, NULL) == NULL, true);
    TEST_CHECK(dc_keyboard(NULL, kCGEventScrollWheel, scroll, NULL) == NULL, true);
    TEST_CHECK(test_dispatches - before, 1);
    dc_keyboard(NULL, kCGEventKeyUp, up, NULL);
    dc_keyboard(NULL, kCGEventKeyDown, down, NULL);
    dc_keyboard(NULL, kCGEventScrollWheel, scroll, NULL);
    TEST_CHECK(test_dispatches - before, 2);
    dc_keyboard(NULL, kCGEventKeyUp, up, NULL);
    CFRelease(down); CFRelease(up); CFRelease(scroll);
});

static void input_test_begin(void)
{
    test_desktop_requests = [NSMutableArray array];
    test_dispatch_inline = true;
    dc_caps = NO;
}

static void input_test_press(CGKeyCode key, CGEventFlags flags)
{
    CGEventRef caps = input_key(kCGEventKeyDown, 79);
    CGEventRef down = input_key(kCGEventKeyDown, key);
    CGEventRef up = input_key(kCGEventKeyUp, key);
    CGEventSetFlags(down, flags);
    dc_keyboard(NULL, kCGEventKeyDown, caps, NULL);
    dc_keyboard(NULL, kCGEventKeyDown, down, NULL);
    dc_keyboard(NULL, kCGEventKeyUp, up, NULL);
    CGEventSetType(caps, kCGEventKeyUp);
    dc_keyboard(NULL, kCGEventKeyUp, caps, NULL);
    CFRelease(caps); CFRelease(down); CFRelease(up);
}

TEST_FUNC(caps_option_tab_cycles_displays,
{
    input_test_begin();
    test_desktop_displays = @[@{@"index":@3, @"has-focus":@YES}, @{@"index":@1}, @{@"index":@2}];
    input_test_press(48, kCGEventFlagMaskAlternate);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"display",@"--focus",@"1"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"query",@"--spaces"]]), false);
    [test_desktop_requests removeAllObjects];
    test_desktop_displays = @[@{@"index":@3}, @{@"index":@1, @"has-focus":@YES}, @{@"index":@2}];
    input_test_press(48, kCGEventFlagMaskAlternate | kCGEventFlagMaskShift);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"display",@"--focus",@"3"]]), true);
    [test_desktop_requests removeAllObjects];
    test_desktop_displays = @[@{@"index":@1, @"has-focus":@YES}];
    input_test_press(48, kCGEventFlagMaskAlternate);
    TEST_CHECK((int)test_desktop_requests.count, 1);
    test_dispatch_inline = false;
});

TEST_FUNC(legacy_window_keys_reach_ipc,
{
    input_test_begin();
    input_test_press(31, 0); // O: float, Control+O remains overview.
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"--toggle",@"float"]]), true);
    input_test_press(38, 0); // J: split orientation.
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"--toggle",@"split"]]), true);
    input_test_press(124, kCGEventFlagMaskAlternate | kCGEventFlagMaskShift);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"--display",@"east"]]), true);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"--swap",@"east"]]), false);
    [test_desktop_requests removeAllObjects];
    input_test_press(124, kCGEventFlagMaskShift);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"--swap",@"east"]]), true);
    test_dispatch_inline = false;
});

TEST_FUNC(resize_grows_the_selected_child,
{
    input_test_begin();
    test_desktop_window = @{@"id":@17, @"split-child":@"first_child", @"split-type":@"vertical"};
    input_test_press(24, 0); // Equal grows the selected branch, not always the left branch.
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"17",@"--ratio",@"rel:0.05"]]), true);
    [test_desktop_requests removeAllObjects];
    test_desktop_window = @{@"id":@17, @"split-child":@"second_child", @"split-type":@"horizontal"};
    input_test_press(24, 0);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"17",@"--ratio",@"rel:-0.05"]]), true);
    input_test_press(27, 0);
    TEST_CHECK(([test_desktop_requests containsObject:@[@"window",@"17",@"--ratio",@"rel:0.05"]]), true);
    [test_desktop_requests removeAllObjects];
    test_desktop_window = @{@"id":@17, @"split-child":@"second_child", @"split-type":@"none"};
    input_test_press(24, 0);
    TEST_CHECK((int)test_desktop_requests.count, 1); // A root/floating window has no split to resize.
    test_dispatch_inline = false;
});
