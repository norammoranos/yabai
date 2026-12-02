#import <Cocoa/Cocoa.h>
#include <unistd.h>
#include <dlfcn.h>

@interface Fixture : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSWindow *a;
@property(nonatomic, strong) NSWindow *b;
@end
@implementation Fixture
- (NSWindow *)window:(NSString *)title x:(CGFloat)x {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(x, 180, 420, 320)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    w.title = title;
    w.releasedWhenClosed = NO;
    [w orderFront:nil];
    return w;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.a = [self window:@"Yabai fixture A" x:120];
    self.b = [self window:@"Yabai fixture B" x:620];
    [NSApp activateIgnoringOtherApps:YES];
    printf("%d %ld %ld\n", getpid(), (long)self.a.windowNumber, (long)self.b.windowNumber);
    fflush(stdout);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char buffer[64];
        while (fgets(buffer, sizeof(buffer), stdin)) {
            NSString *command = [[NSString stringWithUTF8String:buffer] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            dispatch_sync(dispatch_get_main_queue(), ^{
                if ([command isEqual:@"out"]) [self.b orderOut:nil];
                else if ([command isEqual:@"in"]) [self.b orderFront:nil];
                else if ([command isEqual:@"rawout"] || [command isEqual:@"rawin"]) {
                    int (*connection)(void) = dlsym(RTLD_DEFAULT, "SLSMainConnectionID");
                    int (*order)(int, int, int, int) = dlsym(RTLD_DEFAULT, "SLSOrderWindow");
                    order(connection(), (int)self.b.windowNumber, [command isEqual:@"rawout"] ? 0 : 1, 0);
                }
                else if ([command isEqual:@"min"]) [self.b miniaturize:nil];
                else if ([command isEqual:@"demin"]) [self.b deminiaturize:nil];
                else if ([command isEqual:@"hide"]) [NSApp hide:nil];
                else if ([command isEqual:@"unhide"]) [NSApp unhide:nil];
                else if ([command isEqual:@"close"]) [self.b close];
                else if ([command isEqual:@"quit"]) [NSApp terminate:nil];
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    });
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        Fixture *delegate = [Fixture new];
        NSApp.delegate = delegate;
        [NSApp run];
    }
    return 0;
}
