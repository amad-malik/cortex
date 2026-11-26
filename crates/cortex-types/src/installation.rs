//! The closed installation-credential labels (interface 1.0). Errors never echo input.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum InstallationLabel {
    Kos,
    Nuvo,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
#[error("unknown installation label")]
pub struct UnknownInstallationLabel;

impl InstallationLabel {
    pub fn parse(value: &str) -> Result<Self, UnknownInstallationLabel> {
        match value {
            "kos" => Ok(Self::Kos),
            "nuvo" => Ok(Self::Nuvo),
            _ => Err(UnknownInstallationLabel),
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Kos => "kos",
            Self::Nuvo => "nuvo",
        }
    }
}
