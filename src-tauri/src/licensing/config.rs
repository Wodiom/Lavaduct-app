//! The Polar values the Mac app reads from Info.plist (filled in through
//! viaduct-app's project.yml). None of them is a secret: the app only calls
//! Polar's public customer-portal endpoints. The same products are sold on
//! every platform, so a key bought for the Mac works here too.

use super::store::LicenseTier;

pub const ORGANIZATION_ID: &str = "760e4bf4-f5a2-4a74-8a22-66da54f6f33b";

/// Where a customer frees an activation or finds their keys.
pub const PORTAL_URL: &str = "https://polar.sh/magicelklabs/portal";

/// The Polar benefit each tier is sold under, the way a key's tier is told.
pub const BENEFIT_IDS: [(LicenseTier, &str); 3] = [
    (LicenseTier::Firefox, "c1919e84-c61a-457d-88a1-1eba94915d95"),
    (LicenseTier::Safari, "96da9e96-970b-494d-85ab-5780caa77b41"),
    (LicenseTier::Mixed, "82852254-3f6b-4395-a527-e9d930b87234"),
];

pub fn checkout_link(tier: LicenseTier) -> &'static str {
    match tier {
        LicenseTier::Firefox => {
            "https://buy.polar.sh/polar_cl_kYYElpaU4pmRWDwI5KJAtcbd6epjDwG5HcHZE08b7gp"
        }
        LicenseTier::Safari => {
            "https://buy.polar.sh/polar_cl_Ns3uKKSVeiB34PlvHjqM864ytr9YRigIvqc1j1Yy2cF"
        }
        LicenseTier::Mixed => {
            "https://buy.polar.sh/polar_cl_DoWnpwb5gqYljHloz8IEjnuG6FA6ItQIgiEYf04EsGx"
        }
    }
}

pub fn benefit_ids() -> Vec<(LicenseTier, String)> {
    BENEFIT_IDS
        .iter()
        .map(|(tier, id)| (*tier, (*id).to_string()))
        .collect()
}
