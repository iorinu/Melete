import AppKit
import SwiftUI

/// 2本の帯を描いた、透明背景のメニューバー用テンプレート画像。
struct MeleteMenuBarMark: View {
    var body: some View {
        Image(nsImage: Self.image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .accessibilityHidden(true)
    }

    private static let image: NSImage = {
        let bounds = CGRect(x: 250, y: 284, width: 524, height: 456)
        // 画像の論理サイズは小さく保ち、以下のパスはSVG座標のまま使う。
        let pointWidth: CGFloat = 18
        let imageSize = CGSize(width: pointWidth, height: pointWidth * bounds.height / bounds.width)
        let image = NSImage(size: imageSize, flipped: false) { destination in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.clip(to: destination)
            // SVG座標をdestinationへ写す。xは左から右、yはSVGの下向きを画像の上向きへ反転。
            // destination基準で変換するため、NSImageの論理サイズやRetina backing scaleに追従する。
            let scaleX = destination.width / bounds.width
            let scaleY = destination.height / bounds.height
            context.concatenate(CGAffineTransform(
                a: scaleX,
                b: 0,
                c: 0,
                d: -scaleY,
                tx: destination.minX - bounds.minX * scaleX,
                ty: destination.minY + bounds.maxY * scaleY
            ))
            context.setShouldAntialias(true)
            // 元SVGの輪郭をそのまま使い、2本の帯を濃さを変えて描く。
            let first = polygon([
                CGPoint(x: 250, y: 300), CGPoint(x: 700, y: 300),
                CGPoint(x: 700, y: 740), CGPoint(x: 580, y: 700),
                CGPoint(x: 580, y: 420), CGPoint(x: 290, y: 420)
            ])
            let second = polygon([
                CGPoint(x: 324, y: 320), CGPoint(x: 420, y: 284),
                CGPoint(x: 420, y: 628), CGPoint(x: 774, y: 628),
                CGPoint(x: 740, y: 724), CGPoint(x: 324, y: 724)
            ])

            // 左上の交差では上側の帯を前にするため、下側の帯から描く。
            context.setFillColor(NSColor.black.withAlphaComponent(0.58).cgColor)
            context.addPath(second)
            context.drawPath(using: .fill)
            context.setFillColor(NSColor.black.withAlphaComponent(0.88).cgColor)
            context.addPath(first)
            context.drawPath(using: .fill)

            // 右下だけは下側の帯が前。交差部の帯全体を重ね、既存の隙間際で
            // 不自然に切れたように見えないよう、隙間を含む範囲まで描画する。
            context.saveGState()
            context.clip(to: CGRect(x: 580, y: 580, width: 120, height: 120))
            context.setFillColor(NSColor.black.withAlphaComponent(0.58).cgColor)
            context.addPath(second)
            context.drawPath(using: .fill)
            context.restoreGState()

            // 交差の境界に約0.8〜1pt相当の透明な切れ目を作り、重なり順を示す。
            // 左上では後ろの左縦帯を上側帯の下辺直後で水平に分離する。
            // 右下では後ろの右縦帯を下側帯の直上で水平に分離し、帯本体は切らない。
            let crossingGaps = [
                polygon([
                    CGPoint(x: 324, y: 420), CGPoint(x: 420, y: 420),
                    CGPoint(x: 420, y: 452), CGPoint(x: 324, y: 452)
                ]),
                polygon([
                    CGPoint(x: 580, y: 596), CGPoint(x: 700, y: 596),
                    CGPoint(x: 700, y: 628), CGPoint(x: 580, y: 628)
                ])
            ]
            context.setBlendMode(.clear)
            crossingGaps.forEach { context.addPath($0) }
            context.drawPath(using: .fill)
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }()

    private static func polygon(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        points.dropFirst().forEach { path.addLine(to: $0) }
        path.closeSubpath()
        return path
    }
}
