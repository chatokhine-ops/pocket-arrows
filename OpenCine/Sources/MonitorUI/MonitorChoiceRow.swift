#if os(iOS)
    import SwiftUI

    /// One setting on a small card: its name, and every choice as a key. One tap sets it; the white
    /// key is the one in use. No tabs and no wheel, so nothing hides behind a second step.
    public struct MonitorChoiceRow<Value: Hashable>: View {
        private let name: String
        private let options: [Value]
        private let selected: Value?
        private let enabled: Bool
        private let perLine: Int
        private let title: (Value) -> String
        private let select: (Value) -> Void

        public init(
            _ name: String, _ options: [Value], selected: Value?, enabled: Bool, perLine: Int? = nil,
            title: @escaping (Value) -> String, select: @escaping (Value) -> Void
        ) {
            self.name = name
            self.options = options
            self.selected = selected
            self.enabled = enabled
            self.perLine = perLine ?? (options.count > 4 ? 3 : max(1, options.count))
            self.title = title
            self.select = select
        }

        /// Up to four choices share one line; more take lines of three, short ones of `perLine`.
        private var columns: [GridItem] {
            Array(repeating: GridItem(.flexible(), spacing: 5), count: perLine)
        }

        public var body: some View {
            HStack(alignment: .top, spacing: 5) {
                // One size for every row: the column holds the longest name, DIRECTION, unshrunk.
                Text(verbatim: name).font(MonitorTheme.font(9, weight: .bold))
                    .foregroundStyle(MonitorTheme.secondary)
                    .lineLimit(1).fixedSize().frame(width: 58, height: 36, alignment: .leading)
                LazyVGrid(columns: columns, spacing: 5) {
                    ForEach(options, id: \.self) { option in key(option) }
                }
            }
            .opacity(enabled ? 1 : 0.5)
        }

        private func key(_ option: Value) -> some View {
            let on = option == selected
            return Button {
                if enabled, !on { select(option) }
            } label: {
                Text(verbatim: title(option)).font(MonitorTheme.font(11, weight: .semibold))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                    .foregroundStyle(on ? Color.black : MonitorTheme.text)
                    .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                    .background(on ? Color.white : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(MonitorButtonStyle())
            .accessibilityLabel(Text(verbatim: "\(name) \(title(option))"))
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
#endif
