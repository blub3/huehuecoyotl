import HuehuecoyotlPlayback
import SwiftUI

struct OpenURLSheet: View {
    let open: (MediaSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var addressFocused: Bool
    @State private var address = ""
    @State private var showsValidationError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open URL")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Enter a direct HTTPS link to a media file or HLS stream.")
                .foregroundStyle(.secondary)
            TextField("Media URL", text: $address, prompt: Text("https://example.com/video.m3u8"))
                .labelsHidden()
                .focused($addressFocused)
                .onChange(of: address) { _ in showsValidationError = false }
            if showsValidationError {
                Text("Enter a valid HTTPS URL without a username or password.")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 450)
        .onAppear { addressFocused = true }
    }

    private func submit() {
        guard let source = MediaSource(httpsAddress: address) else {
            showsValidationError = true
            addressFocused = true
            return
        }
        dismiss()
        open(source)
    }
}
