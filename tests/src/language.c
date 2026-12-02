
TEST_FUNC(language_chord_both_orders,
    for(int order=0;order<2;order++) {
        dc_caps=NO;dc_language_armed=NO;dc_language_blocked=NO;test_dispatch_inline=false;test_dispatches=0;
        CGEventFlags first=order?kCGEventFlagMaskShift:kCGEventFlagMaskCommand;
        dc_language_event(kCGEventFlagsChanged,first);
        dc_language_event(kCGEventFlagsChanged,kCGEventFlagMaskShift|kCGEventFlagMaskCommand);
        TEST_CHECK(test_dispatches,0);
        dc_language_event(kCGEventFlagsChanged,first);
        dc_language_event(kCGEventFlagsChanged,0);
        TEST_CHECK(test_dispatches,1);
    }
)
TEST_FUNC(language_chord_cancels_other_input,
    CGEventType cancel[]={kCGEventKeyDown,kCGEventLeftMouseDown,kCGEventScrollWheel};
    CGEventFlags chord=kCGEventFlagMaskShift|kCGEventFlagMaskCommand;
    for(int i=0;i<4;i++) {
        dc_caps=NO;dc_language_armed=NO;dc_language_blocked=NO;test_dispatch_inline=false;test_dispatches=0;
        dc_language_event(kCGEventFlagsChanged,chord);
        if(i<3)dc_language_event(cancel[i],chord);
        else dc_language_event(kCGEventFlagsChanged,chord|kCGEventFlagMaskAlternate);
        dc_language_event(kCGEventFlagsChanged,kCGEventFlagMaskShift);
        dc_language_event(kCGEventFlagsChanged,0);
        TEST_CHECK(test_dispatches,0);
        dc_language_event(kCGEventFlagsChanged,chord);
        dc_language_event(kCGEventFlagsChanged,0);
        TEST_CHECK(test_dispatches,1);
    }
)
