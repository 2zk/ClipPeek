import AppKit
import ClipPeekCore

/// URL のページ情報（題・説明・アイコン）を取る（SPEC 5.3）。
/// Cookie や履歴を残さない接続で、ページの先頭だけを読む
final class LinkPreviewService {
    static let shared = LinkPreviewService()

    struct Result {
        var info: PageInfo
        var icon: NSImage?
    }

    enum State {
        case loading
        case done(Result)
        case failed(String)
    }

    private(set) var states: [URL: State] = [:]
    /// 取り終えた順。古いものから捨てて、起動している間に増え続けないようにする
    private var finished: [URL] = []
    private static let maxStates = 200
    private var waiting: [URL: [() -> Void]] = [:]

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 12
        c.httpAdditionalHeaders = ["User-Agent": "ClipPeek (link preview)", "Accept": "text/html,application/xhtml+xml"]
        return URLSession(configuration: c)
    }()

    private static let maxPageBytes = 1_000_000
    private static let maxIconBytes = 512_000

    func state(for url: URL) -> State? { states[url] }

    /// 取りに行く。終わったら（すでに取ってあればすぐに）changed を呼ぶ。
    /// automatic のときは、転送先がログイン・確認用などのアドレスなら、そこへは行かない
    func fetch(_ url: URL, automatic: Bool = false, changed: @escaping () -> Void) {
        if case .loading? = states[url] {
            waiting[url, default: []].append(changed)
            return
        }
        if case .done? = states[url] { changed(); return }
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            states[url] = .failed(L("http・https 以外の URL です", "Not an http or https URL"))
            changed()
            return
        }
        // 自動のときは、呼び出し元でも確かめているが、ここでも社内・手元のアドレスやログイン用などには行かない
        guard !(automatic && LinkPolicy.isSensitive(url)) else {
            changed()
            return
        }
        states[url] = .loading
        waiting[url] = [changed]
        changed()
        let session = self.session
        Task {
            let result: State
            do {
                let (data, response) = try await Self.download(url, session: session, limit: Self.maxPageBytes,
                                                               refusesSensitive: automatic, accept: { $0.contains("html") })
                // 読み解くのは裏で行う（ページの作りによって時間がかかっても、パネルを止めないように）
                let encoding = response.textEncodingName, base = response.url ?? url
                let info = await Task.detached(priority: .userInitiated) {
                    PageInfo.parse(html: PageInfo.decodeHTML(data, encodingName: encoding), baseURL: base)
                }.value
                result = .done(Result(info: info, icon: nil))
            } catch let e as FetchError {
                result = .failed(e.message)
            } catch {
                result = .failed(error.localizedDescription)
            }
            await MainActor.run {
                self.finish(url, result)
                if case .done(let r) = result, let iconURL = r.info.iconURL { self.fetchIcon(iconURL, for: url, automatic: automatic) }
            }
        }
    }

    struct FetchError: Error {
        let message: String
    }

    /// 転送のたびに行き先を確かめる
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        /// 社内・手元のアドレスやログイン用などへの転送を断る
        let refusesSensitive: Bool
        /// 断るときも、行ってよいホスト
        let trustedHost: String?
        init(refusesSensitive: Bool, trustedHost: String?) {
            self.refusesSensitive = refusesSensitive
            self.trustedHost = trustedHost
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let u = request.url, let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  !(refusesSensitive && LinkPolicy.isSensitive(u)) || (trustedHost != nil && u.host?.lowercased() == trustedHost) else {
                return completionHandler(nil)
            }
            completionHandler(request)
        }
    }

    /// 少しずつ受け取り、上限を超えたらそこで打ち切る（Range を無視するサーバーでも、大きなファイルを受け続けない）
    private static func download(_ url: URL, session: URLSession, limit: Int, refusesSensitive: Bool, trustedHost: String? = nil,
                                 accept: (String) -> Bool) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: req, delegate: RedirectGuard(refusesSensitive: refusesSensitive, trustedHost: trustedHost))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError(message: http.statusCode >= 300 && http.statusCode < 400
                             ? L("ログインなどへの転送のため、取りに行きませんでした", "Not fetched because it redirects (e.g. to a login page)") : L("ページを読めませんでした（\(http.statusCode)）", "Couldn't load the page (\(http.statusCode))"))
        }
        guard let mime = response.mimeType, accept(mime) else {
            bytes.task.cancel()
            throw FetchError(message: L("HTML のページではありません", "Not an HTML page"))
        }
        var data = Data()
        data.reserveCapacity(min(limit, 256 * 1024))
        for try await b in bytes {
            data.append(b)
            if data.count >= limit { bytes.task.cancel(); break }
        }
        return (data, response)
    }

    private func finish(_ url: URL, _ state: State) {
        states[url] = state
        finished.removeAll { $0 == url }
        finished.append(url)
        if finished.count > Self.maxStates { states[finished.removeFirst()] = nil }
        let callbacks = waiting.removeValue(forKey: url) ?? []
        callbacks.forEach { $0() }
    }

    private func fetchIcon(_ iconURL: URL, for page: URL, automatic: Bool) {
        // アイコンの場所はページが決めるので、社内・手元のアドレスなどには行かない（ページと同じホストなら、ページを開いたのと同じなのでよい）
        guard let scheme = iconURL.scheme?.lowercased(), ["http", "https"].contains(scheme),
              !LinkPolicy.isSensitive(iconURL) || iconURL.host?.lowercased() == page.host?.lowercased() else { return }
        // 転送先もページやアイコンのサーバーが決めるので、押して取るときも同じように確かめる
        let session = self.session, trusted = automatic ? nil : page.host?.lowercased()
        Task {
            guard let (data, _) = try? await Self.download(iconURL, session: session, limit: Self.maxIconBytes + 1, refusesSensitive: true, trustedHost: trusted,
                                                           accept: { $0.hasPrefix("image/") || $0 == "application/octet-stream" }),
                  data.count <= Self.maxIconBytes, let img = NSImage(data: data) else { return }
            await MainActor.run {
                guard case .done(var r) = self.states[page] else { return }
                r.icon = img
                self.states[page] = .done(r)
                NotificationCenter.default.post(name: .linkPreviewUpdated, object: page)
            }
        }
    }
}
