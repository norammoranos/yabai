TEST_FUNC(red_close_requires_a_physical_completed_click, {
    CGRect button = CGRectMake(10, 10, 14, 14);
    CGPoint inside = CGPointMake(17, 17), outside = CGPointMake(40, 40);
    TEST_CHECK(red_close_release_matches(true, button, inside, 10, 20, 0), true);
    // Caps/AX close never arms a physical press; a drag away cancels it.
    TEST_CHECK(red_close_release_matches(false, button, inside, 10, 20, 0), false);
    TEST_CHECK(red_close_release_matches(true, button, outside, 10, 20, 0), false);
    TEST_CHECK(red_close_release_matches(true, button, inside, 10, 20, kCGEventFlagMaskAlternate), false);
    TEST_CHECK(red_close_release_matches(true, button, inside, 20, 10, 0), false);
    TEST_CHECK(red_close_release_matches(true, button, inside, 10, 6000000010ULL, 0), false);
})

TEST_FUNC(red_close_preserves_other_windows_and_failed_reads, {
    TEST_CHECK(red_close_quit_allowed(true, true, false, true, 0, true, 0), true);
    // Minimized/off-Space windows may be absent from AX, but are still in WS.
    TEST_CHECK(red_close_quit_allowed(true, true, false, true, 0, true, 1), false);
    TEST_CHECK(red_close_quit_allowed(true, true, false, true, 1, true, 0), false);
    TEST_CHECK(red_close_quit_allowed(true, true, false, false, 0, true, 0), false);
    TEST_CHECK(red_close_quit_allowed(true, true, false, true, 0, false, 0), false);
    TEST_CHECK(red_close_quit_allowed(false, true, false, true, 0, true, 0), false);
    TEST_CHECK(red_close_quit_allowed(true, false, false, true, 0, true, 0), false);
    TEST_CHECK(red_close_quit_allowed(true, true, true, true, 0, true, 0), false);
})

TEST_FUNC(red_close_distinguishes_hidden_from_minimized_or_offspace, {
    TEST_CHECK(red_close_hidden_match(42, 42, 0, true, true, false), true);
    TEST_CHECK(red_close_hidden_match(42, 43, 0, true, true, false), false);
    TEST_CHECK(red_close_hidden_match(42, 42, 1, true, true, false), false);
    TEST_CHECK(red_close_hidden_match(42, 42, 0, false, true, false), false);
    TEST_CHECK(red_close_hidden_match(42, 42, 0, true, true, true), false);
    TEST_CHECK(red_close_hidden_match(42, 42, 0, true, false, false), false);
})

TEST_FUNC(asleep_displays_return_valid_empty_json, {
    test_displays_asleep = true;
    char *json = NULL; size_t size = 0;
    FILE *out = open_memstream(&json, &size);
    TEST_CHECK(display_manager_query_displays(out, 0), true);
    fclose(out);
    TEST_CHECK(strcmp(json, "[]\n"), 0);
    free(json); json = NULL; size = 0;
    out = open_memstream(&json, &size);
    TEST_CHECK(space_manager_query_spaces_for_displays(out, 0), true);
    fclose(out);
    TEST_CHECK(strcmp(json, "[]\n"), 0);
    free(json);
    test_displays_asleep = false;
})

TEST_FUNC(red_close_ignores_menu_surfaces_and_closed_server_records, {
    // Reproduces Activity Monitor's 1920x30 backing surfaces and closed main window.
    TEST_CHECK(red_close_server_window_keeps_alive(CGRectMake(0, 0, 1920, 30), 1), false);
    TEST_CHECK(red_close_server_window_keeps_alive(CGRectMake(0, 31, 1920, 1049), 0), false);
    TEST_CHECK(red_close_server_window_keeps_alive(CGRectMake(0, 31, 1920, 1049), 1), true);
    TEST_CHECK(red_close_server_window_keeps_alive(CGRectMake(0, 31, 1920, 1049), -1), true);
})

TEST_FUNC(red_close_kernel_identity_handles_missing_launch_date, {
    struct red_close_identity original = {100, 123}, same = {100, 123}, reused = {101, 123}, unknown = {0};
    TEST_CHECK(red_close_same_identity(original, same), true);
    TEST_CHECK(red_close_same_identity(original, reused), false);
    TEST_CHECK(red_close_same_identity(unknown, unknown), false);
    TEST_CHECK(red_close_process_identity(getpid()).seconds != 0, true);
})
