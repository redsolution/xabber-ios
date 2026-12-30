//
//  ModernMessageContainerView.swift
//  xabber
//
//  Created by Игорь Болдин on 19.02.2025.
//  Copyright © 2025 Igor Boldin. All rights reserved.
//
import Foundation
import UIKit

open class ModernContainerView: UIView {
    private struct BackgroundSignature: Equatable {
        let bounds: CGRect
        let radius1: CGFloat
        let radius2: CGFloat
        let radius3: CGFloat
        let radius4: CGFloat
        let sideIsLeft: Bool
    }
    
    private let backgroundMaskLayer = CAShapeLayer()
    private var lastBackgroundSignature: BackgroundSignature?
    
    var radius1: CGFloat = 16
    var radius2: CGFloat = 16
    var radius3: CGFloat = 2
    var radius4: CGFloat = 16
    var side: MessageSide = .left
    
    static let padding: CGFloat = 0
    
    func setup() {
        
    }
    
    public final func configure(side: MessageSide, radiusLU: CGFloat = 8, radiusRU: CGFloat = 8, radiusRB: CGFloat = 2, radiusLB: CGFloat = 8) {
        self.side = side
        self.radius1 = [radiusLU - ModernContainerView.padding, 2.0].max() ?? 2
        self.radius2 = [radiusRU - ModernContainerView.padding, 2.0].max() ?? 2
//        if side == .right {
        self.radius3 = [radiusRB - ModernContainerView.padding, 2.0].max() ?? 2
        self.radius4 = [radiusLB - ModernContainerView.padding, 2.0].max() ?? 2
//        } else {
//            self.radius4 = [radiusRB - ModernContainerView.padding, 2.0].max() ?? 2
//            self.radius3 = [radiusLB - ModernContainerView.padding, 2.0].max() ?? 2
//        }
        self.transform = CGAffineTransformIdentity
        self.setupBackground()
    }
    
    func drawPath() -> UIBezierPath {
        let width = bounds.width
        let height = bounds.height
        let path = UIBezierPath()
        
        path.move(to: CGPoint(x: radius1, y: 0))
        
        path.addLine(to: CGPoint(x: width - radius2, y: 0))
        path.addQuadCurve(to: CGPoint(x: width, y: radius2), controlPoint: CGPoint(x: width, y: 0))
        
        path.addLine(to: CGPoint(x: width, y: height - radius3))
        path.addQuadCurve(to: CGPoint(x: width - radius3, y: height), controlPoint: CGPoint(x: width, y: height))
        
            
        path.addLine(to: CGPoint(x: radius4, y: height))
        path.addQuadCurve(to: CGPoint(x: 0, y: height - radius4), controlPoint: CGPoint(x: 0, y: height))
        
        
        path.addLine(to: CGPoint(x: 0, y: radius1))
        path.addQuadCurve(to: CGPoint(x: radius1, y: 0), controlPoint: CGPoint(x: 0, y: 0))
        path.close()
        
        return path
    }
    
    func setupBackground() {
        guard bounds.width > 0, bounds.height > 0 else {
            layer.mask = nil
            layer.masksToBounds = false
            lastBackgroundSignature = nil
            return
        }
        let signature = BackgroundSignature(
            bounds: bounds,
            radius1: radius1,
            radius2: radius2,
            radius3: radius3,
            radius4: radius4,
            sideIsLeft: side == .left
        )
        if signature == lastBackgroundSignature, layer.mask === backgroundMaskLayer {
            return
        }
        let path = self.drawPath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundMaskLayer.frame = bounds
        backgroundMaskLayer.fillColor = UIColor.black.cgColor
        backgroundMaskLayer.strokeColor = UIColor.white.cgColor
        backgroundMaskLayer.path = path.cgPath
        backgroundMaskLayer.lineWidth = 0.0
        
        if layer.mask !== backgroundMaskLayer {
            layer.mask = backgroundMaskLayer
        }
        self.layer.masksToBounds = true
        CATransaction.commit()
        lastBackgroundSignature = signature
    }
    
    open override func layoutSubviews() {
        super.layoutSubviews()
        setupBackground()
    }
}

/// The bubble is a solid silhouette. Drawing the same paths directly avoids
/// compositing a rectangular view through a separate mask for every message.
final class ChatBubbleSurface: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    private var body: CAShapeLayer { layer as! CAShapeLayer }
    private let tip = CAShapeLayer()
    private var color: UIColor?

    override var backgroundColor: UIColor? {
        get { color }
        set {
            guard color != newValue else { return }
            color = newValue
            // A translucent body and tip overlap. Apply opacity to their union
            // once, so the join does not acquire a darker patch.
            let fill = (newValue ?? .clear).cgColor
            body.fillColor = fill.copy(alpha: 1)
            tip.fillColor = body.fillColor
            layer.allowsGroupOpacity = true
            alpha = fill.alpha
        }
    }

    func setShape(bodyPath: CGPath?, tipPath: CGPath?) {
        body.path = bodyPath
        tip.path = tipPath
        if tipPath == nil {
            tip.removeFromSuperlayer()
        } else if tip.superlayer !== body {
            body.addSublayer(tip)
        }
    }
}

open class ModernMessageContainerView: UIView {
    private struct BackgroundSignature: Equatable {
        let size: CGSize
        let radius1: CGFloat
        let radius2: CGFloat
        let radius3: CGFloat
        let radius4: CGFloat
        let paddingr: CGFloat
        let tail: String
        let sideIsLeft: Bool
        let topCorner: Bool
    }
    
    private var lastBackgroundSignature: BackgroundSignature?
    
    var radius1: CGFloat = 16
    var radius2: CGFloat = 16
    var radius3: CGFloat = 2
    var radius4: CGFloat = 16
    var paddingr: CGFloat = 8
    var tail: String = "none"
    var side: MessageSide = .left
    var topCorner: Bool = false
    var appearancePaletteOverride: AppearancePalette? {
        didSet {
            lastBackgroundSignature = nil
            setNeedsLayout()
        }
    }
    
    internal let bubble: ChatBubbleSurface = {
        let view = ChatBubbleSurface(frame: .zero)
        view.isOpaque = false
        view.clipsToBounds = true
        return view
    }()
    
    
    func setup() {
        self.bubble.removeFromSuperview()
        self.addSubview(self.bubble)
        self.bubble.frame = self.bounds
    }
    
    public final func configure(tail: String, side: MessageSide, radiusLU: CGFloat = 8, radiusRU: CGFloat = 8, radiusRB: CGFloat = 2, radiusLB: CGFloat = 8, padding: CGFloat = 8, topCorner: Bool = false) {
        self.tail = tail
        self.side = side
        self.radius1 = radiusLU
        self.radius2 = radiusRU
        self.radius3 = radiusRB
        self.radius4 = radiusLB
        self.paddingr = padding
        self.topCorner = topCorner
        self.setupBackground()
    }
    
    func setupBackground() {
        guard bounds.width > 0, bounds.height > 0 else {
            bubble.setShape(bodyPath: nil, tipPath: nil)
            lastBackgroundSignature = nil
            return
        }
        // A visible bubble can be laid out several times per frame. Use the
        // live document already loaded by the coordinator, including trait changes.
        let palette = appearancePaletteOverride ?? AppearanceCoordinator.shared.snapshot(for: traitCollection).palette
        bubble.backgroundColor = side == .left
            ? palette.incomingBubble.uiColor
            : palette.outgoingBubble.uiColor
        let signature = BackgroundSignature(
            size: bounds.size,
            radius1: radius1,
            radius2: radius2,
            radius3: radius3,
            radius4: radius4,
            paddingr: paddingr,
            tail: tail,
            sideIsLeft: side == .left,
            topCorner: topCorner
        )
        if signature == lastBackgroundSignature {
            return
        }
        
        self.bubble.frame = self.bounds
        let geometry = ChatBubbleShape(bounds: bounds, radius1: radius1, radius2: radius2,
                                       radius3: radius3, radius4: radius4, paddingr: paddingr,
                                       side: side, topCorner: topCorner)
        bubble.setShape(bodyPath: geometry.drawPath().cgPath, tipPath: geometry.drawTail(name: tail))
        bubble.transform = geometry.transform
        transform = .identity
        lastBackgroundSignature = signature
    }
        
    open override func layoutSubviews() {
        super.layoutSubviews()
        setupBackground()
    }

    open override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            lastBackgroundSignature = nil
            setupBackground()
        }
    }
}

struct ChatBubbleShape {
    let bounds: CGRect
    let radius1: CGFloat
    let radius2: CGFloat
    let radius3: CGFloat
    let radius4: CGFloat
    let paddingr: CGFloat
    let side: MessageSide
    let topCorner: Bool

    var transform: CGAffineTransform {
        CGAffineTransform(scaleX: side == .left ? -1 : 1, y: topCorner ? -1 : 1)
    }

    func drawTail(name: String) -> CGPath? {
        let st = CGSize(width: bounds.width - 14, height: bounds.height - 14)
        switch name {
            case "stripes":
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 9.0, y: 5.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 10.0, y: 6.0).offset(by: st), controlPoint1: CGPoint(x: 9.55228475, y: 5.0).offset(by: st), controlPoint2: CGPoint(x: 10.0, y: 5.44771525).offset(by: st))
                path.addLine(to: CGPoint(x: 10.0, y: 13.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 9.0, y: 14.0).offset(by: st), controlPoint1: CGPoint(x: 10.0, y: 13.5522847).offset(by: st), controlPoint2: CGPoint(x: 9.55228475, y: 14.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 8.0, y: 13.0).offset(by: st), controlPoint1: CGPoint(x: 8.44771525, y: 14.0).offset(by: st), controlPoint2: CGPoint(x: 8.0, y: 13.5522847).offset(by: st))
                path.addLine(to: CGPoint(x: 8.0, y: 6.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 9.0, y: 5.0).offset(by: st), controlPoint1: CGPoint(x: 8.0, y: 5.44771525).offset(by: st), controlPoint2: CGPoint(x: 8.44771525, y: 5.0).offset(by: st))
                path.move(to: CGPoint(x: 13.0, y: 9.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 14.0, y: 10.0).offset(by: st), controlPoint1: CGPoint(x: 13.5522847, y: 9.0).offset(by: st), controlPoint2: CGPoint(x: 14.0, y: 9.44771525).offset(by: st))
                path.addLine(to: CGPoint(x: 14.0, y: 13.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 13.0, y: 14.0).offset(by: st), controlPoint1: CGPoint(x: 14.0, y: 13.5522847).offset(by: st), controlPoint2: CGPoint(x: 13.5522847, y: 14.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 12.0, y: 13.0).offset(by: st), controlPoint1: CGPoint(x: 12.4477153, y: 14.0).offset(by: st), controlPoint2: CGPoint(x: 12.0, y: 13.5522847).offset(by: st))
                path.addLine(to: CGPoint(x: 12.0, y: 10.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 13.0, y: 9.0).offset(by: st), controlPoint1: CGPoint(x: 12.0, y: 9.44771525).offset(by: st), controlPoint2: CGPoint(x: 12.4477153, y: 9.0).offset(by: st))
                
                return path.cgPath
            case "transparent":
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 10.8795676, y: 7.40257451).offset(by: st))
                path.addCurve(to: CGPoint(x: 14.0, y: 10.7).offset(by: st), controlPoint1: CGPoint(x: 12.6144291, y: 7.47163811).offset(by: st), controlPoint2: CGPoint(x: 14.0, y: 8.92152097).offset(by: st))
                path.addCurve(to: CGPoint(x: 10.75, y: 14.0).offset(by: st), controlPoint1: CGPoint(x: 14.0, y: 12.5225397).offset(by: st), controlPoint2: CGPoint(x: 12.5449254, y: 14.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 8.43073123, y: 13.0117563).offset(by: st), controlPoint1: CGPoint(x: 9.84171842, y: 14.0).offset(by: st), controlPoint2: CGPoint(x: 9.02046034, y: 13.6216759).offset(by: st))
                path.addCurve(to: CGPoint(x: 11.0, y: 8.5).offset(by: st), controlPoint1: CGPoint(x: 9.98455362, y: 12.0177407).offset(by: st), controlPoint2: CGPoint(x: 11.0, y: 10.3675734).offset(by: st))
                path.addCurve(to: CGPoint(x: 10.8942743, y: 7.46667989).offset(by: st), controlPoint1: CGPoint(x: 11.0, y: 8.14679464).offset(by: st), controlPoint2: CGPoint(x: 10.9636791, y: 7.80136553).offset(by: st))
                path.addLine(to: CGPoint(x: 10.8795676, y: 7.40257451).offset(by: st))
                return path.cgPath
            case "bubbles":
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 12.5, y: 11.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 14.0, y: 12.5).offset(by: st), controlPoint1: CGPoint(x: 13.3284271, y: 11.0).offset(by: st), controlPoint2: CGPoint(x: 14.0, y: 11.6715729).offset(by: st))
                path.addCurve(to: CGPoint(x: 12.5, y: 14.0).offset(by: st), controlPoint1: CGPoint(x: 14.0, y: 13.3284271).offset(by: st), controlPoint2: CGPoint(x: 13.3284271, y: 14.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 11.0, y: 12.5).offset(by: st), controlPoint1: CGPoint(x: 11.6715729, y: 14.0).offset(by: st), controlPoint2: CGPoint(x: 11.0, y: 13.3284271).offset(by: st))
                path.addCurve(to: CGPoint(x: 12.5, y: 11.0).offset(by: st), controlPoint1: CGPoint(x: 11.0, y: 11.6715729).offset(by: st), controlPoint2: CGPoint(x: 11.6715729, y: 11.0).offset(by: st))
                path.move(to: CGPoint(x: 9.0, y: 7.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 11.5, y: 9.5).offset(by: st), controlPoint1: CGPoint(x: 10.3807119, y: 7.0).offset(by: st), controlPoint2: CGPoint(x: 11.5, y: 8.11928813).offset(by: st))
                path.addCurve(to: CGPoint(x: 9.0, y: 12.0).offset(by: st), controlPoint1: CGPoint(x: 11.5, y: 10.8807119).offset(by: st), controlPoint2: CGPoint(x: 10.3807119, y: 12.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 6.5, y: 9.5).offset(by: st), controlPoint1: CGPoint(x: 7.61928813, y: 12.0).offset(by: st), controlPoint2: CGPoint(x: 6.5, y: 10.8807119).offset(by: st))
                path.addCurve(to: CGPoint(x: 9.0, y: 7.0).offset(by: st), controlPoint1: CGPoint(x: 6.5, y: 8.11928813).offset(by: st), controlPoint2: CGPoint(x: 7.61928813, y: 7.0).offset(by: st))
                return path.cgPath
            case "smooth":
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0.0, y: 8.0).offset(by: st))
                path.addLine(to: CGPoint(x: 6.0, y: 14.0).offset(by: st))
                path.addLine(to: CGPoint(x: 14.0, y: 14.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 5.95, y: 2.0).offset(by: st), controlPoint1: CGPoint(x: 10.0, y: 12.0).offset(by: st), controlPoint2: CGPoint(x: 5.95, y: 8.0).offset(by: st))
                path.addLine(to: CGPoint(x: 0.0, y: 2.0).offset(by: st))
                path.addLine(to: CGPoint(x: 0.0, y: 8.0).offset(by: st))
                return path.cgPath
            case "curvy":
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 14.0, y: 13.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 5.95, y: 0.0).offset(by: st), controlPoint1: CGPoint(x: 7.0, y: 9.0).offset(by: st), controlPoint2: CGPoint(x: 5.95, y: 4.0).offset(by: st))
                path.addLine(to: CGPoint(x: 0.0, y: 0.0).offset(by: st))
                path.addLine(to: CGPoint(x: 0.0, y: 9.0).offset(by: st))
                path.addCurve(to: CGPoint(x: 14.0, y: 13.0).offset(by: st), controlPoint1: CGPoint(x: 4.0, y: 12.0).offset(by: st), controlPoint2: CGPoint(x: 7.0, y: 13.0).offset(by: st))
                path.close()
                return path.cgPath
            default:
                return nil
        }
    }
    
    func drawPath() -> UIBezierPath {
        let width = bounds.width
        let height = bounds.height
        let padding: CGFloat = 0
        let paddingR: CGFloat = paddingr
        let path = UIBezierPath()
        
        path.move(to: CGPoint(x: padding + radius1, y: 0))
        
        path.addLine(to: CGPoint(x: width - radius2 - paddingR, y: 0))
        path.addQuadCurve(to: CGPoint(x: width - paddingR, y: radius2), controlPoint: CGPoint(x: width - paddingR, y: 0))
        
        path.addLine(to: CGPoint(x: width - paddingR, y: height - radius3))
        path.addQuadCurve(to: CGPoint(x: width - radius3 - paddingR, y: height), controlPoint: CGPoint(x: width - paddingR, y: height))
        
            
        path.addLine(to: CGPoint(x: padding + radius4, y: height))
        path.addQuadCurve(to: CGPoint(x: padding, y: height - radius4), controlPoint: CGPoint(x: padding, y: height))
        
        
        path.addLine(to: CGPoint(x: padding, y: radius1))
        path.addQuadCurve(to: CGPoint(x: padding + radius1, y: 0), controlPoint: CGPoint(x: padding, y: 0))
        path.close()
        
        return path
    }
}
