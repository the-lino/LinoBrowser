import SwiftUI

/// Compatibility wrapper delegating manual SOCKS5/HTTP editing to the unified ProxyNodeEditorSheet.
struct ManualProxyEditorSheet: View {
    let kind: ManualProxyConfiguration.Kind
    let node: ProxyNode?
    let onSave: (ProxyNode) -> Void

    init(kind: ManualProxyConfiguration.Kind, node: ProxyNode?, onSave: @escaping (ProxyNode) -> Void) {
        self.kind = kind
        self.node = node
        self.onSave = onSave
    }

    var body: some View {
        ProxyNodeEditorSheet(
            initialChoice: kind == .socks5 ? .socks5 : .http,
            node: node,
            primaryButtonLabel: kind == .socks5 ? L10n.string("Save & Use SOCKS5") : L10n.string("Save & Use HTTP"),
            onSave: onSave
        )
    }
}
