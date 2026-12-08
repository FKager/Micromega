import SwiftUI

struct InputSelectorView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if vm.modes.isEmpty {
                    ProgressView("Loading inputs…")
                        .tint(.orange)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(vm.modes.filter(\.isSelectable)) { mode in
                        InputModeRow(mode: mode, isSelected: vm.currentMode == mode.id) {
                            vm.selectMode(mode.id)
                            dismiss()
                        }
                        .listRowBackground(vm.currentMode == mode.id ? Color(white: 0.14) : Color(white: 0.08))
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Select Input")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
        }
    }
}

struct InputModeRow: View {
    let mode: InputMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.orange : Color(white: 0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: mode.icon)
                        .font(.system(size: 16))
                        .foregroundColor(isSelected ? .black : Color(white: 0.75))
                }
                .accessibilityHidden(true)

                Text(verbatim: mode.label)
                    .foregroundColor(.white)
                    .fontWeight(isSelected ? .semibold : .regular)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(.orange)
                        .fontWeight(.bold)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
