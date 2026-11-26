//! The installation registry has its own validated request objects (Cox cb31e18a).
use cortex_module::installation::HttpOperation;
use cortex_types::{TeamId, WorkerId};
use serde::{Deserialize, Deserializer, Serialize};

use crate::labels::{job_roles_check, name_key};

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Syntax,
    Invalid,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProjectCreate {
    pub name: String,
    #[serde(default, deserialize_with = "present")]
    pub display_name: Option<String>,
    #[serde(default, deserialize_with = "present")]
    pub description: Option<String>,
    #[serde(default)]
    pub labels: Labels,
    pub lead: Rename,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rename {
    pub name: String,
    #[serde(default, deserialize_with = "present")]
    pub display_name: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProjectUpdate {
    #[serde(default, deserialize_with = "present")]
    pub description: Option<String>,
    #[serde(default, deserialize_with = "present")]
    pub labels: Option<Labels>,
}

#[derive(Deserialize, Serialize, Default)]
#[serde(deny_unknown_fields)]
pub struct Labels {
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    kind: Option<String>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    key: Option<String>,
    #[serde(
        rename = "turnkey.repo",
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    repo: Option<String>,
    #[serde(
        rename = "turnkey.ref",
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    reference: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WorkerCreate {
    pub name: String,
    #[serde(default, deserialize_with = "present")]
    pub display_name: Option<String>,
    #[serde(default, deserialize_with = "present")]
    pub role: Option<Role>,
    #[serde(default, deserialize_with = "present")]
    pub team_id: Option<TeamId>,
    #[serde(default, deserialize_with = "present")]
    pub reports_to: Option<WorkerId>,
    #[serde(default)]
    pub job_roles: Vec<String>,
    #[serde(default)]
    pub mode: Mode,
    #[serde(default, deserialize_with = "present")]
    pub profile_ref: Option<Profile>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WorkerUpdate {
    #[serde(default, deserialize_with = "present")]
    pub team_id: Option<TeamId>,
    #[serde(default, deserialize_with = "present")]
    pub reports_to: Option<WorkerId>,
    #[serde(default, deserialize_with = "present")]
    pub job_roles: Option<Vec<String>>,
    #[serde(default, deserialize_with = "present")]
    pub mode: Option<Mode>,
    #[serde(default, deserialize_with = "present")]
    pub profile_ref: Option<Profile>,
}

#[derive(Copy, Clone, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    #[default]
    Model,
    Deterministic,
}

impl Mode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Model => "model",
            Self::Deterministic => "deterministic",
        }
    }
}

#[derive(Copy, Clone, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    #[default]
    Member,
    TeamLead,
}

impl Role {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Member => "member",
            Self::TeamLead => "team_lead",
        }
    }
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Profile {
    path: String,
    sha256: String,
    project_commit: String,
}

pub enum Input {
    CreateProject(ProjectCreate),
    Rename(Rename),
    UpdateProject(ProjectUpdate),
    CreateWorker(WorkerCreate),
    UpdateWorker(WorkerUpdate),
}

pub fn parse(operation: HttpOperation, body: &[u8]) -> Result<Input, Error> {
    // Serde also accepts positional sequences for some structs. Validate object
    // containers before the strict typed decode checks fields and duplicates.
    let shape: serde_json::Value = serde_json::from_slice(body).map_err(|_| Error::Syntax)?;
    let fields = shape.as_object().ok_or(Error::Invalid)?;
    if ["lead", "labels", "profile_ref"]
        .into_iter()
        .any(|name| fields.get(name).is_some_and(|value| !value.is_object()))
    {
        return Err(Error::Invalid);
    }
    use HttpOperation as Op;
    let input = match operation {
        Op::CreateProject => Input::CreateProject(decode(body)?),
        Op::RenameProject | Op::RenameWorker => Input::Rename(decode(body)?),
        Op::UpdateProject => Input::UpdateProject(decode(body)?),
        Op::CreateWorker => Input::CreateWorker(decode(body)?),
        Op::UpdateWorker => Input::UpdateWorker(decode(body)?),
        _ => return Err(Error::Invalid),
    };
    let valid = match &input {
        Input::CreateProject(value) => {
            name(&value.name)
                && text(value.display_name.as_deref(), 256, false)
                && text(value.description.as_deref(), 4096, true)
                && value.labels.valid()
                && rename(&value.lead)
        }
        Input::Rename(value) => rename(value) && value.display_name.is_none(),
        Input::UpdateProject(value) => {
            text(value.description.as_deref(), 4096, true)
                && value.labels.as_ref().is_none_or(Labels::valid)
        }
        Input::CreateWorker(value) => {
            name(&value.name)
                && text(value.display_name.as_deref(), 256, false)
                && (value.role.is_none() || value.team_id.is_some())
                && job_roles_check(&value.job_roles).is_ok()
                && value.profile_ref.as_ref().is_none_or(Profile::valid)
        }
        Input::UpdateWorker(value) => {
            value
                .job_roles
                .as_ref()
                .is_none_or(|roles| job_roles_check(roles).is_ok())
                && value.profile_ref.as_ref().is_none_or(Profile::valid)
        }
    };
    if valid {
        Ok(input)
    } else {
        Err(Error::Invalid)
    }
}

impl Labels {
    fn valid(&self) -> bool {
        text(self.kind.as_deref(), 64, false)
            && text(self.key.as_deref(), 64, false)
            && text(self.reference.as_deref(), 128, false)
            && text(self.repo.as_deref(), 512, false)
            && self.repo.as_deref().is_none_or(|value| {
                value
                    .strip_prefix("https://")
                    .and_then(|remainder| remainder.split(['/', '?', '#']).next())
                    .is_some_and(|authority| !authority.is_empty() && !authority.contains('@'))
                    && !value.chars().any(|c| c.is_whitespace() || c.is_control())
                    && !value.contains('\\')
                    && url::Url::parse(value).is_ok_and(|url| {
                        url.scheme() == "https"
                            && url.has_host()
                            && url.username().is_empty()
                            && url.password().is_none()
                            && url.query().is_none()
                            && url.fragment().is_none()
                    })
            })
    }
}

impl Profile {
    fn valid(&self) -> bool {
        fn hex(text: &str, size: usize) -> bool {
            text.len() == size
                && text
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        }
        text(Some(&self.path), 512, false)
            && !self.path.chars().any(char::is_control)
            && !self.path.starts_with('/')
            && !self.path.contains('\\')
            && !self.path.contains(':')
            && !self
                .path
                .split('/')
                .any(|part| matches!(part, "" | "." | ".."))
            && hex(&self.sha256, 64)
            && hex(&self.project_commit, 40)
    }
}

fn name(value: &str) -> bool {
    name_key(value).is_some_and(|key| key == value)
}

fn rename(value: &Rename) -> bool {
    name(&value.name) && text(value.display_name.as_deref(), 256, false)
}

fn text(value: Option<&str>, limit: usize, multiline: bool) -> bool {
    value.is_none_or(|text| {
        !text.is_empty()
            && text.chars().count() <= limit
            && text
                .chars()
                .all(|character| character >= ' ' || multiline && matches!(character, '\n' | '\t'))
    })
}

fn present<'de, D: Deserializer<'de>, T: Deserialize<'de>>(d: D) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

fn decode<T: for<'de> Deserialize<'de>>(body: &[u8]) -> Result<T, Error> {
    cortex_module::strict_from_slice(body).map_err(|error| match error {
        cortex_module::StrictError::Syntax => Error::Syntax,
        _ => Error::Invalid,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repository_requires_a_raw_authority_and_control_free_url() {
        for value in [
            "https:///example.test/project",
            "https:////example.test/project",
            "https://example.test/path\u{0085}",
            "https://example.test/path\u{007f}",
        ] {
            let body = serde_json::json!({"labels": {"turnkey.repo": value}});
            assert!(matches!(
                parse(
                    HttpOperation::UpdateProject,
                    &serde_json::to_vec(&body).unwrap()
                ),
                Err(Error::Invalid)
            ));
        }
        let valid = br#"{"labels":{"turnkey.repo":"https://example.test/project"}}"#;
        assert!(parse(HttpOperation::UpdateProject, valid).is_ok());
    }

    #[test]
    fn registry_payloads_use_named_objects_at_every_level() {
        assert!(matches!(
            parse(HttpOperation::RenameProject, br#"["lowercase", "name"]"#),
            Err(Error::Invalid)
        ));
        assert!(matches!(
            parse(
                HttpOperation::UpdateProject,
                br#"{"labels":["x","y","z","a"]}"#
            ),
            Err(Error::Invalid)
        ));
        assert!(matches!(
            parse(
                HttpOperation::CreateProject,
                br#"{"name":"project","lead":["lead","Lead"]}"#
            ),
            Err(Error::Invalid)
        ));
    }

    #[test]
    fn profile_rejects_controls_and_job_roles_rejects_explicit_null() {
        let body = serde_json::json!({"profile_ref": {
            "path": "persona/with\u{007f}control.md",
            "sha256": "a".repeat(64),
            "project_commit": "b".repeat(40),
        }});
        assert!(matches!(
            parse(
                HttpOperation::UpdateWorker,
                &serde_json::to_vec(&body).unwrap()
            ),
            Err(Error::Invalid)
        ));
        assert!(matches!(
            parse(HttpOperation::UpdateWorker, br#"{"job_roles":null}"#),
            Err(Error::Invalid)
        ));
        assert!(parse(HttpOperation::UpdateWorker, br#"{"job_roles":[]}"#).is_ok());
    }
}
