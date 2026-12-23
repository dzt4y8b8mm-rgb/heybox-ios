import SwiftUI
import UIKit

/// 分享面板要的东西，包一层好配 `.sheet(item:)`。
struct ShareTarget: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板：里面有「存储到文件」，装了 SideStore/AltStore 也会有「用 SideStore 打开」。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// 设置 → 已下载：列出应用内下过的文件，左滑能删除或交给别的 App。
struct DownloadsView: View {

    @ObservedObject private var center = DownloadCenter.shared
    @State private var items: [DownloadItem] = []
    @State private var share: ShareTarget?
    @State private var pendingDelete: DownloadItem?
    @State private var toast: String?

    var body: some View {
        List {
            if let active = center.active {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Text(active.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if active.progress >= 0 {
                                Text("\(Int(active.progress * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("下载中")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if active.progress >= 0 {
                            ProgressView(value: active.progress)
                        } else {
                            ProgressView()
                        }
                        Button(role: .destructive) {
                            center.cancel()
                        } label: {
                            Text("取消下载").font(.footnote)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if items.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("还没有下载过文件")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("检查更新时点「下载更新」，IPA 会存到这里，也能在「文件」App 的「盒签」文件夹里找到。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(items) { item in
                        Button {
                            share = ShareTarget(url: item.url)
                        } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = item
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                share = ShareTarget(url: item.url)
                            } label: {
                                Label("打开", systemImage: "square.and.arrow.up")
                            }
                            .tint(.blue)
                        }
                    }
                } footer: {
                    Text("左滑可以删除，或者点一下选择用哪个 App 打开（存储到文件 / SideStore / AltStore）。装包选 SideStore 就行，别用那种直接跳转的链接，SideStore 会认错 bundle id。")
                }
            }
        }
        .navigationTitle("已下载")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of: center.storedCount) { _ in reload() }
        .sheet(item: $share) { target in
            ShareSheet(items: [target.url])
        }
        .alert("删除这个文件？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let item = pendingDelete {
                    DownloadStore.delete(item)
                    LogStore.info("download", "删除文件 \(item.name)")
                    reload()
                    center.refreshStoredCount()
                    flash("已删除 \(item.name)")
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete?.name ?? "")
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
    }

    private func row(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.url.pathExtension.lowercased() == "ipa" ? "shippingbox.fill" : "doc.fill")
                .font(.system(size: 17))
                .foregroundStyle(.orange)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(item.sizeText) · \(item.dateText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "square.and.arrow.up")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func reload() {
        items = DownloadStore.items()
    }

    private func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toast == text { toast = nil }
        }
    }
}
