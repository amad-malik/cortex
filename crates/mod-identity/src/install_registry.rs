//! Installation registry projections through the identity module's ownership policies.
use cortex_db::{Actor, DbError, ModuleTx};
use cortex_types::{InstallationId, ModuleId, ProjectId, WorkerId};
use serde_json::Value;

pub mod input;
pub mod writes;

/// List the registry or read one project without exposing unclaimed or foreign rows.
pub async fn projects(
    tx: &mut ModuleTx,
    project: Option<ProjectId>,
) -> Result<Vec<Value>, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        let rows = sqlx::query_as::<_, (Option<String>, String)>(
            "SELECT n.name_key, jsonb_strip_nulls(jsonb_build_object(
                'id', p.id, 'name', n.name_key, 'lead_worker_id', p.lead_worker_id,
                'display_name', coalesce(m.display_name, n.name_key), 'description', m.description,
                'status', CASE WHEN m.retired_at IS NULL THEN 'active' ELSE 'retired' END,
                'labels', coalesce(m.labels, '{}'::jsonb)))::text
             FROM identity.projects p
             LEFT JOIN identity.names n ON n.project_id = p.id AND n.entity_id = p.id
                 AND n.entity_kind = 'project' AND n.current
             LEFT JOIN identity.install_project_metadata m ON m.project_id = p.id
             WHERE ($1::text::uuid IS NULL OR p.id = $1::text::uuid)
             ORDER BY p.id",
        )
        .bind(project.map(|id| id.to_string()))
        .fetch_all(tx.executor()?)
        .await?;
        decode(rows)
    })
    .await
}

/// Check project ownership before looking at any worker, including an empty roster.
pub async fn workers(tx: &mut ModuleTx, project: ProjectId) -> Result<Option<Vec<Value>>, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        let owned: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM identity.projects WHERE id = $1::text::uuid)",
        )
        .bind(project.to_string())
        .fetch_one(tx.executor()?)
        .await?;
        if !owned {
            return Ok(None);
        }

        let rows = sqlx::query_as::<_, (Option<String>, String)>(
            "SELECT n.name_key, jsonb_build_object(
                 'id', w.id, 'project_id', w.project_id, 'name', n.name_key, 'team_id', m.team_id,
                 'reports_to', mdata.reports_to, 'profile_ref', mdata.profile_ref,
                 'display_name', coalesce(mdata.display_name, n.name_key), 'job_roles', w.job_roles, 'mode', w.mode, 'status', w.state,
                 'role', CASE WHEN w.id = p.lead_worker_id THEN 'project_lead'
                              ELSE coalesce(m.role, 'member') END)::text
             FROM identity.workers w JOIN identity.projects p ON p.id = w.project_id
             LEFT JOIN identity.names n ON n.project_id = w.project_id AND n.entity_id = w.id
                 AND n.entity_kind = 'worker' AND n.current
             LEFT JOIN identity.team_members m ON m.project_id = w.project_id AND m.worker_id = w.id
             LEFT JOIN identity.install_worker_metadata mdata ON mdata.worker_id = w.id AND mdata.project_id = w.project_id
             WHERE w.project_id = $1::text::uuid AND w.kind = 'worker' ORDER BY w.id",
        )
        .bind(project.to_string())
        .fetch_all(tx.executor()?)
        .await?;
        decode(rows).map(Some)
    })
    .await
}

fn check_context(tx: &ModuleTx) -> Result<(), DbError> {
    if matches!(tx.context().actor, Actor::Installation(_)) && tx.context().project.is_none() {
        Ok(())
    } else {
        Err(DbError::Other(
            "installation registry context required".into(),
        ))
    }
}

fn decode(rows: Vec<(Option<String>, String)>) -> Result<Vec<Value>, DbError> {
    rows.into_iter()
        .map(|(name, json)| {
            if name.is_none() {
                return Err(DbError::Other(
                    "installation registry entry has no current name".into(),
                ));
            }
            serde_json::from_str(&json)
                .map_err(|_| DbError::Other("invalid installation registry value".into()))
        })
        .collect()
}

pub struct OwnedProject {
    pub id: ProjectId,
    pub installation: InstallationId,
    pub lead: WorkerId,
    pub lifetime_days: i32,
    pub active: bool,
}

pub async fn owned_project(
    tx: &mut ModuleTx,
    project: ProjectId,
) -> Result<Option<OwnedProject>, DbError> {
    owned_target(tx, Some(project), None)
        .await
        .map(|target| target.map(|(project, _)| project))
}

pub async fn owned_worker(
    tx: &mut ModuleTx,
    worker: WorkerId,
) -> Result<Option<(OwnedProject, bool)>, DbError> {
    owned_target(tx, None, Some(worker)).await
}

async fn owned_target(
    tx: &mut ModuleTx,
    project: Option<ProjectId>,
    worker: Option<WorkerId>,
) -> Result<Option<(OwnedProject, bool)>, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        let row = sqlx::query_as::<_, (String, String, String, i32, bool, bool)>(
            "SELECT p.id::text, p.installation_id::text, p.lead_worker_id::text,
                    p.token_lifetime_days, m.retired_at IS NULL, coalesce(w.state = 'active', false)
             FROM identity.projects p
             LEFT JOIN identity.install_project_metadata m ON m.project_id = p.id
             LEFT JOIN identity.workers w ON w.project_id = p.id AND w.id = $2::text::uuid AND w.kind = 'worker'
             WHERE ($1::text::uuid IS NOT NULL AND p.id = $1::text::uuid)
                OR ($2::text::uuid IS NOT NULL AND w.id IS NOT NULL)",
        ).bind(project.map(|id| id.to_string())).bind(worker.map(|id| id.to_string()))
         .fetch_optional(tx.executor()?).await?;
        let invalid = |_| DbError::Other("invalid installation registry id".into());
        row.map(|(id, installation, lead, lifetime_days, active, worker_active)| {
            Ok((OwnedProject {
                id: ProjectId::parse(&id).map_err(invalid)?,
                installation: InstallationId::parse(&installation).map_err(invalid)?,
                lead: WorkerId::parse(&lead).map_err(invalid)?,
                lifetime_days,
                active,
            }, worker_active))
        }).transpose()
    }).await
}

/// Hold the worker row used by ordinary assignment and retirement before rereading H2 state.
pub async fn lock_worker(tx: &mut ModuleTx, worker: WorkerId) -> Result<(), DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        sqlx::query("SELECT id FROM identity.workers WHERE id = $1::text::uuid AND kind = 'worker' FOR UPDATE")
            .bind(worker.to_string()).execute(tx.executor()?).await?;
        Ok(())
    }).await
}

pub async fn worker_leads_team(tx: &mut ModuleTx, worker: WorkerId) -> Result<bool, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        crate::write::worker_leads_team(tx, worker).await
    })
    .await
}
