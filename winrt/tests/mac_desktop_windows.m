/* Read visibility metadata for one supplied test process only. No screenshots,
 * window titles, input injection or metadata from other applications. */
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <errno.h>
#include <limits.h>

int main(int argc, const char **argv)
{
    if (argc != 2) return 2;
    char *end;
    errno = 0;
    long pid = strtol(argv[1], &end, 10);
    if (errno || *end || pid <= 0 || pid > INT_MAX) return 2;
    @autoreleasepool {
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll,
                                                                       kCGNullWindowID));
        if (!windows) return 3;
        unsigned total = 0, visible = 0;
        for (NSDictionary *window in windows)
        {
            if ([window[(id)kCGWindowOwnerPID] intValue] != pid) continue;
            CGRect bounds;
            if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[(id)kCGWindowBounds], &bounds)
                || bounds.size.width < 100 || bounds.size.height < 100) continue;
            ++total;
            if ([window[(id)kCGWindowIsOnscreen] boolValue]) ++visible;
        }
        printf("{\"pid\":%ld,\"total\":%u,\"onscreen\":%u}\n", pid, total, visible);
    }
    return 0;
}
