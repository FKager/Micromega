import SwiftUI

struct ContentView: View {
    @StateObject private var discoveryVM = DiscoveryViewModel()
    @State private var deviceVM: DeviceViewModel?

    var body: some View {
        Group {
            if let vm = deviceVM {
                DeviceControlView(vm: vm) {
                    vm.disconnect()
                    deviceVM = nil
                }
            } else {
                DiscoveryView(vm: discoveryVM, onSelect: select)
            }
        }
        .preferredColorScheme(.dark)
        #if DEBUG
        // Development shortcut: launch with `-connect host:port` to connect directly.
        .task {
            guard deviceVM == nil, let target = UserDefaults.standard.string(forKey: "connect") else { return }
            discoveryVM.manualIP = target
            if let device = discoveryVM.buildManualDevice() { select(device) }
        }
        #endif
    }

    private func select(_ device: Device) {
        discoveryVM.saveDevice(device)
        let vm = DeviceViewModel(device: device)
        vm.onDeviceUpdated = { d in discoveryVM.updateDevice(d) }
        deviceVM = vm
        Task { await vm.connect() }
    }
}
