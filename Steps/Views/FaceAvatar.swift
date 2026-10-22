import SwiftUI
import UIKit

struct FaceAvatar: View {
    var image: UIImage?
    var name: String
    var size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let initial {
                ZStack {
                    Color.white.opacity(0.14)
                    Text(initial)
                        .font(.system(size: size * 0.36, weight: .semibold))
                        .foregroundStyle(.white)
                }
            } else {
                ZStack {
                    Color.white.opacity(0.14)
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 0.5))
    }

    private var initial: String? {
        let letters = name.split(whereSeparator: \.isWhitespace).compactMap(\.first)
        if letters.count >= 2 {
            return String(letters.prefix(2)).uppercased()
        }
        if let letter = name.first(where: \.isLetter) {
            return String(letter).uppercased()
        }
        return nil
    }
}
