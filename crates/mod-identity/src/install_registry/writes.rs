//! Registry effects in the caller's installation transaction. This module never commits or
//! appends an audit row. The HTTP transaction owns both.
use cortex_db::{DbError, ModuleTx};
use cortex_module::installation::Principal;
use cortex_types::{Clock, ModuleId, ProjectId, TeamId, WorkerId};

use super::{check_context, input};

pub enum Change<T> {
    Applied(T),
    NotFound,
    Invalid,
}

pub struct Project {
    pub id: ProjectId,
    pub lead: WorkerId,
}

pub async fn create_project(
    tx: &mut ModuleTx,
    principal: &Principal,
    input: input::ProjectCreate,
    clock: &dyn Clock,
) -> Result<Project, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    let installation = principal.installation.to_string();
    let label = principal.label.as_str();
    let project = ProjectId::new(clock);
    let lead = WorkerId::new(clock);
    tx.delegate(&identity, async move |tx| {
        sqlx::query(
            "INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label)
             VALUES ($1::text::uuid, $2::text::uuid, $3::text::uuid, $4)",
        )
        .bind(project.to_string()).bind(&installation).bind(lead.to_string()).bind(label)
        .execute(tx.executor()?).await?;
        sqlx::query("INSERT INTO identity.workers (id, project_id, kind) VALUES ($1::text::uuid, $2::text::uuid, 'worker')")
            .bind(lead.to_string()).bind(project.to_string()).execute(tx.executor()?).await?;
        insert_name(tx, project, "project", &project.to_string(), &installation, &input.name).await?;
        insert_name(tx, project, "worker", &lead.to_string(), &project.to_string(), &input.lead.name).await?;
        sqlx::query(
            "INSERT INTO identity.install_project_metadata (project_id, display_name, description, labels)
             VALUES ($1::text::uuid, $2, $3, $4::text::jsonb)",
        )
        .bind(project.to_string()).bind(input.display_name.unwrap_or(input.name))
        .bind(input.description).bind(as_json(&input.labels)?).execute(tx.executor()?).await?;
        save_worker_metadata(tx, project, lead, Some(input.lead.display_name.unwrap_or(input.lead.name)),
            None, None).await?;
        Ok(Project { id: project, lead })
    }).await
}

pub async fn update_project(
    tx: &mut ModuleTx,
    project: ProjectId,
    details: input::ProjectUpdate,
) -> Result<(), DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        if details.description.is_none() && details.labels.is_none() {
            return Ok(());
        }
        sqlx::query(
            "INSERT INTO identity.install_project_metadata (project_id, description, labels)
             VALUES ($1::text::uuid, $2, coalesce($3::text::jsonb, '{}'::jsonb))
             ON CONFLICT (project_id) DO UPDATE SET
               description = coalesce($2, identity.install_project_metadata.description),
               labels = coalesce($3::text::jsonb, identity.install_project_metadata.labels)",
        )
        .bind(project.to_string())
        .bind(details.description)
        .bind(details.labels.as_ref().map(as_json).transpose()?)
        .execute(tx.executor()?)
        .await?;
        Ok(())
    })
    .await
}

pub async fn rename(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: Option<WorkerId>,
    name: String,
) -> Result<(), DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        let (kind, entity) = match worker {
            Some(id) => ("worker", id.to_string()),
            None => ("project", project.to_string()),
        };
        let (scope, current) = sqlx::query_as::<_, (String, String)>(
            "SELECT scope_id::text, name_key FROM identity.names
             WHERE project_id = $1::text::uuid AND entity_kind = $2
               AND entity_id = $3::text::uuid AND current",
        )
        .bind(project.to_string())
        .bind(kind)
        .bind(&entity)
        .fetch_one(tx.executor()?)
        .await?;
        if current == name {
            return Ok(());
        }
        if let Some(worker) = worker {
            sqlx::query(
                "INSERT INTO identity.install_worker_metadata (worker_id, project_id, display_name)
                 VALUES ($1::text::uuid, $2::text::uuid, $3)
                 ON CONFLICT (worker_id) DO UPDATE SET
                   display_name = coalesce(identity.install_worker_metadata.display_name, EXCLUDED.display_name)",
            ).bind(worker.to_string()).bind(project.to_string()).bind(&current)
             .execute(tx.executor()?).await?;
        } else {
            sqlx::query(
                "INSERT INTO identity.install_project_metadata (project_id, display_name)
                 VALUES ($1::text::uuid, $2)
                 ON CONFLICT (project_id) DO UPDATE SET
                   display_name = coalesce(identity.install_project_metadata.display_name, EXCLUDED.display_name)",
            ).bind(project.to_string()).bind(&current).execute(tx.executor()?).await?;
        }
        sqlx::query(
            "UPDATE identity.names SET current = false, reserved = true, valid_to = platform.now()
             WHERE project_id = $1::text::uuid AND entity_kind = $2
               AND entity_id = $3::text::uuid AND current",
        )
        .bind(project.to_string())
        .bind(kind)
        .bind(&entity)
        .execute(tx.executor()?)
        .await?;
        insert_name(tx, project, kind, &entity, &scope, &name).await
    })
    .await
}

pub async fn create_worker(
    tx: &mut ModuleTx,
    project: ProjectId,
    details: input::WorkerCreate,
    clock: &dyn Clock,
) -> Result<Change<WorkerId>, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    let worker = WorkerId::new(clock);
    tx.delegate(&identity, async move |tx| {
        if !team_is_visible(tx, project, details.team_id).await? {
            return Ok(Change::NotFound);
        }
        if !reports_to_valid(tx, project, worker, details.reports_to).await? {
            return Ok(Change::Invalid);
        }
        sqlx::query(
            "INSERT INTO identity.workers (id, project_id, kind, job_roles, mode)
             VALUES ($1::text::uuid, $2::text::uuid, 'worker', $3, $4)",
        )
        .bind(worker.to_string())
        .bind(project.to_string())
        .bind(details.job_roles)
        .bind(details.mode.as_str())
        .execute(tx.executor()?)
        .await?;
        insert_name(
            tx,
            project,
            "worker",
            &worker.to_string(),
            &project.to_string(),
            &details.name,
        )
        .await?;
        if let Some(team) = details.team_id {
            membership(
                tx,
                project,
                worker,
                team,
                Some(details.role.unwrap_or_default().as_str()),
            )
            .await?;
        }
        save_worker_metadata(
            tx,
            project,
            worker,
            Some(details.display_name.unwrap_or(details.name)),
            details.reports_to,
            details.profile_ref.as_ref(),
        )
        .await?;
        Ok(Change::Applied(worker))
    })
    .await
}

pub async fn update_worker(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: WorkerId,
    details: input::WorkerUpdate,
) -> Result<Change<()>, DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        if !team_is_visible(tx, project, details.team_id).await? {
            return Ok(Change::NotFound);
        }
        if !reports_to_valid(tx, project, worker, details.reports_to).await? {
            return Ok(Change::Invalid);
        }
        if let Some(team) = details.team_id {
            let lead: bool = sqlx::query_scalar(
                "SELECT lead_worker_id = $2::text::uuid FROM identity.projects WHERE id = $1::text::uuid",
            ).bind(project.to_string()).bind(worker.to_string()).fetch_one(tx.executor()?).await?;
            if lead {
                return Ok(Change::Invalid);
            }
            membership(tx, project, worker, team, None).await?;
        }
        if details.job_roles.is_some() || details.mode.is_some() {
            sqlx::query(
                "UPDATE identity.workers SET job_roles = coalesce($3, job_roles), mode = coalesce($4, mode)
                 WHERE project_id = $1::text::uuid AND id = $2::text::uuid AND kind = 'worker'",
            ).bind(project.to_string()).bind(worker.to_string()).bind(details.job_roles)
             .bind(details.mode.map(input::Mode::as_str)).execute(tx.executor()?).await?;
        }
        if details.reports_to.is_some() || details.profile_ref.is_some() {
            save_worker_metadata(tx, project, worker, None, details.reports_to, details.profile_ref.as_ref()).await?;
        }
        Ok(Change::Applied(()))
    }).await
}

async fn team_is_visible(
    tx: &mut ModuleTx,
    project: ProjectId,
    team: Option<TeamId>,
) -> Result<bool, DbError> {
    let Some(team) = team else { return Ok(true) };
    Ok(sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM identity.teams WHERE project_id = $1::text::uuid AND id = $2::text::uuid AND state = 'active')",
    ).bind(project.to_string()).bind(team.to_string()).fetch_one(tx.executor()?).await?)
}

async fn reports_to_valid(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: WorkerId,
    reports_to: Option<WorkerId>,
) -> Result<bool, DbError> {
    let Some(manager) = reports_to else {
        return Ok(true);
    };
    // Legacy retirement takes FOR UPDATE on this row. Wait for it and recheck
    // active state before the graph check, holding the lock through the write.
    let active = sqlx::query_scalar::<_, bool>(
        "SELECT true FROM identity.workers
         WHERE project_id = $1::text::uuid AND id = $2::text::uuid
           AND state = 'active' AND kind = 'worker' FOR SHARE",
    )
    .bind(project.to_string())
    .bind(manager.to_string())
    .fetch_optional(tx.executor()?)
    .await?;
    if active.is_none() {
        return Ok(false);
    }

    Ok(sqlx::query_scalar(
        "WITH RECURSIVE chain(id) AS (
             SELECT $2::text::uuid
             UNION
             SELECT m.reports_to FROM identity.install_worker_metadata m
               JOIN chain c ON c.id = m.worker_id
              WHERE m.project_id = $1::text::uuid AND m.reports_to IS NOT NULL
         ) SELECT NOT EXISTS (SELECT 1 FROM chain WHERE id = $3::text::uuid)",
    )
    .bind(project.to_string())
    .bind(manager.to_string())
    .bind(worker.to_string())
    .fetch_one(tx.executor()?)
    .await?)
}

async fn membership(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: WorkerId,
    team: TeamId,
    role: Option<&str>,
) -> Result<(), DbError> {
    sqlx::query(
        "INSERT INTO identity.team_members (worker_id, team_id, project_id, role)
         VALUES ($1::text::uuid, $2::text::uuid, $3::text::uuid, coalesce($4, 'member'))
         ON CONFLICT (worker_id) DO UPDATE SET
           team_id = EXCLUDED.team_id, role = coalesce($4, identity.team_members.role)",
    )
    .bind(worker.to_string())
    .bind(team.to_string())
    .bind(project.to_string())
    .bind(role)
    .execute(tx.executor()?)
    .await?;
    Ok(())
}

async fn insert_name(
    tx: &mut ModuleTx,
    project: ProjectId,
    kind: &str,
    entity: &str,
    scope: &str,
    name: &str,
) -> Result<(), DbError> {
    sqlx::query(
        "INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current)
         VALUES ($1, $2::text::uuid, $3::text::uuid, $4::text::uuid, $5, $5, true)",
    ).bind(kind).bind(entity).bind(scope).bind(project.to_string()).bind(name)
     .execute(tx.executor()?).await?;
    Ok(())
}

async fn save_worker_metadata(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: WorkerId,
    display: Option<String>,
    manager: Option<WorkerId>,
    profile: Option<&input::Profile>,
) -> Result<(), DbError> {
    sqlx::query(
        "INSERT INTO identity.install_worker_metadata (worker_id, project_id, display_name, reports_to, profile_ref)
         VALUES ($1::text::uuid, $2::text::uuid, $3, $4::text::uuid, $5::text::jsonb)
         ON CONFLICT (worker_id) DO UPDATE SET
           display_name = coalesce($3, identity.install_worker_metadata.display_name),
           reports_to = coalesce($4::text::uuid, identity.install_worker_metadata.reports_to),
           profile_ref = coalesce($5::text::jsonb, identity.install_worker_metadata.profile_ref)",
    ).bind(worker.to_string()).bind(project.to_string()).bind(display)
     .bind(manager.map(|id| id.to_string())).bind(profile.map(as_json).transpose()?)
     .execute(tx.executor()?).await?;
    Ok(())
}

fn as_json<T: serde::Serialize>(value: &T) -> Result<String, DbError> {
    serde_json::to_string(value)
        .map_err(|_| DbError::Other("invalid installation registry value".into()))
}

pub async fn retire(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: Option<WorkerId>,
) -> Result<(), DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        if worker.is_none() {
            sqlx::query(
                "INSERT INTO identity.install_project_metadata (project_id, retired_at)
                 VALUES ($1::text::uuid, platform.now())
                 ON CONFLICT (project_id) DO UPDATE SET
                    retired_at = coalesce(identity.install_project_metadata.retired_at, platform.now())",
            ).bind(project.to_string()).execute(tx.executor()?).await?;
        }
        sqlx::query(
            "UPDATE identity.workers SET state = 'retired', retired_at = platform.now(),
                   retired_reason = 'installation_retire', perm_gen = perm_gen + 1
             WHERE project_id = $1::text::uuid AND state = 'active'
               AND ($2::text::uuid IS NULL OR id = $2::text::uuid)",
        ).bind(project.to_string()).bind(worker.map(|id| id.to_string()))
         .execute(tx.executor()?).await?;
        Ok(())
    }).await
}

/// Take the same project lock that serializes inserting new workers. The retained
/// registry and worker-token changes commit with this seal.
pub async fn seal_project(tx: &mut ModuleTx, project: ProjectId) -> Result<(), DbError> {
    check_context(tx)?;
    let identity = ModuleId::parse(crate::ID).expect("static module id");
    tx.delegate(&identity, async move |tx| {
        let changed =
            sqlx::query("UPDATE identity.projects SET state = 'sealed' WHERE id = $1::text::uuid")
                .bind(project.to_string())
                .execute(tx.executor()?)
                .await?
                .rows_affected();
        if changed != 1 {
            return Err(DbError::Other(
                "installation project seal was not applied".into(),
            ));
        }
        Ok(())
    })
    .await
}
