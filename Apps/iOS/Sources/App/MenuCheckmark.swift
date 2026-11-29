import PutioCore
import UIKit

extension UIImage {
  static let putioMenuCheckmark =
    UIImage(systemName: "checkmark")?.fixed(PutioTheme.Colors.accent) ?? UIImage()
  static let putioMenuCheckmarkSpace = UIGraphicsImageRenderer(size: putioMenuCheckmark.size)
    .image { _ in }

  static func putioMenuCheck(_ isChecked: Bool) -> UIImage {
    isChecked ? putioMenuCheckmark : putioMenuCheckmarkSpace
  }
}
