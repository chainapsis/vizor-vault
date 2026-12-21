use super::*;

fn git(directory: &Path, args: &[&str]) {
    let status = Command::new("git")
        .arg("-C")
        .arg(directory)
        .args(args)
        .status()
        .unwrap();
    assert!(status.success(), "git {args:?}");
}

fn repository_with_family() -> tempfile::TempDir {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    git(root, &["init", "-q"]);
    fs::create_dir_all(root.join("family/nested")).unwrap();
    fs::write(root.join("family/a.json"), b"{}").unwrap();
    fs::write(root.join("family/nested/b.bin"), [1, 2, 3]).unwrap();
    git(root, &["add", "family"]);
    temp
}

#[test]
fn copies_every_tracked_file() {
    let repository = repository_with_family();
    let destination = repository.path().join("copy");
    copy_tracked_tree(&repository.path().join("family"), &destination).unwrap();
    assert_eq!(fs::read(destination.join("a.json")).unwrap(), b"{}");
    assert_eq!(
        fs::read(destination.join("nested/b.bin")).unwrap(),
        [1, 2, 3]
    );
}

#[test]
fn rejects_untracked_files_without_copying() {
    let repository = repository_with_family();
    fs::write(repository.path().join("family/nested/debris.txt"), b"x").unwrap();
    let destination = repository.path().join("copy");
    let error = copy_tracked_tree(&repository.path().join("family"), &destination)
        .unwrap_err()
        .to_string();
    assert!(
        error.contains("untracked file in fixture source"),
        "{error}"
    );
    assert!(!destination.exists());
}

#[test]
fn rejects_a_tracked_file_deleted_from_disk() {
    let repository = repository_with_family();
    fs::remove_file(repository.path().join("family/nested/b.bin")).unwrap();
    let destination = repository.path().join("copy");
    let error = copy_tracked_tree(&repository.path().join("family"), &destination)
        .unwrap_err()
        .to_string();
    assert!(error.contains("tracked fixture file is missing"), "{error}");
    assert!(!destination.exists());
}

#[test]
fn rejects_a_source_outside_git() {
    let temp = tempfile::tempdir().unwrap();
    fs::create_dir(temp.path().join("family")).unwrap();
    fs::write(temp.path().join("family/a.json"), b"{}").unwrap();
    assert!(copy_tracked_tree(&temp.path().join("family"), &temp.path().join("copy")).is_err());
}
