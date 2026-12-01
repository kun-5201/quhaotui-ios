import PhotosUI
import SwiftUI
import UIKit

/// 自定义头像与名称（v1.0.6）：只存在本机、只在 App 里显示。
/// 站方 47 个接口里没有改头像/改昵称的接口（/User 只有 getUserInfo、restPassword、
/// bindPassword、taskStatistics），所以不改站方账号、不调任何接口；
/// 名称存 UserDefaults，头像存 Documents/customAvatar.jpg（最大边 512 的 JPEG）。
enum ProfileStore {
    static let displayNameKey = "qu.displayName"
    static let avatarVersionKey = "qu.avatarVersion"
    static let avatarFileName = "customAvatar.jpg"
    static let maxNameLength = 12

    static func avatarFileURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(avatarFileName)
    }

    static func loadAvatar() -> UIImage? {
        guard let data = try? Data(contentsOf: avatarFileURL()) else { return nil }
        return UIImage(data: data)
    }

    static func saveAvatar(_ image: UIImage) {
        let scaled = downscaled(image, maxDimension: 512)
        guard let data = scaled.jpegData(compressionQuality: 0.85) else { return }
        try? data.write(to: avatarFileURL(), options: .atomic)
        bumpAvatarVersion()
    }

    static func removeAvatar() {
        try? FileManager.default.removeItem(at: avatarFileURL())
        bumpAvatarVersion()
    }

    static func bumpAvatarVersion() {
        let v = UserDefaults.standard.integer(forKey: avatarVersionKey)
        UserDefaults.standard.set(v + 1, forKey: avatarVersionKey)
    }

    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
    }
}

/// 头像与名称编辑页：点首页头像/名称，或设置里「头像与名称」进来。
/// 名称最多 12 字，留空恢复默认（显示手机号掩码）；头像从相册选，
/// 选完立刻保存并在首页生效；「恢复默认头像」删掉本地头像文件。
struct ProfileEditView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ProfileStore.displayNameKey) private var displayName = ""
    @AppStorage(ProfileStore.avatarVersionKey) private var avatarVersion = 0

    @State private var nameDraft = ""
    @State private var avatarImage: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        avatarPreview
                        Spacer()
                    }
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Text("从相册选择头像")
                            .frame(maxWidth: .infinity)
                    }
                    if avatarImage != nil {
                        Button("恢复默认头像", role: .destructive) {
                            ProfileStore.removeAvatar()
                            avatarImage = nil
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                Section("显示名称") {
                    TextField("输入名称（最多 12 字）", text: $nameDraft)
                        .onChange(of: nameDraft) { newValue in
                            if newValue.count > ProfileStore.maxNameLength {
                                nameDraft = String(newValue.prefix(ProfileStore.maxNameLength))
                            }
                        }
                    Text("只在 App 里显示，不改站方账号；留空恢复默认（显示手机号）。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if let saveError {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
            .navigationTitle("头像与名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        displayName = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                }
            }
            .onAppear {
                nameDraft = displayName
                avatarImage = ProfileStore.loadAvatar()
            }
            .onChange(of: avatarVersion) { _ in
                avatarImage = ProfileStore.loadAvatar()
            }
            .onChange(of: pickerItem) { _ in
                Task { await loadPickedImage() }
            }
        }
    }

    private var avatarPreview: some View {
        Group {
            if let avatarImage {
                Image(uiImage: avatarImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 96, height: 96)
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.circle.fill")
                    .resizable()
                    .frame(width: 96, height: 96)
                    .foregroundColor(.gray)
            }
        }
    }

    private func loadPickedImage() async {
        guard let pickerItem else { return }
        do {
            if let data = try await pickerItem.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                ProfileStore.saveAvatar(image)
                avatarImage = ProfileStore.loadAvatar()
            } else {
                saveError = "读取照片失败，请重试"
            }
        } catch {
            saveError = "读取照片失败，请重试"
        }
    }
}
