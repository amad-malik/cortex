CREATE OR REPLACE FUNCTION identity.refuse_lead_retire() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.state = 'retired' AND OLD.state <> 'retired'
       AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.lead_worker_id = NEW.id) THEN
        RAISE EXCEPTION 'a project lead cannot be retired' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;
DROP TABLE identity.install_worker_metadata;
DROP TABLE identity.install_project_metadata;
DROP POLICY install_team_members_write ON identity.team_members;
DROP POLICY install_teams_read ON identity.teams;
DROP POLICY install_names_write ON identity.names;
DROP POLICY install_workers_write ON identity.workers;
DROP POLICY install_project_create ON identity.projects;
DROP TRIGGER no_workers_after_install_retire ON identity.workers;
DROP FUNCTION identity.guard_retired_project_worker();
DROP POLICY install_project_seal ON identity.projects;
