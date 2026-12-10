import MusicKit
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

                if vm.displayTitle.isEmpty {
                    Text("Choose radio or music library")
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.65))
                        .fixedSize(horizontal: false, vertical: true)
                } else if !secondaryLine.isEmpty {
                    Text(verbatim: secondaryLine)
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(lines)
                }

                if !vm.displayAlbum.isEmpty {
                    Text(verbatim: vm.displayAlbum)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(lines)
                }
            }
            .layoutPriority(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if vm.canPlay {
                playStatusDot
            }
        }
        .padding(14)
        .background(Color(white: 0.1))
        .cornerRadius(18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("nowPlaying")
    }

    private var accessibilityTitle: Text {
        switch vm.transport {
        case .playing: return Text("Now playing")
        case .paused: return Text("Paused")
        case .transitioning: return Text("Loading")
        default: return Text("Stopped")
        }
    }

    private var accessibilityValue: String {
        guard !vm.nowPlayingSummary.isEmpty else { return String(localized: "Choose radio or music library") }
        return [vm.nowPlayingSummary, vm.queuePosition].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: -

    @ViewBuilder
    private var artworkView: some View {
        if let artwork = vm.appleMusicArtwork {
            ArtworkImage(artwork, width: 68, height: 68)
        } else if let url = vm.artworkURL {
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
            Image(systemName: vm.currentItem?.isRadio == true ? "radio" : "music.note")
                .font(.title3)
                .foregroundColor(Color(white: 0.3))
        }
    }

    private var primaryLine: Text {
        vm.displayTitle.isEmpty ? Text("Nothing playing") : Text(verbatim: vm.displayTitle)
    }

    private var secondaryLine: String {
        [vm.displaySubtitle, vm.queuePosition].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var playStatusDot: some View {
        Circle()
            .fill(vm.isPlaying ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
            .padding(.trailing, 4)
    }
}
