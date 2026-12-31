import AppKit
import Vision

// MARK: - QR コードの読み取り（SPEC 9.1）。読み取りは Mac の中だけで行う

nonisolated enum BarcodeReader {
    /// 画像に写った QR コードの内容。なければ空。重いので、メインの処理から呼ばない
    static func readQR(_ image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    /// 裏で読み取り、メインで結果を返す
    @MainActor static func readQRAsync(_ image: CGImage, completion: @escaping @MainActor (Result<[String], Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try readQR(image) }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
