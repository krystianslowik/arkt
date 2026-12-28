import EngineAPI
import Foundation

extension URL {
  /// The link without the name and password some addresses carry (`https://user:pass@host/`), for everything that
  /// hands a link on: a copy or a share must not give a password away (#1172). Every other character stays as it was.
  /// Opening a page keeps them.
  var withoutLogin: URL { AddressLogin.removed(from: self) ?? self }
}
