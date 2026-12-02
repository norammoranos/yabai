unsigned char __src_osax_payload[1];
unsigned int __src_osax_payload_len;
unsigned char __src_osax_loader[1];
unsigned int __src_osax_loader_len;

#include <Cocoa/Cocoa.h>
static bool test_displays_asleep;
static int test_fake_display_count;
static CGDirectDisplayID test_fake_displays[8];
static CGError test_active_display_list(uint32_t maximum, CGDirectDisplayID *displays, uint32_t *count)
{
    if (test_displays_asleep) { *count = 0; return kCGErrorSuccess; }
    if (test_fake_display_count > 0) {
        int n = test_fake_display_count;
        if (displays && (int)maximum < n) n = (int)maximum;
        if (displays) {
            for (int i = 0; i < n; ++i) displays[i] = test_fake_displays[i];
        }
        if (count) *count = (uint32_t)n;
        return kCGErrorSuccess;
    }
    return CGGetActiveDisplayList(maximum, displays, count);
}
#define CGGetActiveDisplayList test_active_display_list
static int test_key_posts, test_dispatches;
static bool test_dispatch_inline;
static NSMutableArray *test_desktop_requests;
static NSArray *test_desktop_displays;
static NSDictionary *test_desktop_window;
static id test_desktop_request(NSArray *args)
{
    [test_desktop_requests addObject:args];
    if ([args isEqual:@[@"query", @"--displays"]]) return test_desktop_displays;
    if ([args isEqual:@[@"query", @"--windows", @"--window"]]) return test_desktop_window;
    return nil;
}
static int (*test_desktop_request_hook)(NSArray *args, id *json_out);
static int test_desktop_request_status(NSArray *args, id *json_out)
{
    if (test_desktop_request_hook) return test_desktop_request_hook(args, json_out);
    id res = test_desktop_request(args);
    if (json_out) *json_out = res;
    return 0;
}
static void test_record_key_post(CGEventTapLocation tap, CGEventRef event) { (void)tap; (void)event; ++test_key_posts; }
static void test_record_dispatch(dispatch_queue_t queue, dispatch_block_t block) { (void)queue; ++test_dispatches; if (test_dispatch_inline) block(); }
#define CGEventPost test_record_key_post
#define dispatch_async test_record_dispatch
#include "../../src/manifest.m"

#define TEST_SIG(name) bool test_##name(void)
typedef TEST_SIG(function);

#define TEST_FUNC(name, ...) static TEST_SIG(name) { char *test_name = #name; bool result = true; {__VA_ARGS__} return result; }
#define TEST_CHECK(r, e) if ((r) != (e)) { printf("                   \e[1;33m%s\e[m\e[1;31m#%d %s == %s\e[m \e[1;31m(%d == %d)\e[m\n", test_name, __LINE__, #r, #e, r, e); result = false; }

#include "area.c"
#include "minimum_layout.c"
#include "desktop_input.c"
#include "red_close.c"
#include "language.c"
#include "feedback_cleanup.c"
#include "optimization_regressions.c"

#define TEST_ENTRY(name) { #name, test_##name },
#define TEST_LIST                                              \
    TEST_ENTRY(display_area_is_in_direction)                   \
    TEST_ENTRY(closest_display_in_direction)                    \
    TEST_ENTRY(minimum_ratio_avoids_overlap)                    \
    TEST_ENTRY(minimum_changes_split_before_stacking)           \
    TEST_ENTRY(minimum_stack_unfold_preserves_tree)              \
    TEST_ENTRY(minimum_nested_layout_is_stable)                 \
    TEST_ENTRY(minimum_manual_stack_survives_unfold)             \
    TEST_ENTRY(language_chord_both_orders) \
    TEST_ENTRY(language_chord_cancels_other_input) \
    TEST_ENTRY(caps_alone_never_sends_escape)                    \
    TEST_ENTRY(caps_scroll_opens_overview_once)                  \
    TEST_ENTRY(caps_option_tab_cycles_displays)                  \
    TEST_ENTRY(legacy_window_keys_reach_ipc)                     \
    TEST_ENTRY(resize_grows_the_selected_child)                 \
    TEST_ENTRY(red_close_requires_a_physical_completed_click)   \
    TEST_ENTRY(red_close_preserves_other_windows_and_failed_reads) \
    TEST_ENTRY(red_close_distinguishes_hidden_from_minimized_or_offspace) \
    TEST_ENTRY(red_close_ignores_menu_surfaces_and_closed_server_records) \
    TEST_ENTRY(red_close_kernel_identity_handles_missing_launch_date) \
    TEST_ENTRY(mouse_release_clears_feedback_on_early_exits) \
    TEST_ENTRY(destroyed_feedback_detaches_mouse_reference) \
    TEST_ENTRY(asleep_displays_return_valid_empty_json) \
    TEST_ENTRY(dock_follow_candidate_selection) \
    TEST_ENTRY(dock_follow_switch_decisions) \
    TEST_ENTRY(desktop_controls_omarchy_ergonomics_and_filters) \
    TEST_ENTRY(view_remove_window_node_cleans_feedback_uaf) \
    TEST_ENTRY(spaces_query_empty_displays_valid_json) \
    TEST_ENTRY(red_close_chrome_bounds_and_phantom_windows) \
    TEST_ENTRY(workspace_macos_version_checks_27_plus) \
    TEST_ENTRY(minimum_frontier_cap_and_clamp_guard) \
    TEST_ENTRY(event_signal_env_and_settle_guards) \
    TEST_ENTRY(mt_fast_flick_forwards_lift_and_resets) \
    TEST_ENTRY(space_switch_deadline_and_same_sid_supersede) \
    TEST_ENTRY(display_empty_space_focus_needs_click) \
    TEST_ENTRY(dock_follow_magnification_hit_rects) \
    TEST_ENTRY(space_selector_regular_slot_and_step) \
    TEST_ENTRY(dock_follow_async_dispatch_guards) \
    TEST_ENTRY(scratchpad_sip_action_and_keys)

static struct {
    char *name;
    test_function *func;
} tests[] = {
    TEST_LIST
};

int main(int argc, char **argv)
{
    int succeeded = 0;
    int failed = 0;
    int total = array_count(tests);
    printf("\e[1;34m -- Running %d tests\e[m\n\n", total);

    uint64_t cpu_freq  = read_cpu_freq();
    uint64_t begin_tsc = read_cpu_timer();

    for (int i = 0; i < total; ++i) {
        uint64_t tsc = read_cpu_timer();
        bool result = tests[i].func();
        double ms_elapsed = 1000.0 * (double)(read_cpu_timer() - tsc) / (double)cpu_freq;

        printf("(%0.4fms) %s \e[1;33m%s\e[m\n", ms_elapsed, result ? "\e[1;32msuccess\e[m" : " \e[1;31mfailed\e[m", tests[i].name);
        if (result) ++succeeded; else ++failed;
    }

    double ms_elapsed = 1000.0 * (double)(read_cpu_timer() - begin_tsc) / (double)cpu_freq;
    printf("\n\e[1;34m -- Completed (%0.4fms)\e[m\n", ms_elapsed);
    printf("\t%d \e[1;32msucceeded\e[m\n", succeeded);
    printf("\t%d \e[1;31mfailed\e[m\n", failed);
    printf("\t%d \e[1;33mtotal\e[m\n", total);

    return total == succeeded ? EXIT_SUCCESS : EXIT_FAILURE;
}
