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
