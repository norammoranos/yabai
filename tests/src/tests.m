unsigned char __src_osax_payload[1];
unsigned int __src_osax_payload_len;
unsigned char __src_osax_loader[1];
unsigned int __src_osax_loader_len;

#include <Cocoa/Cocoa.h>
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

#define TEST_ENTRY(name) { #name, test_##name },
#define TEST_LIST                                              \
    TEST_ENTRY(display_area_is_in_direction)                   \
    TEST_ENTRY(closest_display_in_direction)                    \
    TEST_ENTRY(minimum_ratio_avoids_overlap)                    \
    TEST_ENTRY(minimum_changes_split_before_stacking)           \
    TEST_ENTRY(minimum_stack_unfold_preserves_tree)              \
    TEST_ENTRY(minimum_nested_layout_is_stable)                 \
    TEST_ENTRY(minimum_manual_stack_survives_unfold)             \
    TEST_ENTRY(caps_alone_never_sends_escape)                    \
    TEST_ENTRY(caps_scroll_opens_overview_once)                  \
    TEST_ENTRY(caps_option_tab_cycles_displays)                  \
    TEST_ENTRY(legacy_window_keys_reach_ipc)                     \
    TEST_ENTRY(resize_grows_the_selected_child)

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
