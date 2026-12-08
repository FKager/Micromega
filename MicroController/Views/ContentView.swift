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
                DiscoveryView(vm: discoveryVM) { device in
                    discoveryVM.saveDevice(device)
                    let vm = DeviceViewModel(device: device)
                    deviceVM = vm
                    Task { await vm.connect() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
