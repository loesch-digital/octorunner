import SwiftUI

extension View {
    /// Signing out deletes the saved credentials, and GitHub never shows a token again. So every place asks first.
    func confirmsSignOut(_ request: Binding<AccountDisconnectRequest?>, signOut: @escaping (UUID) -> Void) -> some View {
        confirmationDialog(
            Text("Sign out of GitHub?", bundle: .module),
            isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: request.wrappedValue
        ) { account in
            Button(role: .destructive) { signOut(account.id) } label: { Text("Sign Out", bundle: .module) }
                .accessibilityHint(Text("Removes the confirmed account and its local credentials. It does not revoke access on GitHub.", bundle: .module))
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: { account in
            Text("Local credentials for @\(account.login) will be removed. Runner services keep running; GitHub authorization is not revoked.", bundle: .module)
        }
    }
}
