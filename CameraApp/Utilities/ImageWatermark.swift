//
//  ImageWatermark.swift
//  CameraApp
//
//  独立水印绘制工具类：使用 Core Image 绘制图片水印
//  路径: CameraApp/Utilities/ImageWatermark.swift
//

import UIKit
import CoreImage

/// 独立图片水印工具类
/// 使用 Core Image 绘制水印，性能更优
struct ImageWatermark {

    // MARK: - 常量

    /// 基准设计宽度（以1000px为参考）
    private static let referenceWidth: CGFloat = 1000

    /// 基准边距（距图片边缘）
    private static let baseMargin: CGFloat = 24

    /// 基准内边距（面板内部）
    private static let basePadding: CGFloat = 16

    /// 基准圆角
    private static let baseCornerRadius: CGFloat = 10

    /// 行间距
    private static let baseLineSpacing: CGFloat = 6

    /// 文本图层缓存
    private static var textLayerCache: [String: CATextLayer] = [:]

    // MARK: - 公开接口

    /// 在图片左下角绘制信息面板水印
    ///
    /// - Parameters:
    ///   - image: 原始照片
    ///   - lines: 水印文本行数组，如 ["经度: 116.407", "纬度: 39.904", ...]
    ///   - fontSizeScale: 字号缩放倍数
    ///   - verticalPosition: 垂直位置（0=底部, 0.5=居中, 1=顶部）
    /// - Returns: 添加水印后的新UIImage
    static func draw(
        on image: UIImage,
        lines: [String],
        fontSizeScale: CGFloat = 1.0,
        verticalPosition: Double = 0.0
    ) -> UIImage {

        guard !lines.isEmpty else { return image }

        let imgWidth = image.size.width
        let imgHeight = image.size.height
        let scale = imgWidth / referenceWidth

        // 计算各尺寸
        let fontSize = 28 * scale * fontSizeScale
        let margin = baseMargin * scale
        let padding = basePadding * scale
        let cornerRadius = baseCornerRadius * scale
        let lineSpacing = baseLineSpacing * scale

        // 创建或获取文本图层
        let textLayer = createTextLayer(for: lines, fontSize: fontSize, scale: scale)

        // 计算面板尺寸
        let maxWidth = textLayer.frame.width + padding * 2
        let totalHeight = textLayer.frame.height + padding * 2 + (lines.count > 1 ? lineSpacing : 0)
        let panelHeight = totalHeight

        // 面板位置（左下角）
        let panelX = margin
        let availableY = imgHeight - margin * 2 - panelHeight
        let panelY = margin + availableY * CGFloat(1.0 - verticalPosition)

        // 创建合成层
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: image.size)

        // 添加原图
        if let cgImage = image.cgImage {
            let imageLayer = CALayer()
            imageLayer.frame = CGRect(origin: .zero, size: image.size)
            imageLayer.contents = AnyObject(unsafeBitCast(cgImage, to: AnyObject.self))
            rootLayer.addSublayer(imageLayer)
        }

        // 添加半透明背景面板
        let panelLayer = createPanelLayer(
            x: panelX, y: panelY,
            width: maxWidth, height: panelHeight,
            cornerRadius: cornerRadius
        )
        rootLayer.addSublayer(panelLayer)

        // 添加文本图层
        textLayer.frame = CGRect(
            x: panelX + padding,
            y: panelY + padding,
            width: maxWidth - padding * 2,
            height: totalHeight - padding * 2
        )
        rootLayer.addSublayer(textLayer)

        // 渲染为 UIImage
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            rootLayer.render(in: UIGraphicsGetCurrentContext()!)
        }
    }

    // MARK: - 私有工具

    /// 创建文本图层
    private static func createTextLayer(for lines: [String], fontSize: CGFloat, scale: CGFloat) -> CATextLayer {
        // 构建文本内容
        let text = lines.joined(separator: "\n")

        // 检查缓存
        if let cachedLayer = textLayerCache[text] {
            return cachedLayer
        }

        // 创建新文本图层
        let textLayer = CATextLayer()
        textLayer.string = text
        textLayer.font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        textLayer.fontSize = fontSize
        textLayer.foregroundColor = UIColor.white.cgColor
        textLayer.shadowColor = UIColor.black.cgColor
        textLayer.shadowOffset = CGSize(width: 1, height: 1)
        textLayer.shadowOpacity = 0.8
        textLayer.shadowRadius = 2
        textLayer.alignmentMode = .left
        textLayer.isWrapped = true
        textLayer.truncationMode = .end

        // 计算文本尺寸
        let maxWidth = referenceWidth - baseMargin * 2 * scale
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium)
        ]

        let boundingRect = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes,
            context: nil
        )

        textLayer.frame = CGRect(
            x: 0, y: 0,
            width: min(boundingRect.width, maxWidth),
            height: boundingRect.height
        )

        // 缓存图层
        textLayerCache[text] = textLayer
        return textLayer
    }

    /// 创建半透明背景面板
    private static func createPanelLayer(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> CALayer {
        let panelLayer = CAShapeLayer()

        let panelRect = CGRect(x: x, y: y, width: width, height: height)
        let path = UIBezierPath(roundedRect: panelRect, cornerRadius: cornerRadius)

        panelLayer.path = path.cgPath
        panelLayer.fillColor = UIColor.black.withAlphaComponent(0.55).cgColor

        return panelLayer
    }

    /// 拆分 "标签：值" 格式文本
    private static func splitLabelValue(_ text: String) -> (label: String, value: String) {
        // 支持中文冒号和英文冒号
        if let range = text.range(of: "：") {
            let label = String(text[..<range.upperBound])
            let value = String(text[range.upperBound...])
            return (label, value)
        } else if let range = text.range(of: ":") {
            let label = String(text[..<range.upperBound])
            let value = String(text[range.upperBound...])
            return (label, value)
        }
        return ("", text)
    }
}
