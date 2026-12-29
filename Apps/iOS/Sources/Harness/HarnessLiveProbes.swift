#if DEBUG
  import PutioCore
  import SwiftUI

  struct HarnessLiveProbes: View {
    let account: PutioAccountSnapshot

    var body: some View {
      TimelineView(.periodic(from: .now, by: 0.25)) { _ in
        let paths = HarnessLiveNetworkCut.requestPaths()
        HarnessProbesView(probes: [
          HarnessProbe(
            "downloads.cut-requests", "Requests while the network is cut", "\(paths.count)"),
          HarnessProbe(
            "downloads.cut-paths", "Request paths while the network is cut",
            paths.joined(separator: ",")),
          HarnessProbe(
            "account.storage-used-bytes", "Account storage used in bytes",
            "\(account.storage.usedBytes)"),
        ])
      }
    }
  }
#endif
