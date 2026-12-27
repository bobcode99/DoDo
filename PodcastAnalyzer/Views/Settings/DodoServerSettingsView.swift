//
//  DodoServerSettingsView.swift
//  PodcastAnalyzer
//
//  Pairs with the user's DoDo Server and says what it is doing. Opened from
//  Settings, or as a sheet by the QR code on the server's page.
//

#if os(iOS)
import SwiftUI

struct DodoServerSettingsView: View {
  /// From the QR code. Filled in but not sent: a link alone must not hand the
  /// user's shows to whoever made it.
  var offer: DodoServer.Offer?

  @Bindable private var server = DodoServer.shared
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var code = ""
  @State private var isPairing = false
  @State private var pairingError: String?
  @State private var confirmsRemoval = false

  private let guide = URL(string: "https://github.com/bobcode99/dodo-server")!

  var body: some View {
    Form {
      if server.isPaired { paired } else { unpaired }
    }
    .navigationTitle("DoDo Server")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if offer != nil {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
      }
    }
    .task {
      address = offer?.address ?? address
      code = offer?.code ?? code
      await server.sync()
    }
    .onDisappear { Task { await server.sync() } }
  }

  // MARK: - Pairing

  @ViewBuilder
  private var unpaired: some View {
    Section {
      TextField("Address", text: $address, prompt: Text(verbatim: "192.168.1.20:8787"))
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
      TextField("Code", text: $code)
        .textInputAutocapitalization(.characters)
      Button(action: pair) {
        HStack {
          Text("Connect")
          Spacer()
          if isPairing { ProgressView() }
        }
      }
      .disabled(address.isEmpty || code.isEmpty || isPairing)
      if let pairingError {
        Label(pairingError, systemImage: "exclamationmark.circle.fill")
          .foregroundStyle(.red)
          .font(.footnote)
      }
    } footer: {
      Text("A computer at home can transcribe and analyze new episodes before you open DoDo. It gets the feed addresses of the shows you auto-transcribe and your analysis instructions. Scan the code on its page with the Camera app, or type it here.")
    }
    .autocorrectionDisabled()

    Section { Link("Setup Guide", destination: guide) }
  }

  private func pair() {
    isPairing = true
    pairingError = nil
    Task {
      do { try await server.pair(address: address, code: code) } catch {
        pairingError = error.localizedDescription
      }
      isPairing = false
    }
  }

  // MARK: - Paired

  @ViewBuilder
  private var paired: some View {
    Section {
      statusLine
      LabeledContent("Address", value: server.address ?? "")
    }

    if case .connected(let status) = server.state, !status.problems.isEmpty {
      Section("Problems") {
        ForEach(Array(status.problems.enumerated()), id: \.offset) { _, problem in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: problem.title).lineLimit(1)
            Text(LocalizedStringKey(problem.message))
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(4)
          }
          .accessibilityElement(children: .combine)
        }
        Button("Try Again") { Task { await server.retryFailed() } }
      }
    }

    Section {
      Stepper(value: $server.dailyAnalysisLimit, in: 0...50) {
        LabeledContent("Analyses per Day", value: server.dailyAnalysisLimit, format: .number)
      }
      NavigationLink("Automatic Transcription") { AutoTranscribeManagementView() }
    } footer: {
      Text("The server takes the shows you auto-transcribe. Turn analysis off for a show in its settings.")
    }

    Section {
      Button("Remove Server", role: .destructive) { confirmsRemoval = true }
        .confirmationDialog("Remove Server?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
          Button("Remove Server", role: .destructive) { Task { await server.remove() } }
        } message: {
          Text("Transcripts and analyses you already have stay.")
        }
    }
  }

  @ViewBuilder
  private var statusLine: some View {
    switch server.state {
    case .unknown:
      Label("Connecting…", systemImage: "circle.dotted").foregroundStyle(.secondary)
    case .unreachable:
      Label("Can't reach the server. DoDo keeps trying.", systemImage: "wifi.slash").foregroundStyle(.secondary)
    case .rejected:
      Label("The server no longer knows this phone. Remove it and connect again.", systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
    case .connected(let status):
      VStack(alignment: .leading, spacing: 2) {
        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        Group {
          let open = status.waiting + status.running
          if open > 0 { Text("\(open) in progress") } else { Text("Nothing left to do") }
          if status.aiConfigured {
            Text("\(status.analysesToday) of \(server.dailyAnalysisLimit) analyses today")
          } else {
            Text("Transcripts only: no AI is set up on the server.")
          }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
    }
  }
}
#endif
