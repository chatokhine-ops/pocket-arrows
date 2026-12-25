#if os(iOS)
    import SwiftUI

    /// The one close mark of the app: a white disc with a black cross. White, because blue and
    /// orange name cameras and red means recording. Every panel, popup and sheet uses it.
    public struct MonitorCloseMark: View {
        private let size: CGFloat

        public init(size: CGFloat = 32) { self.size = size }

        public var body: some View {
            Image(systemName: "xmark")
                .font(.system(size: size * 0.44, weight: .heavy))
                .foregroundStyle(Color.black)
                .frame(width: size, height: size)
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .frame(width: max(44, size), height: max(44, size))
                .contentShape(Rectangle())
        }
    }
#endif
