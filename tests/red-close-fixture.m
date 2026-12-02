#import <Cocoa/Cocoa.h>
#include <unistd.h>

@interface RedCloseFixture : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) NSWindow *a;
@property(nonatomic, strong) NSWindow *b;
@property(nonatomic, copy) NSString *mode;
@end
@implementation RedCloseFixture
- (NSWindow *)makeWindow:(NSString *)name {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 180, 480, 340)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    w.title = name; w.releasedWhenClosed = NO; w.delegate = self;
    NSTextField *label = [NSTextField labelWithString:@"Тест yabai: здесь нет документов или пользовательских данных."];
    label.frame = NSMakeRect(20, 150, 440, 50); [w.contentView addSubview:label];
    [w makeKeyAndOrderFront:nil]; return w;
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    if ([self.mode isEqualToString:@"cancel"]) return NO;
    if ([self.mode isEqualToString:@"hide"]) { [window orderOut:nil]; return NO; }
    return YES;
}
- (void)report {
    printf("pid=%d a=%ld b=%ld mode=%s\n",getpid(),(long)self.a.windowNumber,(long)self.b.windowNumber,self.mode.UTF8String);
    fflush(stdout);
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.mode = @"normal";
    self.a = [self makeWindow:@"Red close fixture A"];
    self.b = [self makeWindow:@"Red close fixture B"];
    [NSApp activateIgnoringOtherApps:YES]; [self report];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        char buffer[64];
        while (fgets(buffer,sizeof(buffer),stdin)) {
            NSString *command = [[NSString stringWithUTF8String:buffer] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            dispatch_sync(dispatch_get_main_queue(), ^{
                if ([command isEqualToString:@"a"]) self.a = [self makeWindow:@"Red close fixture A"];
                else if ([command isEqualToString:@"b"]) self.b = [self makeWindow:@"Red close fixture B"];
                else if ([command isEqualToString:@"minb"]) [self.b miniaturize:nil];
                else if ([command isEqualToString:@"closeb"]) [self.b close];
                else if ([command isEqualToString:@"normal"] || [command isEqualToString:@"cancel"] || [command isEqualToString:@"hide"]) self.mode = command;
                else if ([command isEqualToString:@"quit"]) [NSApp terminate:nil];
                [self report];
            });
        }
    });
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        RedCloseFixture *delegate = [RedCloseFixture new]; NSApp.delegate = delegate; [NSApp run];
    }
    return 0;
}
