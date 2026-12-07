import Foundation

/// Which product this binary is.
///
/// - **Public** (default): the App Store app. Sign in with Apple or email, any number of trips, invites.
/// - **Crew** (`CREW_BUILD`): the private TestFlight build for one group of friends. "Who are you?" picker,
///   the built-in Puerto Rico trip and guide, easter eggs. Xcode Cloud turns it on for the `crew-testflight`
///   branch (see `ci_scripts/ci_post_clone.sh`).
///
/// Both paths are always compiled; code branches on this constant at run time so tests cover both.
enum BuildFlavor {
    #if CREW_BUILD
    static let isCrew = true
    #else
    static let isCrew = false
    #endif
}
