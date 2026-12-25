import SwiftUI

struct CustomSourceSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let editingSource: SourceItem?
    var onSaved: ((SourceItem) -> Void)? = nil
    var onDeleted: ((String) -> Void)? = nil

    @State private var nameText: String = ""
    @State private var urlText: String = ""
    @State private var activeEditId: String? = nil
    @State private var errorMsg: String? = nil

    init(
        editingSource: SourceItem? = nil,
        onSaved: ((SourceItem) -> Void)? = nil,
        onDeleted: ((String) -> Void)? = nil
    ) {
        self.editingSource = editingSource
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        _nameText = State(initialValue: editingSource?.name ?? "")
        _urlText = State(initialValue: editingSource?.url ?? "")
        _activeEditId = State(initialValue: editingSource?.id)
    }

    private var isEditing: Bool { activeEditId != nil }

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Nhập tên hiển thị và đường dẫn playlist M3U / M3U8 cá nhân của bạn (lưu trực tiếp trên thiết bị này).")
                            .font(.footnote)
                            .foregroundColor(LxbTheme.textSecondary)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Tên nguồn hiển thị")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white.opacity(0.85))
                            TextField("VD: IPTV Nhà mình", text: $nameText)
                                .textInputAutocapitalization(.words)
                                .disableAutocorrection(true)
                                .foregroundColor(.white)
                                .padding(12)
                                .lxbGlassCard(cornerRadius: 10)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Đường dẫn M3U / M3U8")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white.opacity(0.85))
                            TextField("https://.../playlist.m3u", text: $urlText)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .disableAutocorrection(true)
                                .foregroundColor(.white)
                                .padding(12)
                                .lxbGlassCard(cornerRadius: 10)
                        }

                        if let err = errorMsg {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(err)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.orange)
                            }
                        }

                        HStack(spacing: 12) {
                            if let editId = activeEditId {
                                Button {
                                    appState.removeCustomSource(id: editId)
                                    onDeleted?(editId)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "trash.fill")
                                        Text("Xóa nguồn")
                                    }
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.red.opacity(0.82))
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }

                            Button {
                                saveAction()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isEditing ? "checkmark.circle.fill" : "plus.circle.fill")
                                    Text(isEditing ? "Lưu thay đổi" : "Lưu nguồn")
                                }
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(LxbTheme.accentCyan)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }

                        if editingSource == nil && !appState.customSources.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Nguồn M3U đã lưu (\(appState.customSources.count))")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.top, 8)

                                ForEach(appState.customSources) { src in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(src.name)
                                                .font(.subheadline.weight(.bold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text(src.url)
                                                .font(.caption2)
                                                .foregroundColor(LxbTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Button {
                                            activeEditId = src.id
                                            nameText = src.name
                                            urlText = src.url
                                            errorMsg = nil
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(LxbTheme.accentCyan)
                                                .frame(width: 34, height: 34)
                                                .lxbGlassCard(cornerRadius: 8)
                                        }
                                        Button {
                                            appState.removeCustomSource(id: src.id)
                                            if activeEditId == src.id {
                                                activeEditId = nil
                                                nameText = ""
                                                urlText = ""
                                            }
                                            onDeleted?(src.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(.red)
                                                .frame(width: 34, height: 34)
                                                .lxbGlassCard(cornerRadius: 8)
                                        }
                                    }
                                    .padding(12)
                                    .lxbGlassCard(cornerRadius: 12)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(isEditing ? "Sửa nguồn M3U" : "Thêm nguồn M3U")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                        .foregroundColor(LxbTheme.accentCyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func saveAction() {
        let res: (ok: Bool, source: SourceItem?, message: String)
        if let editId = activeEditId {
            res = appState.updateCustomSource(id: editId, name: nameText, url: urlText)
        } else {
            res = appState.addCustomSource(name: nameText, url: urlText)
        }
        if res.ok, let saved = res.source {
            errorMsg = nil
            onSaved?(saved)
            dismiss()
        } else {
            errorMsg = res.message
        }
    }
}
