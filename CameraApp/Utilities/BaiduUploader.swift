//
//  BaiduUploader.swift
//  CameraApp
//
//  百度网盘上传工具类
//  路径: CameraApp/Utilities/BaiduUploader.swift
//

import Foundation
import UIKit
import CryptoKit

// MARK: - 百度网盘配置

struct BaiduConfig {
    /// 从 Secrets.plist 读取凭据（避免硬编码泄露）
    private static func loadSecret(_ key: String) -> String {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url) as? [String: String],
              let value = dict[key], !value.isEmpty, !value.hasPrefix("YOUR_") else {
            print("[BaiduConfig] ⚠️ \(key) 未配置，请在 Secrets.plist 中填写")
            return ""
        }
        return value
    }

    static let appKey: String = loadSecret("BaiduAppKey")
    static let secretKey: String = loadSecret("BaiduSecretKey")
    static let redirectURI = "oob"
    static let authURL = "https://openapi.baidu.com/oauth/2.0/authorize"
    static let tokenURL = "https://openapi.baidu.com/oauth/2.0/token"
    static let uploadURL = "https://d.pcs.baidu.com/rest/2.0/pcs/file"
    static let precreateURL = "https://pan.baidu.com/rest/2.0/xpan/file"
}

// MARK: - 上传错误

enum BaiduUploadError: Error, LocalizedError {
    case notAuthorized
    case tokenRefreshFailed(String)
    case fileReadFailed
    case uploadFailed(String)
    case networkError(Error)

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "未登录百度网盘"
        case .tokenRefreshFailed(let msg): return "登录已过期: \(msg)"
        case .fileReadFailed: return "读取本地文件失败"
        case .uploadFailed(let msg): return "上传失败: \(msg)"
        case .networkError(let error): return "网络错误: \(error.localizedDescription)"
        }
    }
}

// MARK: - 百度网盘上传工具类

final class BaiduUploader: NSObject {

    static let shared = BaiduUploader()

    private override init() { super.init() }

    private static let accessTokenKey = "baiduAccessToken"
    private static let refreshTokenKey = "baiduRefreshToken"
    private static let tokenExpireKey = "baiduTokenExpireTime"
    /// 百度网盘分片大小：4MB
    private static let blockSize = 4 * 1024 * 1024
    /// token 提前 60 秒刷新，避免临界过期
    private static let tokenRefreshBuffer: TimeInterval = 60

    /// 文件读取与 MD5 计算专用队列，避免阻塞主线程
    private let ioQueue = DispatchQueue(label: "com.cameraapp.baidu.io", qos: .userInitiated)

    /// token 刷新串行队列，避免并发刷新
    private let tokenQueue = DispatchQueue(label: "com.cameraapp.baidu.token")
    private var isRefreshingToken = false
    private var tokenWaiters: [(Result<String, BaiduUploadError>) -> Void] = []

    // MARK: - 授权URL

    /// 获取 OAuth 授权页面 URL
    func authorizationURL() -> URL? {
        var components = URLComponents(string: BaiduConfig.authURL)
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: BaiduConfig.appKey),
            URLQueryItem(name: "redirect_uri", value: BaiduConfig.redirectURI),
            URLQueryItem(name: "scope", value: "basic,netdisk"),
            URLQueryItem(name: "display", value: "mobile")
        ]
        return components?.url
    }

    // MARK: - 获取 Access Token

    /// 用授权码换取 Access Token
    func exchangeCodeForToken(
        code: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        var components = URLComponents(string: BaiduConfig.tokenURL)
        components?.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: BaiduConfig.appKey),
            URLQueryItem(name: "client_secret", value: BaiduConfig.secretKey),
            URLQueryItem(name: "redirect_uri", value: BaiduConfig.redirectURI)
        ]

        guard let url = components?.url else {
            completion(false, "无效的 Token URL")
            return
        }

        let task = URLSession.shared.dataTask(with: url) { data, response, error in
            DispatchQueue.main.async {
                if let error = error {
                    completion(false, error.localizedDescription)
                    return
                }

                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    completion(false, "解析响应失败")
                    return
                }

                if let accessToken = json["access_token"] as? String,
                   let refreshToken = json["refresh_token"] as? String {
                    self.storeToken(
                        accessToken: accessToken,
                        refreshToken: refreshToken,
                        expiresIn: Self.parseExpiresIn(json["expires_in"])
                    )
                    print("[BaiduUploader] 授权成功，access_token: \(accessToken.prefix(10))...")
                    completion(true, "授权成功")
                } else if let errorDesc = json["error_description"] as? String {
                    completion(false, errorDesc)
                } else {
                    completion(false, "获取 token 失败")
                }
            }
        }
        task.resume()
    }

    // MARK: - Token 持久化与自动续期

    private static func parseExpiresIn(_ value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return TimeInterval(int) }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private func storeToken(accessToken: String, refreshToken: String?, expiresIn: TimeInterval?) {
        KeychainStore.shared.set(accessToken, forKey: Self.accessTokenKey)
        if let refreshToken = refreshToken, !refreshToken.isEmpty {
            KeychainStore.shared.set(refreshToken, forKey: Self.refreshTokenKey)
        }
        let seconds = expiresIn ?? 2592000
        UserDefaults.standard.set(
            Date().timeIntervalSince1970 + seconds,
            forKey: Self.tokenExpireKey
        )
    }

    /// 返回可用 token；过期或即将过期时用 refresh_token 自动续期。
    private func ensureValidAccessToken(completion: @escaping (Result<String, BaiduUploadError>) -> Void) {
        tokenQueue.async {
            if let token = KeychainStore.shared.string(forKey: Self.accessTokenKey),
               !token.isEmpty,
               Date().timeIntervalSince1970 < UserDefaults.standard.double(forKey: Self.tokenExpireKey) - Self.tokenRefreshBuffer {
                DispatchQueue.main.async { completion(.success(token)) }
                return
            }

            guard let refreshToken = KeychainStore.shared.string(forKey: Self.refreshTokenKey),
                  !refreshToken.isEmpty else {
                DispatchQueue.main.async { completion(.failure(.notAuthorized)) }
                return
            }

            self.tokenWaiters.append(completion)
            guard !self.isRefreshingToken else { return }
            self.isRefreshingToken = true
            self.requestTokenRefresh(refreshToken: refreshToken)
        }
    }

    private func requestTokenRefresh(refreshToken: String) {
        var components = URLComponents(string: BaiduConfig.tokenURL)
        components?.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: BaiduConfig.appKey),
            URLQueryItem(name: "client_secret", value: BaiduConfig.secretKey)
        ]

        guard let url = components?.url else {
            finishTokenRefresh(with: .failure(.tokenRefreshFailed("无效的刷新地址")))
            return
        }

        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }
            self.tokenQueue.async {
                if let error = error {
                    self.finishTokenRefresh(with: .failure(.networkError(error)))
                    return
                }

                guard let data = data,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    self.finishTokenRefresh(with: .failure(.tokenRefreshFailed("响应解析失败")))
                    return
                }

                guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
                    let code = json["error"] as? String
                    let message = (json["error_description"] as? String)
                        ?? code
                        ?? "未知错误"
                    // 明确失效的授权不再重试，要求用户重新登录
                    if let code = code, ["invalid_grant", "invalid_client", "expired_token"].contains(code) {
                        self.logout()
                    }
                    self.finishTokenRefresh(with: .failure(.tokenRefreshFailed(message)))
                    return
                }

                self.storeToken(
                    accessToken: accessToken,
                    refreshToken: json["refresh_token"] as? String,
                    expiresIn: Self.parseExpiresIn(json["expires_in"])
                )
                self.finishTokenRefresh(with: .success(accessToken))
            }
        }.resume()
    }

    /// 必须在 tokenQueue 上调用。
    private func finishTokenRefresh(with result: Result<String, BaiduUploadError>) {
        let waiters = tokenWaiters
        tokenWaiters.removeAll()
        isRefreshingToken = false
        DispatchQueue.main.async {
            waiters.forEach { $0(result) }
        }
    }

    // MARK: - 上传文件

    /// 上传本地文件到百度网盘（4MB 分片，流式读取）
    func uploadFile(
        localURL: URL,
        remotePath: String,
        onProgress: ((Double) -> Void)? = nil,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            DispatchQueue.main.async { onFailure(.fileReadFailed) }
            return
        }

        ioQueue.async { [weak self] in
            guard let self = self else { return }

            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
                let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard fileSize > 0 else {
                    DispatchQueue.main.async { onFailure(.uploadFailed("文件为空")) }
                    return
                }

                // 流式计算每个 4MB 分片的 MD5，不把文件整体载入内存
                guard let handle = try? FileHandle(forReadingFrom: localURL) else {
                    DispatchQueue.main.async { onFailure(.fileReadFailed) }
                    return
                }
                defer { try? handle.close() }

                var blockMD5s: [String] = []
                while true {
                    let chunk = try self.readFullBlock(from: handle)
                    if chunk.isEmpty { break }
                    blockMD5s.append(self.md5(data: chunk))
                }
                guard !blockMD5s.isEmpty else {
                    DispatchQueue.main.async { onFailure(.fileReadFailed) }
                    return
                }

                print("[BaiduUploader] 上传到: \(remotePath), 大小: \(fileSize) bytes, 分片数: \(blockMD5s.count)")

                self.ensureValidAccessToken { [weak self] result in
                    guard let self = self else { return }
                    switch result {
                    case .success(let token):
                        self.precreateFile(
                            accessToken: token,
                            remotePath: remotePath,
                            fileSize: fileSize,
                            blockMD5s: blockMD5s,
                            localURL: localURL,
                            onProgress: onProgress,
                            onSuccess: onSuccess,
                            onFailure: onFailure
                        )
                    case .failure(let error):
                        DispatchQueue.main.async { onFailure(error) }
                    }
                }
            } catch {
                DispatchQueue.main.async { onFailure(.fileReadFailed) }
            }
        }
    }

    // MARK: - 预上传

    private func precreateFile(
        accessToken: String,
        remotePath: String,
        fileSize: Int,
        blockMD5s: [String],
        localURL: URL,
        onProgress: ((Double) -> Void)?,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        var components = URLComponents(string: BaiduConfig.precreateURL)
        components?.path = "/rest/2.0/xpan/file"
        components?.queryItems = [
            URLQueryItem(name: "method", value: "precreate"),
            URLQueryItem(name: "access_token", value: accessToken)
        ]

        guard let url = components?.url else {
            DispatchQueue.main.async { onFailure(.uploadFailed("无效的预上传 URL")) }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params: [String: String] = [
            "path": remotePath,
            "size": "\(fileSize)",
            "isdir": "0",
            "autoinit": "1",
            "block_list": Self.blockListJSON(blockMD5s),
            "rtype": "2"
        ]

        request.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&").data(using: .utf8)

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            if let error = error {
                DispatchQueue.main.async { onFailure(.networkError(error)) }
                return
            }

            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { onFailure(.uploadFailed("预上传响应解析失败")) }
                return
            }

            let errno = json["errno"] as? Int ?? -1
            guard errno == 0 else {
                DispatchQueue.main.async { onFailure(.uploadFailed("预上传失败 (errno=\(errno))")) }
                return
            }

            guard let uploadid = json["uploadid"] as? String, !uploadid.isEmpty else {
                // 秒传：云端已有相同文件，无需上传分片
                print("[BaiduUploader] 文件已存在，秒传完成")
                DispatchQueue.main.async {
                    onProgress?(1.0)
                    onSuccess()
                }
                return
            }

            print("[BaiduUploader] 预上传成功, uploadid: \(uploadid.prefix(10))...")

            // 步骤2: 分片上传（顺序上传，避免限流与乱序）
            self?.ioQueue.async { [weak self] in
                self?.uploadBlocks(
                    remotePath: remotePath,
                    uploadid: uploadid,
                    localURL: localURL,
                    blockMD5s: blockMD5s,
                    fileSize: fileSize,
                    nextIndex: 0,
                    uploadedBytes: 0,
                    onProgress: onProgress,
                    onSuccess: onSuccess,
                    onFailure: onFailure
                )
            }
        }
        task.resume()
    }

    // MARK: - 上传分片

    /// 按 4MB 分片顺序上传；每次只在 ioQueue 上读取当前分片，并在每片前确认 token 有效。
    private func uploadBlocks(
        remotePath: String,
        uploadid: String,
        localURL: URL,
        blockMD5s: [String],
        fileSize: Int,
        nextIndex: Int,
        uploadedBytes: Int64,
        onProgress: ((Double) -> Void)?,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        guard nextIndex < blockMD5s.count else {
            // 所有分片完成：用最新 token 合并文件
            ensureValidAccessToken { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let token):
                    self.createFile(
                        accessToken: token,
                        remotePath: remotePath,
                        uploadid: uploadid,
                        blockMD5s: blockMD5s,
                        fileSize: fileSize,
                        onSuccess: onSuccess,
                        onFailure: onFailure
                    )
                case .failure(let error):
                    DispatchQueue.main.async { onFailure(error) }
                }
            }
            return
        }

        guard let blockData = readBlock(at: nextIndex, from: localURL) else {
            DispatchQueue.main.async { onFailure(.fileReadFailed) }
            return
        }

        ensureValidAccessToken { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let token):
                self.uploadBlock(
                    accessToken: token,
                    remotePath: remotePath,
                    uploadid: uploadid,
                    partseq: nextIndex,
                    blockData: blockData,
                    totalBytes: Int64(fileSize),
                    chunkBytes: Int64(blockData.count),
                    baseOffset: uploadedBytes,
                    onProgress: onProgress,
                    onSuccess: { [weak self] in
                        guard let self = self else { return }
                        self.ioQueue.async { [weak self] in
                            self?.uploadBlocks(
                                remotePath: remotePath,
                                uploadid: uploadid,
                                localURL: localURL,
                                blockMD5s: blockMD5s,
                                fileSize: fileSize,
                                nextIndex: nextIndex + 1,
                                uploadedBytes: uploadedBytes + Int64(blockData.count),
                                onProgress: onProgress,
                                onSuccess: onSuccess,
                                onFailure: onFailure
                            )
                        }
                    },
                    onFailure: onFailure
                )
            case .failure(let error):
                DispatchQueue.main.async { onFailure(error) }
            }
        }
    }

    /// 从当前文件偏移读满一个 4MB 分片（或读到 EOF），避免短读导致分片边界错位。
    private func readFullBlock(from handle: FileHandle) throws -> Data {
        var result = Data()
        while result.count < Self.blockSize {
            let remaining = Self.blockSize - result.count
            guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else { break }
            result.append(chunk)
        }
        return result
    }

    /// 从文件指定分片偏移读取最多 4MB，不载入整个文件。
    private func readBlock(at index: Int, from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(index) * UInt64(Self.blockSize))
            return try readFullBlock(from: handle)
        } catch {
            return nil
        }
    }

    private func uploadBlock(
        accessToken: String,
        remotePath: String,
        uploadid: String,
        partseq: Int,
        blockData: Data,
        totalBytes: Int64,
        chunkBytes: Int64,
        baseOffset: Int64,
        onProgress: ((Double) -> Void)?,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        var components = URLComponents(string: "https://d.pcs.baidu.com/rest/2.0/pcs/superfile2")!
        components.queryItems = [
            URLQueryItem(name: "method", value: "upload"),
            URLQueryItem(name: "type", value: "tmpfile"),
            URLQueryItem(name: "access_token", value: accessToken),
            URLQueryItem(name: "path", value: remotePath),
            URLQueryItem(name: "uploadid", value: uploadid),
            URLQueryItem(name: "partseq", value: "\(partseq)")
        ]

        guard let url = components.url else {
            DispatchQueue.main.async { onFailure(.uploadFailed("无效的上传 URL")) }
            return
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"upload\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(blockData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        // 用累计字节数计算整体进度；截断 multipart 头，避免进度提前到 100%
        let delegate = UploadProgressDelegate(
            totalBytes: totalBytes,
            baseOffset: baseOffset,
            chunkBytes: chunkBytes,
            progressHandler: onProgress
        )
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: .main)

        let task = session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            if let error = error {
                DispatchQueue.main.async { onFailure(.networkError(error)) }
                return
            }

            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let md5 = json["md5"] as? String else {
                DispatchQueue.main.async { onFailure(.uploadFailed("分片 \(partseq) 上传响应解析失败")) }
                return
            }

            print("[BaiduUploader] 分片 \(partseq) 上传成功, md5: \(md5.prefix(10))...")
            DispatchQueue.main.async { onSuccess() }
        }
        task.resume()
    }

    // MARK: - 合并文件

    private func createFile(
        accessToken: String,
        remotePath: String,
        uploadid: String,
        blockMD5s: [String],
        fileSize: Int,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        var components = URLComponents(string: BaiduConfig.precreateURL)
        components?.path = "/rest/2.0/xpan/file"
        components?.queryItems = [
            URLQueryItem(name: "method", value: "create"),
            URLQueryItem(name: "access_token", value: accessToken)
        ]

        guard let url = components?.url else {
            DispatchQueue.main.async { onFailure(.uploadFailed("无效的创建文件 URL")) }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params: [String: String] = [
            "path": remotePath,
            "size": "\(fileSize)",
            "isdir": "0",
            "uploadid": uploadid,
            "block_list": Self.blockListJSON(blockMD5s),
            "rtype": "2"
        ]

        request.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&").data(using: .utf8)

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                DispatchQueue.main.async { onFailure(.networkError(error)) }
                return
            }

            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { onFailure(.uploadFailed("合并文件响应解析失败")) }
                return
            }

            let errno = json["errno"] as? Int ?? -1
            if errno == 0 {
                print("[BaiduUploader] 文件上传完成: \(remotePath)")
                DispatchQueue.main.async { onSuccess() }
            } else {
                let msg = "合并文件失败 (errno=\(errno))"
                DispatchQueue.main.async { onFailure(.uploadFailed(msg)) }
            }
        }
        task.resume()
    }

    // MARK: - MD5 与分片工具（百度网盘 API 要求 MD5，使用 Insecure.MD5）

    private static func hexString<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func blockListJSON(_ md5s: [String]) -> String {
        "[" + md5s.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }

    private func md5(data: Data) -> String {
        Self.hexString(Insecure.MD5.hash(data: data))
    }

    // MARK: - 上传 UIImage

    func uploadImage(
        _ image: UIImage,
        fileNamePrefix: String? = nil,
        remoteFolder: String? = nil,
        onProgress: ((Double) -> Void)? = nil,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        guard let imageData = image.jpegData(compressionQuality: 0.85) else {
            DispatchQueue.main.async { onFailure(.fileReadFailed) }
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: Date())

        let fileName: String
        if let prefix = fileNamePrefix, !prefix.isEmpty {
            fileName = "\(prefix)_\(timestamp).jpg"
        } else {
            fileName = "IMG_\(timestamp).jpg"
        }
        let tempURL = tempDir.appendingPathComponent(fileName)

        // 构建远程路径：支持按日期分文件夹
        let basePath: String
        if let folder = remoteFolder, !folder.isEmpty {
            basePath = "/apps/拍照/\(folder)"
        } else {
            basePath = "/apps/拍照"
        }
        let remotePath = "\(basePath)/\(fileName)"

        do {
            try imageData.write(to: tempURL)
            uploadFile(
                localURL: tempURL,
                remotePath: remotePath,
                onProgress: onProgress,
                onSuccess: {
                    try? FileManager.default.removeItem(at: tempURL)
                    onSuccess()
                },
                onFailure: { error in
                    try? FileManager.default.removeItem(at: tempURL)
                    onFailure(error)
                }
            )
        } catch {
            DispatchQueue.main.async { onFailure(.fileReadFailed) }
        }
    }

    // MARK: - 上传视频

    func uploadVideo(
        _ videoURL: URL,
        fileNamePrefix: String? = nil,
        remoteFolder: String? = nil,
        onProgress: ((Double) -> Void)? = nil,
        onSuccess: @escaping () -> Void,
        onFailure: @escaping (BaiduUploadError) -> Void
    ) {
        let originalName = videoURL.lastPathComponent
        let fileName: String
        if let prefix = fileNamePrefix, !prefix.isEmpty {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let timestamp = formatter.string(from: Date())
            fileName = "\(prefix)_\(timestamp).mp4"
        } else {
            fileName = originalName
        }

        // 如果需要重命名，复制到新文件
        let uploadURL: URL
        if fileName != originalName {
            let tempDir = FileManager.default.temporaryDirectory
            uploadURL = tempDir.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: uploadURL)
            do {
                try FileManager.default.copyItem(at: videoURL, to: uploadURL)
            } catch {
                DispatchQueue.main.async { onFailure(.fileReadFailed) }
                return
            }
        } else {
            uploadURL = videoURL
        }

        // 构建远程路径：支持按日期分文件夹
        let basePath: String
        if let folder = remoteFolder, !folder.isEmpty {
            basePath = "/apps/拍照/\(folder)"
        } else {
            basePath = "/apps/拍照"
        }
        let remotePath = "\(basePath)/\(fileName)"

        uploadFile(
            localURL: uploadURL,
            remotePath: remotePath,
            onProgress: onProgress,
            onSuccess: {
                if uploadURL != videoURL {
                    try? FileManager.default.removeItem(at: uploadURL)
                }
                onSuccess()
            },
            onFailure: { error in
                if uploadURL != videoURL {
                    try? FileManager.default.removeItem(at: uploadURL)
                }
                onFailure(error)
            }
        )
    }

    // MARK: - 检查登录状态

    func isLoggedIn() -> Bool {
        let hasRefreshToken = KeychainStore.shared.string(forKey: Self.refreshTokenKey)?.isEmpty == false
        if hasRefreshToken { return true }

        guard let token = KeychainStore.shared.string(forKey: Self.accessTokenKey),
              !token.isEmpty else { return false }
        return Date().timeIntervalSince1970 < UserDefaults.standard.double(forKey: Self.tokenExpireKey)
    }

    // MARK: - 退出登录

    func logout() {
        KeychainStore.shared.remove(Self.accessTokenKey)
        KeychainStore.shared.remove(Self.refreshTokenKey)
        UserDefaults.standard.removeObject(forKey: Self.tokenExpireKey)
    }
}

// MARK: - 上传进度代理

private class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    let totalBytes: Int64
    let baseOffset: Int64
    let chunkBytes: Int64
    let progressHandler: ((Double) -> Void)?

    init(totalBytes: Int64, baseOffset: Int64, chunkBytes: Int64, progressHandler: ((Double) -> Void)?) {
        self.totalBytes = totalBytes
        self.baseOffset = baseOffset
        self.chunkBytes = chunkBytes
        self.progressHandler = progressHandler
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytes > 0 else { return }
        // totalBytesSent 含 multipart 头与边界，截到本片实际文件大小
        let sentInChunk = min(totalBytesSent, chunkBytes)
        let sent = baseOffset + sentInChunk
        let progress = min(Double(sent) / Double(totalBytes), 1.0)
        DispatchQueue.main.async {
            self.progressHandler?(progress)
        }
    }
}
