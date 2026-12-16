import SwiftUI
import SwiftData

struct AboutView: View {
    @Query private var routes: [Route]
    @AppStorage("scanWallEndpoint") private var scanWallEndpoint = ""
    @AppStorage(RoboflowHoldScanner.modelIdDefaultsKey) private var roboflowModelId = RoboflowHoldScanner.defaultModelId
    @State private var roboflowApiKeyDraft = ""
    @State private var hasStoredRoboflowKey = false
    private let repoURL = URL(string: "https://github.com/cozyyyaria/SendBeta")!
    @State private var storageUsed: String = "…"
    @State private var exportedDatasetURL: URL?
    @State private var exportedDatasetSummary: String?
    @State private var testingServer = false
    @State private var serverHealthMessage: String?
    @State private var serverHealthy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("About the app")
                    Text("Built for better beta")
                        .font(.system(size: 28, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.ink)
                    Text("A focused toolkit for climbers who want to move with intention.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow("SendBeta", color: .lime)
                    Text("Climb smarter.\nSend stronger.")
                        .font(.system(size: 26, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text("SendBeta turns every attempt into something you can learn from—without getting between you and the wall.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Version 1.0.0 · Fall 2026")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.lime)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.ink, in: RoundedRectangle(cornerRadius: 26, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow("Project details")
                    detailRow("Course", "COMP3074 · Mobile App Dev I")
                    Divider()
                    detailRow("Team", "Solo Developer")
                    Divider()
                    detailRow("Role", "Full-Stack Mobile")
                    Divider()
                    detailRow("Developer", "Ariana Cruz · 101346000")
                    Divider()
                    detailRow("College", "George Brown College")
                }
                .card()

                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow("Storage")
                    detailRow("Videos & photos on this iPhone", storageUsed)
                    Text("Deleting an attempt or route also deletes its video and photo.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                .card()

                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow("Hold Vision AI (Crux-Style Hold Masks)")
                    detailRow(
                        "Active AI Engine",
                        RoboflowHoldScanner.activeEngine.rawValue
                    )
                    detailRow(
                        "On-Device Core ML",
                        OnDeviceHoldDetector.isModelBundled ? "Bundled & Ready ✓ (Offline)" : "Not bundled (train free via Colab)"
                    )
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Roboflow Cloud AI (Free Tier · Instant Setup)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                        Text("Paste a free Roboflow API key and any climbing-holds Instance Segmentation model ID from Roboflow Universe (e.g. project-slug/1). Opening a route photo will pre-cut every hold invisibly like Crux.")
                            .font(.caption2)
                            .foregroundStyle(Color.muted)
                        TextField("Model ID (e.g. \(RoboflowHoldScanner.exampleModelId))", text: $roboflowModelId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                        HStack(spacing: 8) {
                            SecureField(hasStoredRoboflowKey ? "Saved securely in Keychain (paste to replace)" : "Paste Roboflow API Key", text: $roboflowApiKeyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                            Button("Save") {
                                RoboflowHoldScanner.saveApiKey(roboflowApiKeyDraft)
                                hasStoredRoboflowKey = !RoboflowHoldScanner.storedApiKey.isEmpty
                                roboflowApiKeyDraft = ""
                                Toast.show(hasStoredRoboflowKey ? "API key saved to iOS Keychain" : "API key cleared")
                            }
                            .buttonStyle(PrimaryButtonStyle(compact: true))
                            .disabled(roboflowApiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        HStack {
                            let cleanId = RoboflowHoldScanner.normalizeModelId(roboflowModelId)
                            Label(
                                hasStoredRoboflowKey && !cleanId.isEmpty ? "Keychain Ready · \(cleanId)" : "Paste API key above (stored encrypted in Keychain)",
                                systemImage: hasStoredRoboflowKey && !cleanId.isEmpty ? "lock.shield.fill" : "key.fill"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasStoredRoboflowKey && !cleanId.isEmpty ? Color.sbGreen : Color.muted)
                            Spacer()
                            if hasStoredRoboflowKey {
                                Button("Remove Key") {
                                    RoboflowHoldScanner.saveApiKey("")
                                    hasStoredRoboflowKey = false
                                    roboflowApiKeyDraft = ""
                                    Toast.show("API key removed from Keychain")
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.danger)
                            }
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom Vision Server URL (Optional — Modal / FastAPI)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.muted)
                        TextField("http://192.168.1.10:8000", text: $scanWallEndpoint)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                        HStack(spacing: 8) {
                            Button {
                                Task {
                                    testingServer = true
                                    let res = await AutoWallDetector.checkVisionServerHealth(endpoint: scanWallEndpoint)
                                    serverHealthy = res.ok
                                    serverHealthMessage = res.summary
                                    testingServer = false
                                }
                            } label: {
                                Label(testingServer ? "Checking…" : "Test Connection", systemImage: "antenna.radiowaves.left.and.right")
                            }
                            .buttonStyle(OutlineButtonStyle(compact: true))
                            .disabled(testingServer || scanWallEndpoint.trimmingCharacters(in: .whitespaces).isEmpty)

                            if !scanWallEndpoint.isEmpty {
                                Button("Clear") {
                                    scanWallEndpoint = ""
                                    serverHealthMessage = nil
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.danger)
                            }
                        }
                        if let msg = serverHealthMessage {
                            Text(msg)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(serverHealthy ? Color.sbGreen : Color.coral)
                        }
                    }
                    Divider()
                    Text("Export your verified route photos & hold polygons in YOLOv8-seg / YOLOv11-seg format to train a custom Core ML HoldSeg.mlpackage for your gym.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    if let url = exportedDatasetURL {
                        if let summary = exportedDatasetSummary {
                            Text(summary).font(.caption.weight(.semibold)).foregroundStyle(Color.sbGreen)
                        }
                        ShareLink(item: url) {
                            Label("Share YOLO-seg Dataset", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                    } else {
                        Button {
                            if let res = YOLODatasetExporter.exportDataset(routes: routes) {
                                exportedDatasetURL = res.url
                                exportedDatasetSummary = "Ready: \(res.routeCount) routes · \(res.holdCount) polygon holds"
                                Toast.show("Exported \(res.holdCount) holds across \(res.routeCount) routes")
                            } else {
                                Toast.show("Scan or annotate a route photo first to export a dataset")
                            }
                        } label: {
                            Label("Export All Annotated Routes (YOLO-seg)", systemImage: "doc.badge.arrow.up")
                        }
                        .buttonStyle(OutlineButtonStyle(compact: true))
                    }
                }
                .card()

                Link(destination: repoURL) {
                    Label("View GitHub repository", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(DarkButtonStyle())
            }
            .padding(20)
        }
        .background(Color.paper)
        .task {
            hasStoredRoboflowKey = !RoboflowHoldScanner.storedApiKey.isEmpty
            let bytes = await Task.detached { MediaFiles.storageUsedBytes() }.value
            storageUsed = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(Color.muted)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).multilineTextAlignment(.trailing)
        }
    }
}
