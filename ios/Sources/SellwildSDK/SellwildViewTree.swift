// SellwildViewTree.swift
//
// Walks SellwildAdView does through the views around and inside it.

import AVFoundation
import UIKit

enum SellwildViewTree {

    /// Depth-first collect every `AVPlayerLayer`-backed view in the subtree
    /// rooted at `root` (mirrors `SellwildAdAudioGuard.webViews(in:)`).
    static func playerLayers(in root: UIView) -> [AVPlayerLayer] {
        var found: [AVPlayerLayer] = []
        if let layer = root.layer as? AVPlayerLayer { found.append(layer) }
        for sub in root.subviews { found.append(contentsOf: playerLayers(in: sub)) }
        return found
    }

    /// The view controller `view` is in, found up its responder chain.
    static func nearestViewController(to view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }
}
