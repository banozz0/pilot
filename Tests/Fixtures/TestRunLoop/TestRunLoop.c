// Keeps a test run that makes windows going to its summary line.
//
// Swift Testing's runner sits in one bare CFRunLoopRun() on the main thread, and the Swift runtime calls exit(0) when that
// returns. AppKit makes it return: once a test looked at the event queue (PageDeck.look), each window event that arrives
// has HIToolbox call CFRunLoopStop on the main run loop, to wake an app's own event loop. A test run has none, so it ended
// part way with exit 0, no summary and no failure. This block runs a loop inside the runner's, from before the first test,
// and goes back in after each stop; Swift Testing ends the process itself once its last test is done. Only there:
// `swift test` runs each target in xctest first, whose own waits on the main run loop must end.
#include "TestRunLoop.h"
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#include <string.h>

__attribute__((constructor)) static void keepRunning(void) {
    if (strcmp(getprogname(), "swiftpm-testing-helper") != 0) return;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{ for (;;) CFRunLoopRun(); });
}
