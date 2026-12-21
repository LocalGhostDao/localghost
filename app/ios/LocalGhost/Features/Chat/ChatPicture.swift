import ImageIO
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A picture made ready to ask about: at most 1600 pixels a side, a JPEG with none of what the
/// camera wrote into it (the place, the time, the phone).
nonisolated enum ChatPicture {
  static func prepare(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
          ] as CFDictionary)
    else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }
}

struct CameraShot: UIViewControllerRepresentable {
  let onDone: (Data?) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(onDone) }

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_: UIImagePickerController, context _: Context) {}

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let onDone: (Data?) -> Void
    init(_ onDone: @escaping (Data?) -> Void) { self.onDone = onDone }

    func imagePickerController(_: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      onDone((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
    }

    func imagePickerControllerDidCancel(_: UIImagePickerController) { onDone(nil) }
  }
}

/// The person's Brave Search key, in the Keychain of this iPhone only.
enum SearchKey {
  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ai.localghost.app.search",
      kSecAttrAccount as String: "brave", kSecAttrSynchronizable as String: false,
    ]
  }

  static func load() -> String {
    var asked = query
    asked[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(asked as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
    return String(decoding: data, as: UTF8.self)
  }

  @discardableResult
  static func save(_ key: String) -> Bool {
    SecItemDelete(query as CFDictionary)
    if key.isEmpty { return true }
    var item = query
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    item[kSecValueData as String] = Data(key.utf8)
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }
}

struct SearchKeyField: View {
  @Environment(GhostTheme.self) private var theme
  @State private var key = ""

  var body: some View {
    SecureField("", text: $key, prompt: Text("Brave Search API key").foregroundStyle(theme.textDim))
      .font(theme.font(.callout))
      .textInputAutocapitalization(.never)
      .padding(14)
      .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
      .accessibilityLabel("Brave Search API key")
      .onAppear { key = SearchKey.load() }
      .onChange(of: key) { SearchKey.save(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }
}
