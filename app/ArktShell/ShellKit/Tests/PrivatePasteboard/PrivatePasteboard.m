#import "PrivatePasteboard.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

// GUI tests build whole windows, and a window reads the general pasteboard for Paste and Go and for its menus. A test
// must not depend on, read or change what the user copied, whichever class or filter runs, so the swap happens before
// any test and not in a setUp. The name is unique: two test runs on one Mac do not share a board.

static NSPasteboard *privateBoard;

static void releasePrivateBoard(void) { [privateBoard releaseGlobally]; }

static NSPasteboard *privateGeneralPasteboard(id self, SEL _cmd) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    privateBoard = [NSPasteboard pasteboardWithUniqueName];
    atexit(releasePrivateBoard);
  });
  return privateBoard;
}

__attribute__((constructor)) static void installPrivatePasteboard(void) {
  Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
  method_setImplementation(general, (IMP)privateGeneralPasteboard);
}
