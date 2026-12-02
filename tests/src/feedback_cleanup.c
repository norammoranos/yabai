TEST_FUNC(mouse_release_clears_feedback_on_early_exits, {
    struct mouse_state saved = g_mouse_state;
    enum mission_control_mode saved_mode = g_mission_control_mode;
    for (int scenario=0; scenario<3; ++scenario) {
        struct window_node node = {0}; node.insert_dir = STACK;
        memset(&g_mouse_state,0,sizeof(g_mouse_state));
        g_mouse_state.feedback_node = &node;
        g_mouse_state.native_dragged = scenario != 0;
        g_mouse_state.current_action = MOUSE_MODE_MOVE;
        g_mission_control_mode = scenario == 2 ? MISSION_CONTROL_MODE_SHOW_ALL_WINDOWS : MISSION_CONTROL_MODE_INACTIVE;
        red_close_press.pressed = false;
        CGEventRef event = CGEventCreateMouseEvent(NULL,kCGEventLeftMouseUp,CGPointZero,kCGMouseButtonLeft);
        EVENT_HANDLER_MOUSE_UP(event,0);
        TEST_CHECK(g_mouse_state.feedback_node == NULL,true);
        TEST_CHECK(node.insert_dir,0);
        TEST_CHECK(g_mouse_state.current_action,MOUSE_MODE_NONE);
        TEST_CHECK(g_mouse_state.native_dragged,false);
    }
    g_mouse_state=saved;g_mission_control_mode=saved_mode;
})
TEST_FUNC(destroyed_feedback_detaches_mouse_reference, {
    struct window_node node = {0};
    struct window_node *saved = g_mouse_state.feedback_node;
    g_mouse_state.feedback_node=&node;
    insert_feedback_destroy(&node);
    TEST_CHECK(g_mouse_state.feedback_node == NULL,true);
    g_mouse_state.feedback_node=saved;
})
