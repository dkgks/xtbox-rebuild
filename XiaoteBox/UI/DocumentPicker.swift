//
//  DocumentPicker.swift
//  小特盒子2.0
//
//  选固件：UI 回退到「导入模式」的 UIDocumentPickerViewController。
//
//  为什么不用 SwiftUI 的 fileImporter / asCopy: false：
//  这两条都是 in-place（就地打开）。当文件提供方给不出可读的就地 URL（iCloud 未下载完、
//  「我的 iPhone」里某些来源的文件、部分第三方文件 App），表现就是
//  「目录能进、文件点得动、但点了没反应、也不回 App」——系统既不回调也不报错。
//  `init(documentTypes:in: .import)` 是老 API，语义是「把选中的文件复制进沙盒」，
//  不依赖就地打开，也不挑类型（public.item 是所有文件类型的根），最稳。
//

import SwiftUI
import UniformTypeIdentifiers

struct DocumentPicker: UIViewControllerRepresentable {

    /// 选中的文件 URL（可多选时只取第一个）
    var onPick: ([URL]) -> Void

    init(onPick: @escaping ([URL]) -> Void) {
        self.onPick = onPick
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // public.item = 所有文件类型的根；.import = 复制一份进 App 沙盒
        let vc = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {

        private let parent: DocumentPicker

        init(parent: DocumentPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        @available(iOS, deprecated: 11.0)
        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentAt url: URL) {
            parent.onPick([url])
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onPick([])
        }
    }
}
