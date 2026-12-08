import SwiftUI

/// Every button the Harmony Hub knows for the amplifier, grouped as in the
/// Harmony app (power, volume, inputs, …).
struct RemoteView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let device = vm.harmonyDevice {
                    ForEach(device.groups.filter { !$0.commands.isEmpty }, id: \.name) { group in
                        Section {
                            ForEach(group.commands) { command in
                                Button {
                                    vm.press(command)
                                } label: {
                                    Text(verbatim: command.label).foregroundColor(.white)
                                }
                                .accessibilityHint("Sends this button to the amplifier")
                            }
                        } header: {
                            Text(verbatim: group.name)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(Text(verbatim: vm.harmonyDevice?.label ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
        }
    }
}
