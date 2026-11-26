//! W1-317 Q7 core-file cells; no execution before Cox END. No live /run/cortex writes.
use cortex_server::tokenfile::{installation_path, write_fresh, write_fresh_with};
use cortex_types::InstallationLabel;
use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::PathBuf;

struct Scratch(PathBuf);
impl Scratch {
    fn new(name: &str) -> Self {
        let p = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(format!(
            "installation-tokenfile-{name}-{}",
            std::process::id()
        ));
        // Create exclusively: an unexpected leftover is a failure, never cleanup of an unknown path.
        fs::create_dir(&p).expect("fresh isolated fixture directory");
        Self(p)
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn q7_each_label_has_its_exact_private_core_path_and_unmodified_token_bytes() {
    let d = Scratch::new("paths");
    for (label, name) in [
        (InstallationLabel::Kos, "installation.kos.token"),
        (InstallationLabel::Nuvo, "installation.nuvo.token"),
    ] {
        assert_eq!(
            installation_path(label),
            PathBuf::from("/run/cortex").join(name)
        );
        let p = d.0.join(name);
        let bytes = format!("not-a-credential-fixture-{}", std::process::id());
        write_fresh(&p, bytes.as_bytes()).expect("private core output");
        assert_eq!(fs::read(&p).unwrap(), bytes.as_bytes(), "no final newline");
        let meta = fs::metadata(&p).unwrap();
        assert!(meta.is_file());
        assert_eq!(meta.permissions().mode() & 0o777, 0o600);
        assert_eq!(meta.nlink(), 1);
    }
}

#[test]
fn q7_core_refuses_existing_or_linked_files_without_preclean_or_overwrite() {
    let d = Scratch::new("collision");
    let p = d.0.join(
        installation_path(InstallationLabel::Kos)
            .file_name()
            .unwrap(),
    );
    fs::write(&p, b"installer-owned-leftover").unwrap();
    let inode = fs::metadata(&p).unwrap().ino();
    let called = std::cell::Cell::new(false);
    let error = write_fresh_with(&p, b"replacement", |_, _| {
        called.set(true);
        Ok(())
    })
    .unwrap_err();
    assert_eq!(error.kind(), ErrorKind::AlreadyExists);
    assert!(!called.get(), "must refuse before a writer or sync action");
    assert_eq!(fs::metadata(&p).unwrap().ino(), inode);
    assert_eq!(fs::read(&p).unwrap(), b"installer-owned-leftover");
    let missing_target = d.0.join("never-created");
    let linked = d.0.join(
        installation_path(InstallationLabel::Nuvo)
            .file_name()
            .unwrap(),
    );
    symlink(&missing_target, &linked).unwrap();
    assert!(write_fresh(&linked, b"replacement").is_err());
    assert!(
        fs::symlink_metadata(&linked)
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert!(!missing_target.exists());
}
