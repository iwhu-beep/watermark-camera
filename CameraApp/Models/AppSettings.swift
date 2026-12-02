//
//  AppSettings.swift
//  CameraApp
//
//  应用设置数据模型（持久化到UserDefaults）
//  路径: CameraApp/Models/AppSettings.swift
//

import Foundation
import SwiftUI

// MARK: - 坐标格式枚举

/// 坐标显示格式
enum CoordinateFormat: String, CaseIterable, Identifiable {
    /// 十进制度：116.407400°E
    case decimal = "十进制度"
    /// 度分秒：116°24'26.6"E
    case dms = "度分秒"

    var id: String { rawValue }
}

// MARK: - 相机模式

/// 相机工作模式
enum CameraMode: String, CaseIterable {
    case photo = "拍照"
    case video = "录像"
}

// MARK: - 应用设置（持久化存储）

/// 全局设置模型，所有设置自动保存到UserDefaults
class AppSettings: ObservableObject {

    private let defaults = UserDefaults.standard

    // MARK: 上传设置

    @Published var autoUpload: Bool {
        didSet { defaults.set(autoUpload, forKey: "autoUpload") }
    }

    // MARK: 坐标格式

    @Published var coordinateFormat: CoordinateFormat {
        didSet { defaults.set(coordinateFormat.rawValue, forKey: "coordinateFormat") }
    }

    // MARK: 水印设置

    @Published var watermarkFontSize: CGFloat {
        didSet { defaults.set(Double(watermarkFontSize), forKey: "watermarkFontSize") }
    }

    @Published var watermarkVerticalPosition: Double {
        didSet { defaults.set(watermarkVerticalPosition, forKey: "watermarkVerticalPosition") }
    }

    // MARK: 备注

    @Published var noteText: String {
        didSet { defaults.set(noteText, forKey: "noteText") }
    }

    // MARK: 自定义时间

    @Published var useCustomTime: Bool {
        didSet { defaults.set(useCustomTime, forKey: "useCustomTime") }
    }

    @Published var customTime: Date {
        didSet { defaults.set(customTime, forKey: "customTime") }
    }

    // MARK: 自定义经纬度

    @Published var useCustomCoord: Bool {
        didSet { defaults.set(useCustomCoord, forKey: "useCustomCoord") }
    }

    @Published var customLongitude: Double {
        didSet { defaults.set(customLongitude, forKey: "customLongitude") }
    }

    @Published var customLatitude: Double {
        didSet { defaults.set(customLatitude, forKey: "customLatitude") }
    }

    @Published var customAddress: String {
        didSet { defaults.set(customAddress, forKey: "customAddress") }
    }

    // MARK: 延迟拍摄

    @Published var delaySeconds: Int {
        didSet { defaults.set(delaySeconds, forKey: "delaySeconds") }
    }

    // MARK: 相机模式

    @Published var cameraMode: CameraMode {
        didSet { defaults.set(cameraMode.rawValue, forKey: "cameraMode") }
    }

    // MARK: 邮箱发送

    @Published var recipientEmail: String {
        didSet { defaults.set(recipientEmail, forKey: "recipientEmail") }
    }

    @Published var smtpHost: String {
        didSet { defaults.set(smtpHost, forKey: "smtpHost") }
    }

    @Published var smtpPort: Int {
        didSet { defaults.set(smtpPort, forKey: "smtpPort") }
    }

    @Published var smtpUser: String {
        didSet { defaults.set(smtpUser, forKey: "smtpUser") }
    }

    @Published var smtpPassword: String {
        didSet { KeychainStore.shared.set(smtpPassword, forKey: "smtpPassword") }
    }

    @Published var smtpUseTLS: Bool {
        didSet { defaults.set(smtpUseTLS, forKey: "smtpUseTLS") }
    }

    // MARK: - 初始化（从UserDefaults读取已保存的设置）

    init() {
        self.autoUpload = defaults.bool(forKey: "autoUpload")

        // 坐标格式
        if let formatRaw = defaults.string(forKey: "coordinateFormat"),
           let format = CoordinateFormat(rawValue: formatRaw) {
            self.coordinateFormat = format
        } else {
            self.coordinateFormat = .decimal
        }

        // 水印设置
        let fontSize = defaults.double(forKey: "watermarkFontSize")
        self.watermarkFontSize = fontSize > 0 ? CGFloat(fontSize) : 24
        self.watermarkVerticalPosition = defaults.object(forKey: "watermarkVerticalPosition") as? Double ?? 0.15

        // 备注
        self.noteText = defaults.string(forKey: "noteText") ?? ""

        // 自定义时间
        self.useCustomTime = defaults.bool(forKey: "useCustomTime")
        self.customTime = defaults.object(forKey: "customTime") as? Date ?? Date()

        // 自定义经纬度（使用 object(forKey:) 区分"未设置"和"值为0"）
        self.useCustomCoord = defaults.bool(forKey: "useCustomCoord")
        self.customLongitude = defaults.object(forKey: "customLongitude") as? Double ?? 116.407400
        self.customLatitude = defaults.object(forKey: "customLatitude") as? Double ?? 39.904200
        self.customAddress = defaults.string(forKey: "customAddress") ?? ""

        // 延迟拍摄
        self.delaySeconds = defaults.integer(forKey: "delaySeconds")

        // 相机模式
        if let modeRaw = defaults.string(forKey: "cameraMode"),
           let mode = CameraMode(rawValue: modeRaw) {
            self.cameraMode = mode
        } else {
            self.cameraMode = .photo
        }

        // 邮箱
        self.recipientEmail = defaults.string(forKey: "recipientEmail") ?? ""
        self.smtpHost = defaults.string(forKey: "smtpHost") ?? "smtp.qq.com"
        let savedPort = defaults.integer(forKey: "smtpPort")
        self.smtpPort = savedPort > 0 ? savedPort : 465
        self.smtpUser = defaults.string(forKey: "smtpUser") ?? ""
        self.smtpPassword = KeychainStore.shared.string(forKey: "smtpPassword") ?? ""
        self.smtpUseTLS = defaults.object(forKey: "smtpUseTLS") == nil ? true : defaults.bool(forKey: "smtpUseTLS")
    }
}
