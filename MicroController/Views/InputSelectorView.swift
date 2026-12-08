import SwiftUI

struct InputSelectorView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if vm.modes.isEmpty {
                    ProgressView("Loading inputs…")
                        .tint(.orange)
                        .foregroundColor(.gray)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(vm.modes.filter { $0.isSelectable }) { mode in
                                InputModeRow(
                                    mode: mode,
                                    isSelected: vm.currentMode == mode.id
                                ) {
                                    vm.selectMode(mode.id)
                                    dismiss()
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .navigationTitle("Select Input")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundColor(.orange)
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
                        .fill(isSelected ? Color.orange : Color(white: 0.15))
                        .frame(width: 40, height: 40)
                    Image(systemName: mode.icon)
                        .font(.system(size: 16))
                        .foregroundColor(isSelected ? .black : Color(white: 0.5))
                }

                Text(mode.label)
                    .foregroundColor(.white)
                    .fontWeight(isSelected ? .semibold : .regular)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(.orange)
                        .fontWeight(.bold)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(isSelected ? Color(white: 0.12) : Color.clear)
        }
        .buttonStyle(.plain)
    }
}
