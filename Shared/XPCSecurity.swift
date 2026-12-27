/// Who may talk to the helper. It runs as root, so without this any program on the Mac could set the fans.
///
/// The requirement is from ChillMac 1.9.0 by Timothy Murphy (https://github.com/idevtim/chillmac, commit fef193c,
/// MIT, see LICENSE). Changed here: the team is Noah's, and there's no fallback that lets others in.
enum XPCSecurity {
    /// The app by its name, signed by Noah's team, with a certificate that Apple gave out.
    static let clientRequirement = "identifier \"com.idevtim.ChillMac\" and anchor apple generic "
        + "and certificate leaf[subject.OU] = \"G73HRYY9K6\""
}
