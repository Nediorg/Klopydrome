import AppKit
import SwiftUI

struct LibraryHeader<MenuContent: View>: View {
    let title: String
    var titleVisible: Bool = true
    @Binding var searchText: String
    var isLoading: Bool = false
    var filteredCount: Int?
    var totalCount: Int?
    private var isSearchExpanded: Binding<Bool>?
    @ViewBuilder let menuContent: MenuContent

    @State private var internalSearchVisible = false
    @State private var focusTrigger = 0

    private var searchVisible: Bool {
        get { (isSearchExpanded ?? $internalSearchVisible).wrappedValue }
        nonmutating set { (isSearchExpanded ?? $internalSearchVisible).wrappedValue = newValue }
    }

    init(
        title: String,
        titleVisible: Bool = true,
        searchText: Binding<String>,
        isLoading: Bool = false,
        filteredCount: Int? = nil,
        totalCount: Int? = nil,
        isSearchExpanded: Binding<Bool>? = nil,
        @ViewBuilder menuContent: () -> MenuContent
    ) {
        self.title = title
        self.titleVisible = titleVisible
        self._searchText = searchText
        self.isLoading = isLoading
        self.filteredCount = filteredCount
        self.totalCount = totalCount
        self.isSearchExpanded = isSearchExpanded
        self.menuContent = menuContent()
    }

    var body: some View {
        ZStack {
            if !title.isEmpty {
                Text(title.localized)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 90)
                    .opacity(titleVisible && !searchVisible ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: searchVisible)
                    .animation(.easeInOut(duration: 0.18), value: titleVisible)
            }

            HStack(spacing: 8) {
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 26, height: 26)
                        .transition(.opacity)
                        .help("Loading".localized)
                        .accessibilityLabel("Loading".localized)
                }

                if let filteredCount, let totalCount, !searchText.isEmpty {
                    Text(L10n.format("format.filter.count", filteredCount, totalCount))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.trailing, 2)
                }

                Menu {
                    menuContent
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 14))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Color.secondary)
                    .frame(height: 26)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(Color.secondary)
                .fixedSize()
                .hoverFill()
                .help("Settings".localized)
                .accessibilityLabel("Settings".localized)

                ExpandableHeaderSearchSlot(
                    width: searchVisible ? 170 : 26,
                    isExpanded: searchVisible,
                    text: $searchText,
                    placeholder: "Search".localized,
                    focusTrigger: focusTrigger,
                    onExpand: expandSearch,
                    onCancel: collapseSearch,
                    onEmptyBlur: collapseSearchIfEmpty
                )
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 20)
        .onAppear {
            if !searchText.isEmpty {
                searchVisible = true
            }
        }
        .background {
            Button("") {
                expandSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func expandSearch() {
        withAnimation(Motion.spring(Motion.expand)) {
            searchVisible = true
        }
        focusTrigger &+= 1
    }

    private func collapseSearch() {
        withAnimation(Motion.spring(Motion.expand)) {
            searchText = ""
            searchVisible = false
        }
    }

    private func collapseSearchIfEmpty() {
        guard searchText.isEmpty, searchVisible else { return }
        withAnimation(Motion.spring(Motion.expand)) {
            searchVisible = false
        }
    }
}

private struct ExpandableHeaderSearchSlot: View, Animatable {
    private static let collapsedWidth: CGFloat = 26
    private static let expandedWidth: CGFloat = 170

    var width: CGFloat
    let isExpanded: Bool
    @Binding var text: String
    let placeholder: String
    let focusTrigger: Int
    let onExpand: () -> Void
    let onCancel: () -> Void
    let onEmptyBlur: () -> Void

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    var body: some View {
        let clampedWidth = max(Self.collapsedWidth, width)
        let progress = min(
            max((clampedWidth - Self.collapsedWidth) / (Self.expandedWidth - Self.collapsedWidth), 0),
            1
        )
        let showField = isExpanded || progress > 0.05

        ZStack(alignment: .trailing) {
            if showField {
                NativeHeaderSearchField(
                    text: $text,
                    placeholder: placeholder,
                    focusTrigger: focusTrigger,
                    width: clampedWidth,
                    isExpanded: isExpanded,
                    onCancel: onCancel,
                    onEmptyBlur: onEmptyBlur
                )
                .frame(width: clampedWidth, height: 22)
                .opacity(max(0.25, progress))
                .allowsHitTesting(isExpanded)
            } else {
                Button(action: onExpand) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                        .hoverFill()
                }
                .buttonStyle(.plain)
                .help("Search".localized)
                .accessibilityLabel("Search".localized)
            }
        }
        .frame(width: clampedWidth, height: 26)
    }
}

private final class FocusableHeaderSearchField: NSSearchField {
    var onAttachedToWindow: ((NSSearchField) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        onAttachedToWindow?(self)
    }
}

private struct NativeHeaderSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTrigger: Int
    let width: CGFloat
    let isExpanded: Bool
    let onCancel: () -> Void
    let onEmptyBlur: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = FocusableHeaderSearchField()
        field.placeholderString = placeholder
        field.stringValue = text
        field.controlSize = .regular
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.target = context.coordinator
        field.action = #selector(Coordinator.handleSearchAction(_:))
        field.delegate = context.coordinator
        context.coordinator.lastFocusTrigger = focusTrigger
        let coordinator = context.coordinator
        field.onAttachedToWindow = { [weak coordinator] attachedField in
            coordinator?.focusIfNeeded(attachedField)
        }
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        CGSize(width: max(26, proposal.width ?? width), height: 22)
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if isExpanded, context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            context.coordinator.focusIfNeeded(nsView)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: NativeHeaderSearchField
        var lastFocusTrigger = -1
        private var focusedAt: CFAbsoluteTime?

        init(_ parent: NativeHeaderSearchField) {
            self.parent = parent
        }

        func focusIfNeeded(_ field: NSSearchField) {
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.parent.isExpanded, let window = field.window else { return }
                if field.currentEditor() == nil {
                    window.makeFirstResponder(field)
                }
                self.focusedAt = CFAbsoluteTimeGetCurrent()
            }
        }

        @objc func handleSearchAction(_ sender: NSSearchField) {
            if parent.text != sender.stringValue {
                parent.text = sender.stringValue
            }
            if sender.stringValue.isEmpty, sender.currentEditor() == nil {
                parent.onEmptyBlur()
            }
        }

        func searchFieldDidEndSearching(_ sender: NSSearchField) {
            if parent.text != sender.stringValue {
                parent.text = sender.stringValue
            }
            if sender.stringValue.isEmpty, sender.currentEditor() == nil {
                parent.onEmptyBlur()
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            guard parent.isExpanded,
                  let focusedAt,
                  CFAbsoluteTimeGetCurrent() - focusedAt > 0.3,
                  field.stringValue.isEmpty else {
                return
            }
            parent.onEmptyBlur()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                control.window?.makeFirstResponder(nil)
                parent.onCancel()
                return true
            }
            return false
        }
    }
}
