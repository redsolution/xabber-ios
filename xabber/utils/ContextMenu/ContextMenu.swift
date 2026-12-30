//
//  CustomFocusedView.swift
//  Seekr
//
//  Created by macmin on 29/04/2020.
//  Copyright © 2020 macmin. All rights reserved.
//

import UIKit

public protocol ContextMenuItem {
    var title : String {
        get
    }
    var image : UIImage? {
        get
    }
    
    var value : String {
        get
    }
    
    var danger: Bool {
        get
    }

    var isEnabled: Bool {
        get
    }
}

extension ContextMenuItem {
    public var image: UIImage? {
        get { return nil }
    }

    public var isEnabled: Bool {
        get { return true }
    }
}

extension String : ContextMenuItem {
    public var title: String {
        get {
            return "\(self)"
        }
    }
    
    public var value: String {
        return "\(self)"
    }
    
    public var danger: Bool {
        return false
    }
    
}
public struct ContextMenuItemWithImage: ContextMenuItem {
    public var title: String
    public var image: UIImage?
    public var value: String
    public var danger: Bool
    public var isEnabled: Bool
    
    public init(title: String, image: UIImage?, value: String, danger: Bool, isEnabled: Bool = true) {
        self.title = title
        self.image = image
        self.value = value
        self.danger = danger
        self.isEnabled = isEnabled
    }
}

public protocol ContextMenuDelegate : AnyObject {
    func contextMenuDidSelect(_ contextMenu: ContextMenu, cell: ContextMenuCell, targetedView: UIView, didSelect value: String, primary: String?) -> Bool
    func contextMenuDidDeselect(_ contextMenu: ContextMenu, cell: ContextMenuCell, targetedView: UIView, didDeselect value: String, primary: String?)
    func contextMenuDidAppear(_ contextMenu: ContextMenu)
    func contextMenuDidDisappear(_ contextMenu: ContextMenu)
}
extension ContextMenuDelegate {
    func contextMenuDidAppear(_ contextMenu: ContextMenu){}
    func contextMenuDidDisappear(_ contextMenu: ContextMenu){}
}

public var CM : ContextMenu = ContextMenu()

public class ContextMenuConstants {
    
    public enum HorizontalDirection {
        case left
        case center
        case right
    }

    public enum VerticalPlacement {
        case automatic
        case aboveTarget
    }
    
    public var MaxZoom : CGFloat = 1.05
    public var MinZoom : CGFloat = 0.95
    public var MenuDefaultHeight : CGFloat = 120
    public var MenuWidth : CGFloat = 250
    public var MenuMarginSpace : CGFloat = 16
    public var TopMarginSpace : CGFloat = 0
    public var BottomMarginSpace : CGFloat = 0
    public var HorizontalMarginSpace : CGFloat = 16
    public var ItemDefaultHeight : CGFloat = 44
    
    public var LabelDefaultFont : UIFont = .systemFont(ofSize: 14)
    public var LabelDefaultColor : UIColor = {
        if #available(iOS 13.0, *) {
            UIColor.label.withAlphaComponent(0.95)
        } else {
            UIColor.black.withAlphaComponent(0.95)
        }
    }()
    public var ItemDefaultColor : UIColor = {
        if #available(iOS 13.0, *) {
            UIColor.systemBackground.withAlphaComponent(0.95)
        } else {
            UIColor.white.withAlphaComponent(0.95)
        }
    }()
    
    public var MenuCornerRadius : CGFloat = 12
    public var BlurEffectEnabled : Bool = true
    public var BlurEffectDefault : UIBlurEffect = UIBlurEffect(style: .regular)
    public var BackgroundViewColor : UIColor = UIColor.black.withAlphaComponent(0.6)
    
    public var DismissOnItemTap : Bool = false
    public var horizontalDirection: HorizontalDirection = .left
    public var verticalPlacement: VerticalPlacement = .automatic
    public var targetedViewShadowEnabled: Bool = true
    var roundedTargetSnapshotRadius: CGFloat?
}

open class ContextMenu: NSObject {
    
    // MARK:- open Variables
    open var currentMessagePrimary: String?
    open var MenuConstants = ContextMenuConstants()
    open var viewTargeted: UIView!
    open var placeHolderView : UIView?
    open var headerView : UIView?
    open var footerView : UIView?
    open var nibView: UINib?
    open var cellClassView: ContextMenuCell.Type = ContextMenuTextCell.self
    open var closeAnimation = true
    
    open var onItemTap : ((_ value: String) -> Bool)?
    open var onViewAppear : ((UIView) -> Void)?
    open var onViewDismiss : ((UIView) -> Void)?
    
    open var items = [[ContextMenuItem]]()
    
    // MARK:- Private Variables
    private weak var delegate : ContextMenuDelegate?
    
    private var mainViewRect : CGRect
    public var customView = UIView()
    private var blurEffectView = UIVisualEffectView()
    private var closeButton = UIButton()
    private var targetedImageView = UIImageView()
    private var menuView = UIView()
    private weak var messageBubble: UIView?
    public var tableView = UITableView()
    private var tableViewConstraint : NSLayoutConstraint?
    private var zoomedTargetedSize = CGRect()
    
    private var menuHeight : CGFloat = 180
    private var isLandscape : Bool = false
    
    private var touchGesture : UITapGestureRecognizer?
    private var closeGesture : UITapGestureRecognizer?
    
    private var tvH : CGFloat = 0.0
    private var tvW : CGFloat = 0.0
    private var tvY : CGFloat = 0.0
    private var tvX : CGFloat = 0.0
    private var mH : CGFloat = 0.0
    private var mW : CGFloat = 0.0
    private var mY : CGFloat = 0.0
    private var mX : CGFloat = 0.0
    
    private var topMarginSpace: CGFloat {
        customView.safeAreaInsets.top + MenuConstants.TopMarginSpace
    }
    private var bottomMarginSpace: CGFloat {
        customView.safeAreaInsets.bottom + MenuConstants.BottomMarginSpace
    }
    
    // MARK:- Init Functions
    public init(window: UIView? = nil) {
        let wind = window ?? UIApplication.shared.windows.first ?? UIApplication.shared.windows.first(where: {$0.isKeyWindow})
        self.customView = wind!
        self.mainViewRect = wind!.frame
    }
    
    init?(viewTargeted: UIView, window: UIView? = nil) {
        if let wind = window ?? UIApplication.shared.windows.first ?? UIApplication.shared.windows.first(where: {$0.isKeyWindow}) {
            self.customView = wind
            self.viewTargeted = viewTargeted
            self.mainViewRect = self.customView.frame
        } else {
            return nil
        }
    }
    
    public func updateWindow(window: UIView? = nil) {
//        let wind = window ?? UIApplication.shared.windows.first ?? UIApplication.shared.windows.first(where: {$0.isKeyWindow})
//        self.customView = wind!
//        if let frame = window?.bounds {
//            self.mainViewRect = frame
//        }
    }
    
    public init(viewTargeted: UIView, window: UIView) {
        self.viewTargeted = viewTargeted
        self.customView = window
        self.mainViewRect = window.frame
    }
    
    deinit {
        print("Deinit")
    }
    
    private var requiredMenuHeight: CGFloat {
        guard !items.isEmpty else { return MenuConstants.MenuDefaultHeight }
        let count = items.reduce(0) { $0 + $1.count }
        let rows = CGFloat(count) * MenuConstants.ItemDefaultHeight
        let accessories = (headerView?.frame.height ?? 0) + (footerView?.frame.height ?? 0)
        return rows + accessories + CGFloat(items.count - 1) * 8
    }

    // MARK:- Show, Change, Update Menu Functions
    open func showMenu(viewTargeted: UIView, delegate: ContextMenuDelegate, animated: Bool = true,
                       messageBubble: UIView? = nil) {
        NotificationCenter.default.addObserver(self, selector: #selector(self.rotated), name: UIDevice.orientationDidChangeNotification, object: nil)
        DispatchQueue.main.async {
            self.delegate = delegate
            self.messageBubble = messageBubble
            if let window = messageBubble?.window {
                self.customView = window
                self.mainViewRect = window.bounds
            }
            self.viewTargeted = viewTargeted
            self.menuHeight = self.requiredMenuHeight
            let targetImage = self.getRenderedImage()
            self.addBlurEffectView()
            self.addMenuView()
            self.addTargetedImageView(image: targetImage)
            self.openAllViews(animated: animated)
        }
    }
    
    open func changeViewTargeted(newView: UIView, animated: Bool = true){
        DispatchQueue.main.async {
            guard self.viewTargeted != nil else {
                print("targetedView is nil")
                return
            }
            self.viewTargeted.alpha = 1
            if let gesture = self.touchGesture {
                self.viewTargeted.removeGestureRecognizer(gesture)
            }
            self.viewTargeted = newView
            self.targetedImageView.image = self.getRenderedImage(afterScreenUpdates: true)
            if let gesture = self.touchGesture {
                self.viewTargeted.addGestureRecognizer(gesture)
            }
            self.updateTargetedImageViewPosition(animated: animated)
        }
    }
    
    open func updateView(animated: Bool = true){
        DispatchQueue.main.async {
            guard self.viewTargeted != nil else {
                print("targetedView is nil")
                return
            }
            guard self.customView.subviews.contains(self.targetedImageView) else {return}
            self.menuHeight = self.requiredMenuHeight
            self.viewTargeted.alpha = 0
            self.addMenuView()
            self.updateTargetedImageViewPosition(animated: animated)
        }
    }
    
    open func closeMenu() {
        self.closeAllViews()
    }
    
    open func closeMenu(withAnimation animation: Bool) {
        closeAllViews(withAnimation: animation)
    }
    
    // MARK:- Get Rendered Image Functions
    func getRenderedImage(afterScreenUpdates: Bool = false) -> UIImage{
        let renderer = UIGraphicsImageRenderer(size: viewTargeted.bounds.size)
        return renderer.image { context in
            if MenuConstants.roundedTargetSnapshotRadius != nil, let window = viewTargeted.window {
                // Capture the window so glass is composited with its backdrop.
                let frameInWindow = viewTargeted.convert(viewTargeted.bounds, to: window)
                context.cgContext.translateBy(x: -frameInWindow.minX, y: -frameInWindow.minY)
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
            } else {
                viewTargeted.contentScaleFactor = 3
                viewTargeted.drawHierarchy(in: viewTargeted.bounds, afterScreenUpdates: afterScreenUpdates)
            }
        }
    }
    
    func addBlurEffectView() {
        
        if !customView.subviews.contains(blurEffectView) {
            customView.addSubview(blurEffectView)
        }
        if MenuConstants.BlurEffectEnabled {
            blurEffectView.effect = MenuConstants.BlurEffectDefault
            blurEffectView.backgroundColor = .clear
        } else {
            blurEffectView.effect = nil
            blurEffectView.backgroundColor = MenuConstants.BackgroundViewColor
        }
        
        blurEffectView.frame = CGRect(x: mainViewRect.origin.x, y: mainViewRect.origin.y, width: mainViewRect.width, height: mainViewRect.height)
        if closeGesture == nil {
            blurEffectView.isUserInteractionEnabled = true
            closeGesture = UITapGestureRecognizer(target: self, action: #selector(self.dismissViewAction(_:)))
            blurEffectView.addGestureRecognizer(closeGesture!)
        }
    }
    
    @objc func dismissViewAction(_ sender: UITapGestureRecognizer? = nil){
        self.closeAllViews()
    }
    
    func addCloseButton() {
        
        if !customView.subviews.contains(closeButton) {
            customView.addSubview(closeButton)
        }
        closeButton.frame = CGRect(x: mainViewRect.origin.x, y: mainViewRect.origin.y, width: mainViewRect.width, height: mainViewRect.height)
        closeButton.setTitle("", for: .normal)
        closeButton.actionHandler(controlEvents: .touchUpInside) { //[weak self] in
            self.closeAllViews()
        }
    }
    
    func addTargetedImageView(image: UIImage) {
        
        if !customView.subviews.contains(targetedImageView) {
            customView.addSubview(targetedImageView)
        }
        
        let rect = viewTargeted.convert(mainViewRect.origin, to: nil)
        
        targetedImageView.image = image
        targetedImageView.layer.cornerRadius = MenuConstants.roundedTargetSnapshotRadius ?? 0
        targetedImageView.layer.cornerCurve = .continuous
        targetedImageView.clipsToBounds = MenuConstants.roundedTargetSnapshotRadius != nil
        targetedImageView.frame = CGRect(x: rect.x,
                                         y: rect.y,
                                         width: viewTargeted.frame.width,
                                         height: viewTargeted.frame.height)
        targetedImageView.layer.shadowColor = UIColor.black.cgColor
        targetedImageView.layer.shadowRadius = 16
        targetedImageView.layer.shadowOpacity = 0
        targetedImageView.isUserInteractionEnabled = true
        
    }
    
    func addMenuView() {
        
        if !customView.subviews.contains(menuView) {
            customView.addSubview(menuView)
            tableView = UITableView(frame: .zero, style: .grouped)
        } else {
            tableView.removeFromSuperview()
            tableView = UITableView(frame: .zero, style: .grouped)
        }
        
        let rect = viewTargeted.convert(mainViewRect.origin, to: nil)
        
        menuView.backgroundColor = MenuConstants.ItemDefaultColor
        menuView.layer.cornerRadius = MenuConstants.MenuCornerRadius
        menuView.clipsToBounds = true
        menuView.frame = CGRect(
            x: rect.x,
            y: rect.y,
            width: self.viewTargeted.frame.width, height: self.viewTargeted.frame.height
        )
        menuView.addSubview(tableView)
        
        tableView.dataSource = self
        tableView.delegate = self
        tableView.frame = menuView.bounds
        if let nibView = nibView {
            tableView.register(nibView, forCellReuseIdentifier: "ContextMenuCell")
        } else {
            tableView.register(cellClassView, forCellReuseIdentifier: "ContextMenuCell")
        }
        tableView.tableHeaderView = self.headerView
        tableView.tableFooterView = self.footerView
        tableView.clipsToBounds = true
        tableView.isScrollEnabled = false
        tableView.alwaysBounceVertical = false
        tableView.allowsMultipleSelection = true
        tableView.backgroundColor = .clear
        tableView.reloadData()
    }
    
    func openAllViews(animated: Bool = true){
        let rect = self.viewTargeted.convert(self.mainViewRect.origin, to: nil)
        viewTargeted.alpha = 0
        blurEffectView.alpha = 0
        closeButton.isUserInteractionEnabled = true
        targetedImageView.alpha = 1
        targetedImageView.layer.shadowOpacity = 0.0
        targetedImageView.isUserInteractionEnabled = true
        targetedImageView.frame = CGRect(x: rect.x, y: rect.y, width: self.viewTargeted.frame.width, height: self.viewTargeted.frame.height)
        menuView.alpha = 0
        menuView.isUserInteractionEnabled = true
        //        menuView.transform = CGAffineTransform.identity.scaledBy(x: 0, y: 0)
        menuView.frame = CGRect(x: rect.x, y: rect.y, width: self.viewTargeted.frame.width, height: self.viewTargeted.frame.height)
        
        if animated {
            UIView.animate(withDuration: 0.2) {
                self.blurEffectView.alpha = 1
                self.targetedImageView.layer.shadowOpacity = self.MenuConstants.targetedViewShadowEnabled ? 0.2 : 0
            }
        } else {
            self.blurEffectView.alpha = 1
            self.targetedImageView.layer.shadowOpacity = self.MenuConstants.targetedViewShadowEnabled ? 0.2 : 0
        }
        self.updateTargetedImageViewPosition(animated: animated)
        self.onViewAppear?(self.viewTargeted)
        
        self.delegate?.contextMenuDidAppear(self)
    }
    
    func closeAllViews() {
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        DispatchQueue.main.async {
            self.targetedImageView.isUserInteractionEnabled = false
            self.menuView.isUserInteractionEnabled = false
            self.closeButton.isUserInteractionEnabled = false
            
            let rect = self.viewTargeted.convert(self.mainViewRect.origin, to: nil)
            if self.closeAnimation {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.layoutSubviews, .curveEaseInOut, .allowUserInteraction], animations: {
                    self.prepareViewsForRemoveFromSuperView(with: rect)
                }) { (_) in
                    DispatchQueue.main.async {
                        self.removeAllViewsFromSuperView()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.prepareViewsForRemoveFromSuperView(with: rect)
                    self.removeAllViewsFromSuperView()
                }
            }
            self.onViewDismiss?(self.viewTargeted)
            self.delegate?.contextMenuDidDisappear(self)
        }
    }
    
    func closeAllViews(withAnimation animation: Bool = true) {
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        DispatchQueue.main.async {
            self.targetedImageView.isUserInteractionEnabled = false
            self.menuView.isUserInteractionEnabled = false
            self.closeButton.isUserInteractionEnabled = false
            
            let rect = self.viewTargeted.convert(self.mainViewRect.origin, to: nil)
            if animation {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.layoutSubviews, .curveEaseInOut, .allowUserInteraction], animations: {
                    self.prepareViewsForRemoveFromSuperView(with: rect)
                }) { (_) in
                    DispatchQueue.main.async {
                        self.removeAllViewsFromSuperView()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.prepareViewsForRemoveFromSuperView(with: rect)
                    self.removeAllViewsFromSuperView()
                }
            }
            self.onViewDismiss?(self.viewTargeted)
            self.delegate?.contextMenuDidDisappear(self)
        }
    }
    
    func prepareViewsForRemoveFromSuperView(with rect: CGPoint) {
        self.blurEffectView.alpha = 0
        self.targetedImageView.layer.shadowOpacity = 0
        self.targetedImageView.frame = CGRect(x: rect.x, y: rect.y, width: self.viewTargeted.frame.width, height: self.viewTargeted.frame.height)
        self.menuView.alpha = 0
        self.menuView.frame = CGRect(x: rect.x, y: rect.y, width: self.viewTargeted.frame.width, height: self.viewTargeted.frame.height)
    }
    
    func removeAllViewsFromSuperView() {
        self.viewTargeted?.alpha = 1
        self.targetedImageView.alpha = 0
        self.targetedImageView.removeFromSuperview()
        self.blurEffectView.removeFromSuperview()
        self.closeButton.removeFromSuperview()
        self.menuView.removeFromSuperview()
        self.tableView.removeFromSuperview()
    }
    
    @objc func rotated() {
        if UIDevice.current.orientation.isLandscape, !isLandscape {
            self.updateView()
            isLandscape = true
            print("Landscape")
        } else if !UIDevice.current.orientation.isLandscape, isLandscape {
            self.updateView()
            isLandscape = false
            print("Portrait")
        }
    }
    
    func getZoomedTargetedSize() -> CGRect{
        
        let rect = viewTargeted.convert(mainViewRect.origin, to: nil)
        let targetedImageFrame = viewTargeted.frame
        
        let backgroundWidth = mainViewRect.width - (2 * MenuConstants.HorizontalMarginSpace)
        let backgroundHeight = mainViewRect.height - topMarginSpace - bottomMarginSpace
        
        var zoomFactor = MenuConstants.MaxZoom
        
        var updatedWidth = targetedImageFrame.width // * zoomFactor
        var updatedHeight = targetedImageFrame.height // * zoomFactor
        
        if backgroundWidth > backgroundHeight {
            
            let zoomFactorHorizontalWithMenu = (backgroundWidth - MenuConstants.MenuWidth - MenuConstants.MenuMarginSpace)/updatedWidth
            let zoomFactorVerticalWithMenu = backgroundHeight/updatedHeight
            
            if zoomFactorHorizontalWithMenu < zoomFactorVerticalWithMenu {
                zoomFactor = zoomFactorHorizontalWithMenu
            } else {
                zoomFactor = zoomFactorVerticalWithMenu
            }
            if zoomFactor > MenuConstants.MaxZoom {
                zoomFactor = MenuConstants.MaxZoom
            }
            
            // Menu Height
            if self.menuHeight > backgroundHeight {
                self.menuHeight = backgroundHeight + MenuConstants.MenuMarginSpace
            }
        } else {
            
            let zoomFactorHorizontalWithMenu = backgroundWidth/(updatedWidth)
            let zoomFactorVerticalWithMenu = backgroundHeight/(updatedHeight + self.menuHeight + MenuConstants.MenuMarginSpace)
            
            if zoomFactorHorizontalWithMenu < zoomFactorVerticalWithMenu {
                zoomFactor = zoomFactorHorizontalWithMenu
            } else {
                zoomFactor = zoomFactorVerticalWithMenu
            }
            if zoomFactor > MenuConstants.MaxZoom {
                zoomFactor = MenuConstants.MaxZoom
            } else if zoomFactor < MenuConstants.MinZoom {
                zoomFactor = MenuConstants.MinZoom
            }
        }
        
        updatedWidth = (updatedWidth * zoomFactor)
        updatedHeight = (updatedHeight * zoomFactor)
        
        let updatedX = rect.x - (updatedWidth - targetedImageFrame.width)/2
        let updatedY = rect.y - (updatedHeight - targetedImageFrame.height)/2
        
        return CGRect(x: updatedX, y: updatedY, width: updatedWidth, height: updatedHeight)
        
    }
    
    func fixTargetedImageViewExtrudings() { // here I am checking for extruding part of ImageView
        if tvY > mainViewRect.height - bottomMarginSpace - tvH {
            tvY = mainViewRect.height - bottomMarginSpace - tvH
        }
        else if tvY < topMarginSpace {
            tvY = topMarginSpace
        }
        
        if tvX < MenuConstants.HorizontalMarginSpace {
            tvX = MenuConstants.HorizontalMarginSpace
        }
        else if tvX > mainViewRect.width - MenuConstants.HorizontalMarginSpace - tvW {
            tvX = mainViewRect.width - MenuConstants.HorizontalMarginSpace - tvW
        }
    }
    
    func updateHorizontalTargetedImageViewRect() {
        
        let rightClippedSpace = (tvW + MenuConstants.MenuMarginSpace + mW + tvX + MenuConstants.HorizontalMarginSpace) - mainViewRect.width
        let leftClippedSpace = -(tvX - MenuConstants.MenuMarginSpace - mW - MenuConstants.HorizontalMarginSpace)
        
        if leftClippedSpace > 0, rightClippedSpace > 0 {
            
            let diffY = mainViewRect.width - (mW + MenuConstants.MenuMarginSpace + tvW + MenuConstants.HorizontalMarginSpace + MenuConstants.HorizontalMarginSpace)
            if diffY > 0 {
                if (tvX + tvW/2) > mainViewRect.width/2 { //right
                    tvX = tvX + leftClippedSpace
                    mX = tvX - MenuConstants.MenuMarginSpace - mW
                } else { //left
                    tvX = tvX - rightClippedSpace
                    mX = tvX + MenuConstants.MenuMarginSpace + tvW
                }
            } else {
                if (tvX + tvW/2) > mainViewRect.width/2 { //right
                    tvX = mainViewRect.width - MenuConstants.HorizontalMarginSpace - tvW
                    mX = MenuConstants.HorizontalMarginSpace
                } else { //left
                    tvX = MenuConstants.HorizontalMarginSpace
                    mX = tvX + tvW + MenuConstants.MenuMarginSpace
                }
            }
        }
        else if rightClippedSpace > 0 {
            mX = tvX + mW - MenuConstants.HorizontalMarginSpace
            
//            tvX = tvX - rightClippedSpace
//            mX = tvX + MenuConstants.MenuMarginSpace + tvW
            
//            tvX = mainViewRect.width - MenuConstants.HorizontalMarginSpace - tvW
//            mX = MenuConstants.HorizontalMarginSpace
            
        }
        else if leftClippedSpace > 0  {
            mX = tvX + MenuConstants.MenuMarginSpace  + tvW
        }
        else {
            mX = tvX + MenuConstants.MenuMarginSpace + tvW
        }
        
        if mH >= (mainViewRect.height - topMarginSpace - bottomMarginSpace) {
            mY = topMarginSpace
            mH = mainViewRect.height - topMarginSpace - bottomMarginSpace
        }
        else if (tvY + mH) <= (mainViewRect.height - bottomMarginSpace) {
            mY = tvY
        }
        else if (tvY + mH) > (mainViewRect.height - bottomMarginSpace){
            mY = tvY - ((tvY + mH) - (mainViewRect.height - bottomMarginSpace))
        }
    }
    
    func updateVerticalTargetedImageViewRect() {
        
        let bottomClippedSpace = (tvH + MenuConstants.MenuMarginSpace + mH + tvY + bottomMarginSpace) - mainViewRect.height
        let topClippedSpace = -(tvY - MenuConstants.MenuMarginSpace - mH - topMarginSpace)
        
        // not enought space down
        
        if topClippedSpace > 0, bottomClippedSpace > 0 {
            
            let diffY = mainViewRect.height - (mH + MenuConstants.MenuMarginSpace + tvH + topMarginSpace + bottomMarginSpace)
            if diffY > 0 {
                if (tvY + tvH/2) > mainViewRect.height/2 { //down
                    tvY = tvY + topClippedSpace
                    mY = tvY - MenuConstants.MenuMarginSpace - mH
                } else { //up
                    tvY = tvY - bottomClippedSpace
                    mY = tvY + MenuConstants.MenuMarginSpace + tvH
                }
            } else {
                if (tvY + tvH/2) > mainViewRect.height/2 { //down
                    tvY = mainViewRect.height - bottomMarginSpace - tvH
                    mY = topMarginSpace
                    mH = mainViewRect.height - topMarginSpace - bottomMarginSpace - MenuConstants.MenuMarginSpace - tvH
                } else { //up
                    tvY = topMarginSpace
                    mY = tvY + tvH + MenuConstants.MenuMarginSpace
                    mH = mainViewRect.height - topMarginSpace - bottomMarginSpace - MenuConstants.MenuMarginSpace - tvH
                }
            }
        }
        else if bottomClippedSpace > 0 {
            mY = tvY - MenuConstants.MenuMarginSpace - mH
        }
        else if topClippedSpace > 0  {
            mY = tvY + MenuConstants.MenuMarginSpace  + tvH
        }
        else {
            mY = tvY + MenuConstants.MenuMarginSpace + tvH
        }
        
    }

    func updateAboveTargetMenuRect() {
        let availableHeightAboveTarget = max(0, tvY - MenuConstants.MenuMarginSpace - topMarginSpace)
        if mH > availableHeightAboveTarget {
            mH = availableHeightAboveTarget
        }
        mY = max(topMarginSpace, tvY - MenuConstants.MenuMarginSpace - mH)
    }
    
    // Keep the entire cell snapshot (including avatar) but anchor actions to
    // the actual message, which can occupy a small part of a wide iPad row.
    private func layoutMessageMenu(_ bubble: UIView) {
        mainViewRect = customView.bounds
        let safe = mainViewRect.inset(by: customView.safeAreaInsets).insetBy(dx: 8, dy: 8)
        let row = viewTargeted.convert(viewTargeted.bounds, to: customView)
        var anchor = bubble.convert(bubble.bounds, to: customView)
        let gap: CGFloat = 8
        // A pressed row may extend past the viewport. Bring its snapshot into
        // the safe area before deciding which side has room for the menu.
        let targetY = max(safe.minY, min(anchor.minY, safe.maxY - anchor.height))
        tvX = row.minX
        tvY = row.minY + targetY - anchor.minY
        anchor.origin.y = targetY
        tvW = row.width
        tvH = row.height
        mW = min(max(MenuConstants.MenuWidth, 278), safe.width)
        mH = min(menuHeight, max(44, safe.height - 64))
        let below = safe.maxY - anchor.maxY - gap
        let above = anchor.minY - safe.minY - gap
        let right = safe.maxX - anchor.maxX - gap
        let left = anchor.minX - safe.minX - gap
        if max(above, below) < mH && max(left, right) >= mW {
            mX = right >= left ? anchor.maxX + gap : anchor.minX - gap - mW
            mY = min(max(anchor.minY, safe.minY), safe.maxY - mH)
        } else {
            let x = anchor.midX < safe.midX ? anchor.minX : anchor.maxX - mW
            mX = min(max(x, safe.minX), safe.maxX - mW)
            if below >= mH || (above < mH && below >= above) {
                let edge = min(anchor.maxY, safe.maxY - gap - mH)
                tvY += edge - anchor.maxY
                mY = edge + gap
            } else {
                let edge = max(anchor.minY, safe.minY + gap + mH)
                tvY += edge - anchor.minY
                mY = edge - gap - mH
            }
        }
        tableView.isScrollEnabled = menuHeight > mH
        tableView.frame = CGRect(x: 0, y: 0, width: mW, height: mH)
        tableView.layoutIfNeeded()
    }

    func updateTargetedImageViewRect() {
        if let messageBubble, !messageBubble.bounds.isEmpty {
            layoutMessageMenu(messageBubble)
            return
        }
        
        self.mainViewRect = self.customView.frame
        
        let targetedImagePosition = getZoomedTargetedSize()
        
        tvH = targetedImagePosition.height
        tvW = targetedImagePosition.width
        tvY = targetedImagePosition.origin.y
        tvX = targetedImagePosition.origin.x
        mH = menuHeight
        mW = MenuConstants.MenuWidth
        mY = tvY + MenuConstants.MenuMarginSpace
        mX = MenuConstants.HorizontalMarginSpace
        
        self.fixTargetedImageViewExtrudings()
        
        let backgroundWidth = mainViewRect.width - (2 * MenuConstants.HorizontalMarginSpace)
        let backgroundHeight = mainViewRect.height - topMarginSpace - bottomMarginSpace
        
        
        switch MenuConstants.verticalPlacement {
        case .aboveTarget:
            self.updateHorizontalDirection()
            self.updateAboveTargetMenuRect()
        case .automatic:
            if backgroundHeight > backgroundWidth {
                self.updateHorizontalDirection()
                self.updateVerticalTargetedImageViewRect()
            } else {
                self.updateHorizontalTargetedImageViewRect()
            }
        }
        tableView.frame = CGRect(x: 0, y: 0, width: mW, height: mH)
        tableView.layoutIfNeeded()
        
    }
    
    func updateTargetedImageViewPosition(animated: Bool = true){
        
        self.updateTargetedImageViewRect()
        
        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.layoutSubviews, .curveEaseInOut, .allowUserInteraction]) { [weak self] in
                self?.updateTargetedImageViewPositionFrame()
            }
        } else {
            self.updateTargetedImageViewPositionFrame()
        }
    }
    
    func updateTargetedImageViewPositionFrame() {
        let weakSelf = self
        
        weakSelf.menuView.alpha = 1
        weakSelf.menuView.frame = CGRect(
            x: weakSelf.mX,
            y: weakSelf.mY,
            width: weakSelf.mW,
            height: weakSelf.mH
        )
        
        weakSelf.targetedImageView.frame = CGRect(
            x: weakSelf.tvX,
            y: weakSelf.tvY,
            width: weakSelf.tvW,
            height: weakSelf.tvH
        )
        
        weakSelf.blurEffectView.frame = CGRect(
            x: weakSelf.mainViewRect.origin.x,
            y: weakSelf.mainViewRect.origin.y,
            width: weakSelf.mainViewRect.width,
            height: weakSelf.mainViewRect.height
        )
        weakSelf.closeButton.frame = CGRect(
            x: weakSelf.mainViewRect.origin.x,
            y: weakSelf.mainViewRect.origin.y,
            width: weakSelf.mainViewRect.width,
            height: weakSelf.mainViewRect.height
        )
    }
    
    func updateHorizontalDirection() {
        switch MenuConstants.horizontalDirection {
        case .left:
            mX = MenuConstants.MenuMarginSpace
        case .center:
            mX = (mainViewRect.width / 2) - (mW / 2)
        case .right:
            mX = mainViewRect.width - MenuConstants.MenuMarginSpace - mW
        }
    }
}

extension ContextMenu : UITableViewDataSource, UITableViewDelegate {
    
    open func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.items[section].count
    }
    
    public func numberOfSections(in tableView: UITableView) -> Int {
        return self.items.count
    }
    
    
//    public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
//        if section == 0 {
//            return nil
//        } else {
//            return UIView(frame: CGRect(origin: .zero, size: CGSize(width: 8, height: 8)))
//        }
//    }
    
    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return " "
    }
    
    public func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        return nil
    }
    
    open func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ContextMenuCell", for: indexPath) as! ContextMenuCell
        cell.contextMenu = self
        cell.tableView = tableView
        cell.style = self.MenuConstants
        cell.item = self.items[indexPath.section][indexPath.row]
        cell.setup()
        return cell
    }
    
    open func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let item = self.items[indexPath.section][indexPath.row]
        guard item.isEnabled else {
            tableView.deselectRow(at: indexPath, animated: false)
            return
        }

        if self.onItemTap?(item.value) ?? false {
            self.closeAllViews()
            return
        }

        guard let cell = tableView.cellForRow(at: indexPath) as? ContextMenuCell else {
            return
        }

        if self.delegate?.contextMenuDidSelect(
            self,
            cell: cell,
            targetedView: self.viewTargeted,
            didSelect: item.value,
            primary: self.currentMessagePrimary) ?? false {
            self.closeAllViews()
        }
    }

    open func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        self.items[indexPath.section][indexPath.row].isEnabled ? indexPath : nil
    }
    
    public func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if section == 0 {
            return 0
        } else {
            return 8
        }
    }
    
    public func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        return 0
    }
    
    open func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) as? ContextMenuCell else {
            return
        }

        self.delegate?.contextMenuDidDeselect(
            self,
            cell: cell,
            targetedView: self.viewTargeted,
            didDeselect: self.items[indexPath.section][indexPath.row].value,
            primary: self.currentMessagePrimary)
    }
    
    open func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return MenuConstants.ItemDefaultHeight
    }
    
//    open func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
//        return MenuConstants.ItemDefaultHeight
//    }
    
}



@objc class ClosureSleeve: NSObject {
    let closure: () -> Void
    
    init (_ closure: @escaping () -> Void) {
        self.closure = closure
    }
    
    @objc func invoke () {
        closure()
    }
}

extension UIControl {
    func actionHandler(controlEvents control: UIControl.Event = .touchUpInside, ForAction action: @escaping () -> Void) {
        let sleeve = ClosureSleeve(action)
        addTarget(sleeve, action: #selector(ClosureSleeve.invoke), for: control)
        objc_setAssociatedObject(self, "[\(arc4random())]", sleeve, objc_AssociationPolicy.OBJC_ASSOCIATION_RETAIN)
    }
}
