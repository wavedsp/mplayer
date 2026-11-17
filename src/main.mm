#import <Cocoa/Cocoa.h>

@interface MPlayerAppDelegate : NSObject <NSApplicationDelegate>
@end

int main(int argc, const char* argv[])
{
    @autoreleasepool {
        NSApplication* application = [NSApplication sharedApplication];
        MPlayerAppDelegate* delegate = [[MPlayerAppDelegate alloc] init];
        application.delegate = delegate;
        return NSApplicationMain(argc, argv);
    }
}

