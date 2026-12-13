import SwiftUI

struct MediaProbe: Decodable {
    struct Bitrate: Decodable {
        let bps: Int64
        let estimated: Bool

        var displayValue: String? {
            guard bps > 0 else { return nil }
            let rate = Double(bps)
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
            let value = rate >= 1_000_000
                ? String(localized: "\((rate / 1_000_000).formatted(format)) Mb/s")
                : String(localized: "\((rate / 1_000).formatted(format)) kb/s")
            return estimated ? String(localized: "\(value) (estimated)") : value
        }
    }

    struct Video: Decodable {
        let codec: String?
        let profile: String?
        let level: String?
        let width: Int?
        let height: Int?
        let dar: String?
        let fps: Double?
        let scan: String?
        let bitDepth: Int?
        let chroma: String?
        let hdr: String?
        let dvProfile: String?
        let colorSpace: String?
        let primaries: String?
        let transfer: String?
        let bitrate: Bitrate?

        var resolution: String? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return "\(width) × \(height)"
        }

        var hdrFormat: String? {
            guard let hdr, !hdr.isEmpty else { return nil }
            guard let dvProfile, !dvProfile.isEmpty else { return hdr }
            return String(localized: "\(hdr) (Profile \(dvProfile))")
        }
    }

    struct Audio: Decodable {
        let language: String?
        let title: String?
        let codec: String?
        let profile: String?
        let layout: String?
        let channels: Int?
        let sampleRate: Int?
        let bitDepth: Int?
        let bitrate: Bitrate?
        let `default`: Bool?
        let forced: Bool?
        let commentary: Bool?

        var format: String? {
            let values = [codec?.uppercased(), profile].compactMap { $0 }.filter { !$0.isEmpty }
            guard let first = values.first else { return nil }
            if let profile, values.count > 1, profile.localizedCaseInsensitiveContains(first) { return profile }
            return values.joined(separator: " · ")
        }

        var channelConfiguration: String? {
            if let layout, !layout.isEmpty {
                if layout == "stereo" { return String(localized: "Stereo") }
                if layout == "mono" { return String(localized: "Mono") }
                return layout
            }
            guard let channels, channels > 0 else { return nil }
            return channels == 1 ? String(localized: "1 channel") : String(localized: "\(channels) channels")
        }

        var isCommentary: Bool {
            commentary == true || title?.localizedCaseInsensitiveContains("commentary") == true
        }
    }

    struct Subtitle: Decodable {
        let language: String?
        let title: String?
        let format: String?
        let external: Bool?
        let `default`: Bool?
        let forced: Bool?
        let sdh: Bool?
    }

    let container: String?
    let size: Int64?
    let durationMs: Int64?
    let bitrate: Bitrate?
    let video: [Video]
    let audio: [Audio]
    let subtitles: [Subtitle]
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case container, size, durationMs, bitrate, video, audio, subtitles, error
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        container = try? fields.decode(String.self, forKey: .container)
        size = try? fields.decode(Int64.self, forKey: .size)
        durationMs = try? fields.decode(Int64.self, forKey: .durationMs)
        bitrate = try? fields.decode(Bitrate.self, forKey: .bitrate)
        video = (try? fields.decode([Video].self, forKey: .video)) ?? []
        audio = (try? fields.decode([Audio].self, forKey: .audio)) ?? []
        subtitles = (try? fields.decode([Subtitle].self, forKey: .subtitles)) ?? []
        error = try? fields.decode(String.self, forKey: .error)
    }

    var hasTechnicalDetails: Bool {
        error == nil && (!video.isEmpty || !audio.isEmpty || !subtitles.isEmpty
                         || container?.isEmpty == false || (durationMs ?? 0) > 0 || (bitrate?.bps ?? 0) > 0)
    }
}

struct MediaInformationDisclosure<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack {
                    Label("Media Information", systemImage: "info.circle")
                        .font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("media-information")

            if expanded {
                VStack(alignment: .leading, spacing: 14, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct ShowMediaInformation: View {
    @ObservedObject var library: MediaLibrary
    @State private var selectedEpisodeID: Int64?

    var body: some View {
        let episodes = library.episodes
        let episode = episodes.first { $0.id == selectedEpisodeID }
            ?? episodes.first(where: \.onDisk)
            ?? episodes.first
        let selection = Binding(get: { episode?.id }, set: { selectedEpisodeID = $0 })

        Group {
            if let episode {
                Picker("Episode", selection: selection) {
                    ForEach(episodes) { item in
                        let label = item.episodeNo.map { String(localized: "\($0). \(item.title)") } ?? item.title
                        Text(label).tag(Optional(item.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("media-information-episode")

                if let detail = library.inspectedEpisode, detail.item.id == episode.id {
                    EpisodeFileInformation(detail: detail).id(episode.id)
                } else if let error = library.inspectedEpisodeError {
                    Text(error).foregroundStyle(.secondary)
                } else {
                    ProgressView("Loading media information…").controlSize(.small)
                }
            } else if let error = library.episodeError {
                Text(error).foregroundStyle(.secondary)
            } else if library.isLoadingEpisodes {
                ProgressView("Loading episodes…").controlSize(.small)
            } else {
                Text("No episodes found").foregroundStyle(.secondary)
            }
        }
        .task(id: episode?.id) {
            guard !Task.isCancelled else { return }
            library.inspectEpisode(episode?.id)
        }
        .onDisappear { library.stopInspectingEpisode(episode?.id) }
    }
}

private struct EpisodeFileInformation: View {
    let detail: VideoDetail
    @State private var selectedFileID: Int64?

    var body: some View {
        if let file = detail.playbackFile(selectedID: selectedFileID) {
            if detail.files.count > 1 {
                let selection = Binding(get: { file.id }, set: { selectedFileID = $0 })
                Picker("Playback File", selection: selection) {
                    ForEach(detail.files) { choice in
                        let format = choice.galleryChoice
                        let label = [format.title, format.details]
                            .filter { !$0.isEmpty }.joined(separator: " · ")
                        Text(label).tag(choice.id)
                    }
                }
                .pickerStyle(.menu)
            }
            MediaInformationView(file: file).id(file.id)
        } else {
            Text("No playback file is available for this episode.").foregroundStyle(.secondary)
        }
    }
}

struct MediaInformationView: View {
    let file: VideoLibraryFile

    var body: some View {
        if let probe = file.probe, probe.hasTechnicalDetails {
            if !probe.video.isEmpty {
                section("Video") {
                    ForEach(probe.video.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        if probe.video.count > 1 { Text("Video Track \(index + 1)").font(.subheadline) }
                        video(probe.video[index])
                    }
                }
                Divider()
            }
            section("Audio") {
                if probe.audio.isEmpty {
                    Text("No audio tracks").foregroundStyle(.secondary)
                } else {
                    ForEach(probe.audio.indices, id: \.self) { index in
                        audio(probe.audio[index], index: index)
                    }
                }
            }
            Divider()
            section("Subtitles") {
                if probe.subtitles.isEmpty {
                    Text("No subtitle tracks").foregroundStyle(.secondary)
                } else {
                    ForEach(probe.subtitles.indices, id: \.self) { index in
                        subtitle(probe.subtitles[index], index: index)
                    }
                }
            }
            Divider()
        } else {
            Text("Technical information is unavailable for this file.").foregroundStyle(.secondary)
        }
        section("File") {
            let probe = file.probe
            let size = (probe?.size ?? 0) > 0 ? (probe?.size ?? 0) : file.size
            properties {
                property("Container", file.format.isEmpty ? nil : file.format)
                property("Size", size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : nil)
                property("Duration", duration(probe?.durationMs))
                property("Overall Bitrate", probe?.bitrate?.displayValue)
            }
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func properties<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4, content: content)
            .font(.callout)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private func property(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary)
                Text(value)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func video(_ video: MediaProbe.Video) -> some View {
        properties {
            property("Resolution", video.resolution)
            property("Aspect Ratio", video.dar)
            property("Codec", video.codec?.uppercased())
            property("Profile", video.profile)
            property("Level", video.level)
            property("Bitrate", video.bitrate?.displayValue)
            property("Frame Rate", video.fps.flatMap { fps in
                fps > 0 ? String(localized: "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps") : nil
            })
            property("Scan Type", video.scan)
            property("Bit Depth", bitDepth(video.bitDepth))
            property("Chroma Subsampling", video.chroma)
            property("HDR", video.hdrFormat)
            property("Color Space", video.colorSpace)
            property("Color Primaries", video.primaries)
            property("Transfer Function", video.transfer)
        }
    }

    private func audio(_ track: MediaProbe.Audio, index: Int) -> some View {
        let language = languageName(track.language)
        return DisclosureGroup {
            properties {
                property("Language", language)
                property("Track Title", track.title)
                property("Codec and Profile", track.format)
                property("Channels", track.channelConfiguration)
                property("Bitrate", track.bitrate?.displayValue)
                property("Sample Rate", track.sampleRate.flatMap { rate in
                    rate > 0 ? String(localized: "\((Double(rate) / 1_000).formatted(.number)) kHz") : nil
                })
                property("Bit Depth", bitDepth(track.bitDepth))
            }
            .padding(.leading, 14)
            .padding(.bottom, 4)
        } label: {
            trackSummary(language ?? String(localized: "Audio Track \(index + 1)"),
                         details: [track.format, track.channelConfiguration],
                         flags: [track.default == true ? String(localized: "Default") : nil,
                                 track.forced == true ? String(localized: "Forced") : nil,
                                 track.isCommentary ? String(localized: "Commentary") : nil])
        }
    }

    private func subtitle(_ track: MediaProbe.Subtitle, index: Int) -> some View {
        trackSummary(languageName(track.language) ?? String(localized: "Subtitle Track \(index + 1)"),
                     details: [track.format, track.title],
                     flags: [track.forced == true ? String(localized: "Forced") : nil,
                             track.sdh == true ? String(localized: "SDH") : nil,
                             track.default == true ? String(localized: "Default") : nil,
                             track.external == true ? String(localized: "External") : nil])
    }

    private func trackSummary(_ title: String, details: [String?], flags: [String?]) -> some View {
        let summary = details.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let badges = flags.compactMap { $0 }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).fontWeight(.medium)
                if !summary.isEmpty { Text(summary).foregroundStyle(.secondary) }
            }
            if !badges.isEmpty {
                HStack(spacing: 4) {
                    ForEach(badges, id: \.self) { badge in
                        Text(badge)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func bitDepth(_ bits: Int?) -> String? {
        guard let bits, bits > 0 else { return nil }
        return String(localized: "\(bits) bit")
    }

    private func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code != "und" else { return nil }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private func duration(_ milliseconds: Int64?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        return Duration.milliseconds(milliseconds).formatted(.time(pattern: .hourMinuteSecond))
    }
}
