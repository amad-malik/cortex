-- Roll back after the tokens-owned H1 step; never edit an applied 0001 checksum.
DROP TRIGGER projects_keep_creator ON identity.projects;
DROP FUNCTION identity.keep_project_creator();
ALTER TABLE identity.projects DROP COLUMN created_by_label;
DROP TABLE identity.installation_principals;
