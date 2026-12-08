import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var lines: Int { dynamicTypeSize.isAccessibilitySize ? 3 : 1 }

    var body: some View {
        HStack(spacing: 14) {
            artworkView
                .frame(width: 68, height: 68)
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 4) {
                primaryLine
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(lines)

                if !secondaryLine.isEmpty {
                    Text(secondaryLine)
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(lines)
                }

                if !vm.nowPlayingAlbum.isEmpty {
                    Text(vm.nowPlayingAlbum)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(lines)
                }
            }

            Spacer(minLength: 0)

            if vm.playStatus > 0 {
                playStatusDot
            }
        }
        .padding(14)
        .background(Color(white: 0.1))
        .cornerRadius(18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(vm.nowPlayingSummary.isEmpty ? vm.currentModeName : vm.nowPlayingSummary)
    }

    private var accessibilityTitle: Text {
        switch vm.playStatus {
        case 2: return Text("Now playing")
        case 3: return Text("Paused")
        case 1: return Text("Loading")
        default: return Text("Source")
        }
    }

    // MARK: -

    @ViewBuilder
    private var artworkView: some View {
        if !vm.nowPlayingArtwork.isEmpty, let url = URL(string: vm.nowPlayingArtwork) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().aspectRatio(contentMode: .fill)
                default:
                    placeholderArt
                }
            }
        } else {
            placeholderArt
        }
    }

    private var placeholderArt: some View {
        ZStack {
            Color(white: 0.15)
            Image(systemName: vm.currentModeIcon)
                .font(.title3)
                .foregroundColor(Color(white: 0.3))
        }
    }

    private var primaryLine: Text {
        let name = vm.nowPlayingName
        if !name.isEmpty { return Text(verbatim: name) }
        return Text(verbatim: vm.currentModeName)
    }

    private var secondaryLine: String {
        if !vm.nowPlayingArtist.isEmpty { return vm.nowPlayingArtist }
        return vm.nowPlayingText
    }

    private var playStatusDot: some View {
        Circle()
            .fill(vm.isPlaying ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
            .padding(.trailing, 4)
    }
}
