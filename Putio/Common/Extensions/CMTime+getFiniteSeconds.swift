import Foundation
import AVFoundation

extension CMTime {
    func getFiniteSeconds() -> Double? {
        seconds.isFinite ? seconds : nil
    }
}
