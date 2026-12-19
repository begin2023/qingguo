import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class PhoneSystemVolumeController {
    private weak var volumeView: MPVolumeView?

    func attach(_ view: MPVolumeView) {
        volumeView = view
        view.showsVolumeSlider = true
    }

    func currentValue() -> Double {
        if let slider = currentSlider() {
            return Double(slider.value)
        }
        return Double(AVAudioSession.sharedInstance().outputVolume)
    }

    @discardableResult
    func setValue(_ value: Double) -> Double {
        let clamped = min(1, max(0, value))
        guard let slider = currentSlider() else {
            return Double(AVAudioSession.sharedInstance().outputVolume)
        }
        slider.setValue(Float(clamped), animated: false)
        slider.sendActions(for: .touchUpInside)
        return Double(slider.value)
    }

    private func currentSlider() -> UISlider? {
        guard let volumeView else { return nil }
        volumeView.layoutIfNeeded()
        return Self.findSlider(in: volumeView)
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider {
            return slider
        }
        for subview in view.subviews {
            if let slider = findSlider(in: subview) {
                return slider
            }
        }
        return nil
    }
}

struct PhoneSystemVolumeView: UIViewRepresentable {
    let controller: PhoneSystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 240, height: 44))
        controller.attach(view)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        controller.attach(view)
    }
}
