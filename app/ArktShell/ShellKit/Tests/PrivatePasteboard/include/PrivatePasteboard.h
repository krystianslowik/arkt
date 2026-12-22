// Linking this target makes `NSPasteboard.general` a private, empty pasteboard in the test process (#899).
// There is nothing to call: PrivatePasteboard.m installs it when the test bundle loads.
