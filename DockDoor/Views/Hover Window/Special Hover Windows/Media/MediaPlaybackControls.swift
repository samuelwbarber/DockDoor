import SwiftUI

struct MediaPlaybackControls: View {
    @ObservedObject var mediaInfo: MediaInfo
    let isExpanded: Bool
    let showingLyrics: Bool
    let allowsSeekingByClick: Bool
    @Binding var lyricsMode: Bool
    @Binding var showingLyricsInFull: Bool

    init(mediaInfo: MediaInfo,
         isExpanded: Bool,
         showingLyrics: Bool,
         allowsSeekingByClick: Bool = true,
         lyricsMode: Binding<Bool> = .constant(false),
         showingLyricsInFull: Binding<Bool> = .constant(false))
    {
        self.mediaInfo = mediaInfo
        self.isExpanded = isExpanded
        self.showingLyrics = showingLyrics
        self.allowsSeekingByClick = allowsSeekingByClick
        _lyricsMode = lyricsMode
        _showingLyricsInFull = showingLyricsInFull
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: mediaInfo.isPlaying ? 0.25 : 1.0)) { _ in
            let time = mediaInfo.displayTime
            HStack(alignment: .center, spacing: 8) {
                Text(formatTime(time))

                SimpleProgressBar(
                    value: Binding(
                        get: { mediaInfo.displayTime },
                        set: { newValue in
                            mediaInfo.seek(to: newValue)
                        }
                    ),
                    range: 0 ... max(mediaInfo.duration, 1),
                    barColor: .primary.opacity(0.8),
                    backgroundColor: .secondary.opacity(0.8)
                )
                .frame(height: MediaControlsLayout.progressBarHeight)

                Text("-\(formatTime(max(0, mediaInfo.duration - time)))")
            }
            .font(.caption)
            .monospacedDigit()
        }
        .allowsHitTesting(allowsSeekingByClick)

        if isExpanded {
            VStack(spacing: 12) {
                playbackButtons

                HStack {
                    AudioDevicePickerView()

                    Spacer()

                    MediaLyricsButton(
                        mediaInfo: mediaInfo,
                        lyricsMode: $lyricsMode,
                        showingLyrics: $showingLyricsInFull,
                        isFullMode: true
                    )
                }
            }
        } else {
            playbackButtons
        }
    }

    private var playbackButtons: some View {
        MediaControlButtonRow(
            mediaInfo: mediaInfo,
            spacing: showingLyrics ? MediaControlsLayout.mediaButtonsSpacing - 5 : MediaControlsLayout.mediaButtonsSpacing
        )
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        let seconds = Int(seconds) % 60
        return String(format: "%d:%02d", minutes, abs(seconds))
    }
}
