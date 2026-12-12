import SwiftUI

struct ActivityView: View {
    @Environment(Store.self) var store
    var body: some View {
        NavigationStack {
            List {
                if !store.waiting.isEmpty {
                    Section("Queued") { Tags(values: store.waiting) }
                }
                ForEach(store.events) { event in
                    NavigationLink {
                        EventDetails(event: event)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: event.outcome == "done" ? "checkmark.circle.fill" :
                                    (event.outcome == "running" ? "clock" : "exclamationmark.circle"))
                                .foregroundStyle(event.outcome == "failed" ? Color.orange : Color.lunar)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(event.label).bold()
                                HStack {
                                    Text(LocalizedStringKey(event.action))
                                    Text("·")
                                    Text(LocalizedStringKey(event.outcome))
                                }.font(.subheadline)
                                Text(event.started.formatted()).font(.caption).foregroundStyle(.secondary)
                                if store.active === event { OperationProgress() }
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
            .overlay {
                if store.events.isEmpty { ContentUnavailableView("No activity", systemImage: "waveform.path.ecg") }
            }
            .navigationTitle("Activity")
        }
    }
}

struct EventDetails: View {
    @Environment(Store.self) var store
    let event: Event
    @State private var confirm = false
    var body: some View {
        List {
            Text(event.started.formatted())
            Section("Steps") {
                ForEach(Array(event.stages.enumerated()), id: \.offset) { _, step in
                    Text(LocalizedStringKey(step))
                }
            }
            if store.active === event { OperationProgress() }
            if let issue = event.issue { Text(issue).font(.footnote.monospaced()).textSelection(.enabled) }
            if event.pending != nil {
                Button("Check result") { Task { await store.recover(event) } }.disabled(store.busy)
                Button("Forget pending result", role: .destructive) { confirm = true }.disabled(store.busy)
            }
        }
        .navigationTitle(event.label)
        .confirmationDialog("Check your device first. This cannot cancel an installation already started.", isPresented: $confirm, titleVisibility: .visible) {
            Button("Forget pending result", role: .destructive) { event.pending = nil; store.save() }
        }
    }
}
