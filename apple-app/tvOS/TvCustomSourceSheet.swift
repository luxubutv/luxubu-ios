import SwiftUI

struct TvCustomSourceSheet: View {
    @EnvironmentObject var appState: TvAppState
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
        ZStack {
            TvTheme.backgroundGradient

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack {
                        Text(isEditing ? "Sửa nguồn M3U cá nhân" : "Thêm nguồn M3U cá nhân")
                            .font(.title2.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("Đóng")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                    }

                    Text("Nhập tên hiển thị và đường dẫn playlist M3U / M3U8 cá nhân của bạn (lưu trực tiếp trên Apple TV này).")
                        .font(.callout)
                        .foregroundColor(TvTheme.textSecondary)

                    VStack(alignment: .leading, spacing: 14) {
                        Text("Tên nguồn hiển thị")
                            .font(.headline)
                            .foregroundColor(.white.opacity(0.9))
                        TextField("VD: IPTV Nhà mình", text: $nameText)
                            .disableAutocorrection(true)

                        Text("Đường dẫn M3U / M3U8")
                            .font(.headline)
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.top, 8)
                        TextField("https://.../playlist.m3u", text: $urlText)
                            .disableAutocorrection(true)
                    }
                    .padding(28)
                    .tvGlassCard(cornerRadius: 20)

                    if let err = errorMsg {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(err)
                                .font(.headline)
                                .foregroundColor(.orange)
                        }
                    }

                    HStack(spacing: 22) {
                        Button {
                            saveAction()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isEditing ? "checkmark.circle.fill" : "plus.circle.fill")
                                Text(isEditing ? "Lưu thay đổi" : "Lưu nguồn")
                            }
                            .font(.headline.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 42)
                            .padding(.vertical, 18)
                        }
                        .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))

                        if let editId = activeEditId {
                            Button {
                                appState.removeCustomSource(id: editId)
                                onDeleted?(editId)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "trash.fill")
                                    Text("Xóa nguồn này")
                                }
                                .font(.headline.weight(.bold))
                                .foregroundColor(.red)
                                .padding(.horizontal, 36)
                                .padding(.vertical, 18)
                            }
                            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                        }

                        if isEditing && editingSource == nil {
                            Button {
                                activeEditId = nil
                                nameText = ""
                                urlText = ""
                                errorMsg = nil
                            } label: {
                                Text("Hủy sửa")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 32)
                                    .padding(.vertical, 18)
                            }
                            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                        }
                    }

                    if editingSource == nil && !appState.customSources.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Nguồn M3U đã lưu (\(appState.customSources.count))")
                                .font(.title3.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.top, 10)

                            ForEach(appState.customSources) { src in
                                HStack(spacing: 20) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(src.name)
                                            .font(.headline)
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Text(src.url)
                                            .font(.caption)
                                            .foregroundColor(TvTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        activeEditId = src.id
                                        nameText = src.name
                                        urlText = src.url
                                        errorMsg = nil
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "pencil")
                                            Text("Sửa")
                                        }
                                        .font(.callout.weight(.bold))
                                        .foregroundColor(TvTheme.accentCyan)
                                        .padding(.horizontal, 24)
                                        .padding(.vertical, 12)
                                    }
                                    .buttonStyle(TvFocusCardStyle(cornerRadius: 14))

                                    Button {
                                        appState.removeCustomSource(id: src.id)
                                        if activeEditId == src.id {
                                            activeEditId = nil
                                            nameText = ""
                                            urlText = ""
                                        }
                                        onDeleted?(src.id)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "trash")
                                            Text("Xóa")
                                        }
                                        .font(.callout.weight(.bold))
                                        .foregroundColor(.red)
                                        .padding(.horizontal, 24)
                                        .padding(.vertical, 12)
                                    }
                                    .buttonStyle(TvFocusCardStyle(cornerRadius: 14))
                                }
                                .padding(20)
                                .tvGlassCard(cornerRadius: 16)
                            }
                        }
                    }
                }
                .padding(54)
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
