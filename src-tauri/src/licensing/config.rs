//! The Polar values the Mac app reads from Info.plist (filled in through
//! viaduct-app's project.yml). None of them is a secret: the app only calls
//! Polar's public customer-portal endpoints. The same products are sold on
//! every platform, so a key bought for the Mac works here too.

use super::store::LicenseTier;

pub const ORGANIZATION_ID: &str = "760e4bf4-f5a2-4a74-8a22-66da54f6f33b";

/// Where a customer frees an activation or finds their keys.
pub const PORTAL_URL: &str = "https://polar.sh/magicelklabs/portal";

/// The Polar benefits a Pro key is sold under, the way a key's tier is told:
/// Pro's own, and the Mixed license that once covered both apps, which
/// isn't sold anymore but whose keys keep working.
pub const BENEFIT_IDS: [(LicenseTier, &str); 2] = [
    (LicenseTier::Pro, "c1919e84-c61a-457d-88a1-1eba94915d95"),
    (LicenseTier::Pro, "82852254-3f6b-4395-a527-e9d930b87234"),
];

/// Viaduct for Mac's Pro benefit. Its keys unlock Safari, which Lavaduct
/// doesn't convert to.
pub const VIADUCT_BENEFIT_ID: &str = "96da9e96-970b-494d-85ab-5780caa77b41";

/// Pro's Polar checkout.
pub const CHECKOUT_LINK: &str =
    "https://buy.polar.sh/polar_cl_kYYElpaU4pmRWDwI5KJAtcbd6epjDwG5HcHZE08b7gp";

pub fn benefit_ids() -> Vec<(LicenseTier, String)> {
    BENEFIT_IDS
        .iter()
        .map(|(tier, id)| (*tier, (*id).to_string()))
        .collect()
}
