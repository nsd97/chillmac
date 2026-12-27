/// Who may talk to the helper. It runs as root, so without this any program on the Mac could set the fans.
///
/// The requirement is from ChillMac 1.9.0 by Timothy Murphy (https://github.com/idevtim/chillmac, commit fef193c,
/// MIT, see LICENSE). Changed here: the team is Noah's, only "Developer ID" counts, and there's no fallback that
/// lets others in.
enum XPCSecurity {
    /// The app by its name, signed by Noah's team for use outside of Xcode. The two long numbers are Apple's marks
    /// for "Developer ID"; the app's own signature names the same ones (`codesign -d -r-`).
    static let clientRequirement = "identifier \"com.idevtim.ChillMac\" and anchor apple generic "
        + "and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
        + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
        + "and certificate leaf[subject.OU] = \"G73HRYY9K6\""
}
