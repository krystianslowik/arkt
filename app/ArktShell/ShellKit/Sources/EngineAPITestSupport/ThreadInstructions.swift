import Darwin

/// The instructions the calling thread has run, on all kinds of core. Unlike time, they do not depend on the core, its
/// speed or other processes, so a test can compare two costs on any machine that counts them.
public enum ThreadInstructions {
  /// 0 where the machine does not count them (a virtual one).
  public static func now() -> UInt64 {
    typealias SelfCounts = @convention(c) (UInt32, UnsafeMutableRawPointer, Int) -> Int32
    // Not in the public headers, so looked up by name. Kind 4: instructions and cycles for each kind of core.
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts") else { return 0 }
    var counts = [UInt64](repeating: 0, count: 8)
    let result = counts.withUnsafeMutableBytes {
      unsafeBitCast(symbol, to: SelfCounts.self)(4, $0.baseAddress!, $0.count)
    }
    return result == 0 ? counts[0] + counts[4] : 0
  }
}
