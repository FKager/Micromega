import SwiftUI

struct ContentView: View {
    @StateObject private var discoveryVM = DiscoveryViewModel()
    @State private var deviceVM: DeviceViewModel?
    @State private var didAutoConnect = false
    @AppStorage("autoConnect") private var autoConnect = true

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
        .tint(.orange)
        .task {
            // Only once per launch: after an explicit disconnect the user stays on the device list.
            guard !didAutoConnect, deviceVM == nil else { return }
            didAutoConnect = true
            #if DEBUG
            // Development shortcut: launch with `-connect host:port` to connect directly.
            if UserDefaults.standard.bool(forKey: "demo") {
                MusicServerSetting.address = "\(DemoAmplifier.host):9000"
                HarmonySetting.host = UserDefaults.standard.bool(forKey: "demoHarmony") ? DemoAmplifier.host : ""
                HarmonySetting.deviceID = ""
                select(Device(name: "M-One Demo", location: DemoAmplifier.location))
                return
            }
            if let target = UserDefaults.standard.string(forKey: "connect") {
                discoveryVM.manualIP = target
                if let device = await discoveryVM.checkManualAddress() { select(device) }
                return
            }
            #endif
            if autoConnect, let last = discoveryVM.savedDevices.first {
                select(last)
            }
        }
    }

    private func select(_ device: Device) {
        #if DEBUG
        if device.host != DemoAmplifier.host { discoveryVM.saveDevice(device) }
        #else
        discoveryVM.saveDevice(device)
        #endif
        let vm = DeviceViewModel(device: device)
        vm.onDeviceUpdated = { d in discoveryVM.updateDevice(d) }
        deviceVM = vm
        Task { await vm.connect() }
    }
}
