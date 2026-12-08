import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var vm: DeviceViewModel

    var body: some View {
        HStack(spacing: 14) {
            artworkView
                .frame(width: 68, height: 68)
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 4) {
                primaryLine
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(1)

                if !secondaryLine.isEmpty {
                    Text(secondaryLine)
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.5))
                        .lineLimit(1)
                }

                if !vm.nowPlayingAlbum.isEmpty {
                    Text(vm.nowPlayingAlbum)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.35))
                        .lineLimit(1)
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
        if !name.isEmpty { return Text(name) }
        return Text(vm.currentModeName)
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
